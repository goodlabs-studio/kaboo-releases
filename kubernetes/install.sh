#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/.env"
HELM_CHART="${SCRIPT_DIR}/../helm-chart"

KABOO_REGISTRY="624622221797.dkr.ecr.us-east-1.amazonaws.com/kaboo"
KABOO_ECR_REGION="us-east-1"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

info()  { echo -e "${CYAN}[INFO]${NC} $*"; }
ok()    { echo -e "${GREEN}[OK]${NC} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
error() { echo -e "${RED}[ERROR]${NC} $*"; }

prompt() {
  local var_name="$1" prompt_text="$2" default="${3:-}"
  local current="${!var_name:-$default}"
  local input saved_tty
  saved_tty=$(stty -g)
  stty -icanon
  if [[ -n "$current" ]]; then
    read -rp "$(echo -e "${CYAN}$prompt_text${NC} [$current]: ")" input
    printf -v "$var_name" '%s' "${input:-$current}"
  else
    read -rp "$(echo -e "${CYAN}$prompt_text${NC}: ")" input
    printf -v "$var_name" '%s' "$input"
  fi
  stty "$saved_tty"
}

prompt_secret() {
  local var_name="$1" prompt_text="$2"
  local current="${!var_name:-}"
  local input
  if [[ -n "$current" ]]; then
    read -rsp "$(echo -e "${CYAN}$prompt_text${NC} [****]: ")" input
    echo
    printf -v "$var_name" '%s' "${input:-$current}"
  else
    read -rsp "$(echo -e "${CYAN}$prompt_text${NC}: ")" input
    echo
    printf -v "$var_name" '%s' "$input"
  fi
}

prompt_yesno() {
  local var_name="$1" prompt_text="$2" default="${3:-true}"
  local current="${!var_name:-$default}"
  local input
  read -rp "$(echo -e "${CYAN}$prompt_text${NC} [$current]: ")" input
  printf -v "$var_name" '%s' "${input:-$current}"
}

check_prerequisites() {
  local missing=()
  for cmd in kubectl helm; do
    if ! command -v "$cmd" &>/dev/null; then
      missing+=("$cmd")
    fi
  done
  if [[ ${#missing[@]} -gt 0 ]]; then
    error "Missing required tools: ${missing[*]}"
    echo "  Install kubectl: https://kubernetes.io/docs/tasks/tools/"
    echo "  Install helm: https://helm.sh/docs/intro/install/"
    exit 1
  fi
  if ! kubectl cluster-info &>/dev/null; then
    error "Cannot connect to Kubernetes cluster. Check your kubeconfig."
    exit 1
  fi
  ok "Prerequisites verified"
}

check_ingress_controller() {
  info "Checking for NGINX Ingress Controller..."
  if kubectl get ingressclass nginx &>/dev/null; then
    ok "NGINX Ingress Controller found"
    return 0
  fi

  warn "NGINX Ingress Controller not found"
  echo ""
  echo -e "  Kaboo requires an NGINX Ingress Controller."
  echo ""
  echo -e "  ${CYAN}Minikube:${NC}"
  echo -e "    minikube addons enable ingress"
  echo ""
  echo -e "  ${CYAN}Helm (any cluster):${NC}"
  echo -e "    helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx"
  echo -e "    helm install ingress-nginx ingress-nginx/ingress-nginx"
  echo ""
  error "Install the ingress controller and re-run this script."
  exit 1
}

load_env() {
  if [[ -f "$ENV_FILE" ]]; then
    info "Loading existing configuration from .env"
    set -a
    source "$ENV_FILE"
    set +a
    return 0
  fi
  return 1
}

save_env() {
  cat > "$ENV_FILE" <<EOF
NAMESPACE=${NAMESPACE}
RELEASE_NAME=${RELEASE_NAME}
IMAGE_REGISTRY=${IMAGE_REGISTRY}
IMAGE_TAG=${IMAGE_TAG}
REGISTRY_TOKEN=${REGISTRY_TOKEN:-}
DB_HOST=${DB_HOST}
DB_PORT=${DB_PORT}
DB_USER=${DB_USER}
DB_PASSWORD=${DB_PASSWORD}
DB_NAME=${DB_NAME}
DB_SSL=${DB_SSL}
REDIS_HOST=${REDIS_HOST}
REDIS_PORT=${REDIS_PORT}
REDIS_PASSWORD=${REDIS_PASSWORD}
REDIS_TLS=${REDIS_TLS}
LLM_PROVIDER=${LLM_PROVIDER}
OPENROUTER_KEY=${OPENROUTER_KEY:-}
AWS_ACCESS_KEY_ID=${AWS_ACCESS_KEY_ID:-}
AWS_SECRET_ACCESS_KEY=${AWS_SECRET_ACCESS_KEY:-}
AWS_REGION=${AWS_REGION:-us-east-1}
AZURE_OPENAI_ENDPOINT=${AZURE_OPENAI_ENDPOINT:-}
AZURE_OPENAI_API_KEY=${AZURE_OPENAI_API_KEY:-}
AZURE_OPENAI_API_VERSION=${AZURE_OPENAI_API_VERSION:-}
WORKFLOW_MODEL=${WORKFLOW_MODEL:-}
INGRESS_HOST=${INGRESS_HOST}
INGRESS_TLS=${INGRESS_TLS}
EOF
  ok "Configuration saved to .env"
}

validate_database() {
  if ! command -v psql &>/dev/null; then
    warn "psql not found — skipping database validation"
    warn "Make sure your database is reachable and pg_trgm is enabled"
    return 0
  fi

  info "Testing database connection..."
  local ssl_mode="disable"
  if [[ "$DB_SSL" == "true" ]]; then
    ssl_mode="require"
  fi

  local check_host="$DB_HOST"
  [[ "$check_host" == "host.docker.internal" ]] && check_host="localhost"

  if ! PGPASSWORD="$DB_PASSWORD" PGSSLMODE="$ssl_mode" psql \
    -h "$check_host" -p "$DB_PORT" -U "$DB_USER" -d "$DB_NAME" \
    -c "SELECT 1" &>/dev/null; then
    error "Cannot connect to database at $DB_HOST:$DB_PORT/$DB_NAME"
    return 1
  fi
  ok "Database connection successful"

  info "Testing pg_trgm extension..."
  if ! PGPASSWORD="$DB_PASSWORD" PGSSLMODE="$ssl_mode" psql \
    -h "$check_host" -p "$DB_PORT" -U "$DB_USER" -d "$DB_NAME" \
    -c "CREATE EXTENSION IF NOT EXISTS pg_trgm" &>/dev/null; then
    error "Cannot enable pg_trgm extension"
    echo ""
    echo "  Fix instructions:"
    echo "    Azure PostgreSQL: Enable pg_trgm in Server Parameters > azure.extensions"
    echo "    AWS RDS:          pg_trgm is available by default"
    echo "    Self-hosted:      Install the postgresql-contrib package"
    echo ""
    return 1
  fi
  ok "pg_trgm extension validated"
}

build_database_url() {
  local ssl_param=""
  if [[ "$DB_SSL" == "true" ]]; then
    ssl_param="?sslmode=require"
  fi
  echo "postgresql://${DB_USER}:${DB_PASSWORD}@${DB_HOST}:${DB_PORT}/${DB_NAME}${ssl_param}"
}

collect_config() {
  echo ""
  echo -e "${CYAN}═══════════════════════════════════════${NC}"
  echo -e "${CYAN}  Kaboo Kubernetes Installer${NC}"
  echo -e "${CYAN}═══════════════════════════════════════${NC}"
  echo ""

  info "General Configuration"
  prompt NAMESPACE "Kubernetes namespace" "kaboo"
  prompt RELEASE_NAME "Helm release name" "kaboo"
  prompt IMAGE_REGISTRY "Container image registry" "${KABOO_REGISTRY}"
  prompt IMAGE_TAG "Image tag" "latest"
  prompt REGISTRY_TOKEN "Registry pull token (provided by Kaboo team)" ""

  echo ""
  info "Database Configuration"
  prompt DB_HOST "PostgreSQL host" ""
  prompt DB_PORT "PostgreSQL port" "5432"
  prompt DB_USER "PostgreSQL username" ""
  prompt_secret DB_PASSWORD "PostgreSQL password"
  prompt DB_NAME "Database name" "kaboo"
  prompt_yesno DB_SSL "SSL enabled (true/false)" "true"

  echo ""
  validate_database || exit 1

  echo ""
  info "Redis Configuration"
  prompt REDIS_HOST "Redis host" ""
  prompt REDIS_PORT "Redis port" "6379"
  prompt_secret REDIS_PASSWORD "Redis password"
  prompt_yesno REDIS_TLS "Redis TLS enabled (true/false)" "false"

  echo ""
  info "LLM Provider Configuration"
  echo ""
  echo -e "  ${CYAN}1)${NC} OpenRouter"
  echo -e "  ${CYAN}2)${NC} AWS Bedrock"
  echo -e "  ${CYAN}3)${NC} Azure AI Foundry"
  echo ""
  local default_choice="1"
  case "${LLM_PROVIDER:-}" in
    bedrock) default_choice="2" ;;
    azure)   default_choice="3" ;;
  esac
  prompt LLM_CHOICE "Select LLM provider [1-3]" "$default_choice"
  case "$LLM_CHOICE" in
    1) LLM_PROVIDER="openrouter" ;;
    2) LLM_PROVIDER="bedrock" ;;
    3) LLM_PROVIDER="azure" ;;
    *) error "Invalid choice: $LLM_CHOICE (must be 1, 2, or 3)"; exit 1 ;;
  esac

  case "$LLM_PROVIDER" in
    openrouter)
      prompt_secret OPENROUTER_KEY "OpenRouter API key"
      prompt WORKFLOW_MODEL "OpenRouter model" "anthropic/claude-sonnet-4.5"
      ;;
    bedrock)
      prompt AWS_ACCESS_KEY_ID "AWS Access Key ID" ""
      prompt_secret AWS_SECRET_ACCESS_KEY "AWS Secret Access Key"
      prompt AWS_REGION "AWS Region" "us-east-1"
      prompt WORKFLOW_MODEL "Bedrock model ID" "us.anthropic.claude-sonnet-4-6"
      ;;
    azure)
      prompt AZURE_OPENAI_ENDPOINT "Azure OpenAI Endpoint (e.g. https://<resource>.openai.azure.com)" ""
      prompt_secret AZURE_OPENAI_API_KEY "Azure OpenAI API Key"
      prompt AZURE_OPENAI_API_VERSION "Azure OpenAI API Version (check your Azure portal)" ""
      prompt WORKFLOW_MODEL "Azure deployment name (your model deployment)" ""
      ;;
    *)
      error "Unknown LLM provider: $LLM_PROVIDER (must be openrouter, bedrock, or azure)"
      exit 1
      ;;
  esac

  echo ""
  info "Ingress Configuration"
  prompt INGRESS_HOST "Ingress hostname (leave empty for any)" ""
  prompt_yesno INGRESS_TLS "Enable TLS (true/false)" "false"
}

ensure_namespace() {
  if ! kubectl get namespace "$NAMESPACE" &>/dev/null; then
    info "Creating namespace: $NAMESPACE"
    kubectl create namespace "$NAMESPACE"
  fi
  kubectl label namespace "$NAMESPACE" \
    "app.kubernetes.io/managed-by=Helm" --overwrite
  kubectl annotate namespace "$NAMESPACE" \
    "meta.helm.sh/release-name=$RELEASE_NAME" \
    "meta.helm.sh/release-namespace=$NAMESPACE" --overwrite
}

create_registry_secret() {
  if [[ -z "${REGISTRY_TOKEN:-}" ]]; then
    return 0
  fi

  local secret_name="kaboo-registry"
  local server="${IMAGE_REGISTRY%%/kaboo*}"

  info "Creating registry pull secret..."
  kubectl create secret docker-registry "$secret_name" \
    --namespace "$NAMESPACE" \
    --docker-server="$server" \
    --docker-username="${REGISTRY_USERNAME:-AWS}" \
    --docker-password="$REGISTRY_TOKEN" \
    --dry-run=client -o yaml | kubectl apply -f -
  ok "Registry pull secret created"
}

create_secret() {
  local db_url
  db_url=$(build_database_url)

  info "Creating/updating kaboo-secrets in namespace $NAMESPACE"

  local secret_args=(
    --namespace "$NAMESPACE"
    --from-literal="DATABASE_URL=$db_url"
    --from-literal="REDIS_HOST=$REDIS_HOST"
    --from-literal="REDIS_PASSWORD=$REDIS_PASSWORD"
  )

  case "$LLM_PROVIDER" in
    openrouter)
      secret_args+=(--from-literal="OPENROUTER_KEY=${OPENROUTER_KEY}")
      ;;
    bedrock)
      secret_args+=(--from-literal="AWS_ACCESS_KEY_ID=${AWS_ACCESS_KEY_ID}")
      secret_args+=(--from-literal="AWS_SECRET_ACCESS_KEY=${AWS_SECRET_ACCESS_KEY}")
      secret_args+=(--from-literal="AWS_REGION=${AWS_REGION}")
      ;;
    azure)
      secret_args+=(--from-literal="AZURE_OPENAI_ENDPOINT=${AZURE_OPENAI_ENDPOINT}")
      secret_args+=(--from-literal="AZURE_OPENAI_API_KEY=${AZURE_OPENAI_API_KEY}")
      secret_args+=(--from-literal="OPENAI_API_VERSION=${AZURE_OPENAI_API_VERSION}")
      ;;
  esac

  kubectl create secret generic kaboo-secrets \
    "${secret_args[@]}" \
    --dry-run=client -o yaml | kubectl apply -f -
  ok "Secret kaboo-secrets created/updated"
}

run_helm_install() {
  local helm_args=(
    upgrade --install "$RELEASE_NAME" "$HELM_CHART"
    --namespace "$NAMESPACE" --create-namespace
    --set "global.image.registry=$IMAGE_REGISTRY"
    --set "global.image.tag=$IMAGE_TAG"
    --set "backend.corsOrigins=*"
    --set "backend.redisPort=$REDIS_PORT"
    --set "backend.redisTls=$REDIS_TLS"
    --set "workflow-service.corsOrigins=*"
    --set "workflow-service.redisPort=$REDIS_PORT"
    --set "workflow-service.redisTls=$REDIS_TLS"
    --set "ingress.enabled=true"
  )

  helm_args+=(--set "global.llmProvider=$LLM_PROVIDER")

  if [[ -n "${WORKFLOW_MODEL:-}" ]]; then
    helm_args+=(--set "workflow-service.workflowModel=$WORKFLOW_MODEL")
  fi

  if [[ -n "${REGISTRY_TOKEN:-}" ]]; then
    helm_args+=(--set "global.imagePullSecret=kaboo-registry")
  fi

  if [[ -n "$INGRESS_HOST" ]]; then
    helm_args+=(--set "ingress.host=$INGRESS_HOST")
  fi
  if [[ "$INGRESS_TLS" == "true" ]]; then
    helm_args+=(--set "ingress.tls.enabled=true")
  fi

  echo ""
  info "Running Helm install..."
  echo ""

  helm "${helm_args[@]}"
}

wait_for_pods() {
  info "Waiting for pods to be ready (this may take a few minutes)..."
  echo ""

  local timeout=300
  local start=$SECONDS

  while (( SECONDS - start < timeout )); do
    local total ready
    total=$(kubectl get pods -n "$NAMESPACE" --no-headers 2>/dev/null | wc -l | tr -d ' ')
    ready=$(kubectl get pods -n "$NAMESPACE" --no-headers 2>/dev/null | grep -c "Running" || true)

    echo -ne "\r  Pods ready: ${CYAN}${ready}/${total}${NC}  "

    if [[ "$total" -gt 0 && "$ready" -eq "$total" ]]; then
      echo ""
      echo ""
      ok "All pods are running"
      kubectl get pods -n "$NAMESPACE"
      return 0
    fi

    sleep 5
  done

  echo ""
  echo ""
  warn "Timed out waiting for pods. Current status:"
  kubectl get pods -n "$NAMESPACE"
  return 0
}

detect_access_method() {
  local ingress_ip
  ingress_ip=$(kubectl get ingress -n "$NAMESPACE" "${RELEASE_NAME}-ingress" -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)

  if [[ -n "$ingress_ip" && "$ingress_ip" != "null" ]]; then
    echo "$ingress_ip"
  else
    echo ""
  fi
}

print_post_install() {
  echo ""
  echo -e "${GREEN}═══════════════════════════════════════${NC}"
  echo -e "${GREEN}  Installation Complete${NC}"
  echo -e "${GREEN}═══════════════════════════════════════${NC}"
  echo ""

  if [[ -n "$INGRESS_HOST" ]]; then
    local scheme="http"
    [[ "$INGRESS_TLS" == "true" ]] && scheme="https"
    echo -e "  Application URL: ${CYAN}${scheme}://${INGRESS_HOST}${NC}"
    echo ""
    echo -e "  Make sure your DNS or /etc/hosts points ${CYAN}${INGRESS_HOST}${NC}"
    echo -e "  to your ingress controller's external IP."
  fi

  local ingress_ip
  ingress_ip=$(detect_access_method)

  echo ""
  echo -e "  ${GREEN}▸ Access the application:${NC}"
  echo ""

  if [[ -n "$ingress_ip" ]]; then
    echo -e "    Open ${CYAN}http://${ingress_ip}${NC} in your browser"
    echo ""
  fi

  echo -e "    ${YELLOW}Option 1 — Port-forward (works on any cluster):${NC}"
  echo ""
  echo -e "    ${CYAN}kubectl port-forward -n ingress-nginx svc/ingress-nginx-controller 8080:80${NC}"
  echo -e "    Then open ${CYAN}http://localhost:8080${NC}"
  echo ""
  echo -e "    ${YELLOW}Option 2 — Minikube tunnel (minikube only):${NC}"
  echo ""
  echo -e "    ${CYAN}minikube tunnel${NC}"
  echo -e "    Then open ${CYAN}http://localhost${NC}"
  echo ""
  echo -e "    ${YELLOW}Option 3 — Cloud load balancer (AKS/EKS/GKE):${NC}"
  echo ""
  echo -e "    ${CYAN}kubectl get ingress -n $NAMESPACE${NC}"
  echo -e "    Use the ADDRESS shown in the output."
  echo ""

  echo -e "  ${GREEN}▸ Useful commands:${NC}"
  echo ""
  echo -e "    ${CYAN}kubectl get pods -n $NAMESPACE${NC}                    # Check pod status"
  echo -e "    ${CYAN}kubectl logs -n $NAMESPACE -l app=${RELEASE_NAME}-backend -f${NC}    # Backend logs"
  echo -e "    ${CYAN}kubectl logs -n $NAMESPACE -l app=${RELEASE_NAME}-workflow-service -f${NC}  # Workflow logs"
  echo -e "    ${CYAN}helm status $RELEASE_NAME -n $NAMESPACE${NC}           # Helm release status"
  echo -e "    ${CYAN}helm uninstall $RELEASE_NAME -n $NAMESPACE${NC}        # Uninstall"
  echo ""
}

main() {
  check_prerequisites
  check_ingress_controller

  if load_env; then
    ok "Loaded existing configuration"
    echo ""
    read -rp "$(echo -e "${CYAN}Use existing configuration? (y/n)${NC} [y]: ")" reuse
    if [[ "${reuse:-y}" != "y" ]]; then
      collect_config
      save_env
    fi
  else
    collect_config
    save_env
  fi

  ensure_namespace
  create_registry_secret
  create_secret
  run_helm_install
  wait_for_pods
  print_post_install
}

main "$@"
