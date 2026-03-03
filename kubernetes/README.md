# Kaboo Kubernetes Deployment

Deploy Kaboo to any Kubernetes cluster using a single install script.

## Prerequisites

Before running the installer, ensure you have:

1. **A Kubernetes cluster** -- any provider works (AKS, EKS, GKE, k3s, minikube, etc.)
2. **NGINX Ingress Controller** installed on the cluster
3. **PostgreSQL 14+** with the `pg_trgm` extension enabled
4. **Redis 6+**
5. **An LLM provider account** -- OpenRouter, AWS Bedrock, or Azure AI Foundry (see Configuration Reference below)
6. **CLI tools**: `kubectl` and `helm` installed and configured
7. **Registry pull token** provided by the Kaboo team

## Install

```bash
bash install.sh
```

The script will:

1. Verify that `kubectl`, `helm`, and the NGINX Ingress Controller are available
2. Prompt you for all required configuration (see Configuration Reference)
3. Validate the database connection and `pg_trgm` extension
4. Create Kubernetes secrets
5. Deploy all services via Helm
6. Wait for all pods to become healthy
7. Print instructions for accessing the application

## Configuration Reference

The installer prompts for the following values. On re-runs it loads the saved `.env` file so you only need to enter them once.

### General

| Variable | Description | Default |
|----------|-------------|---------|
| `NAMESPACE` | Kubernetes namespace to deploy into | `kaboo` |
| `RELEASE_NAME` | Helm release name | `kaboo` |
| `IMAGE_REGISTRY` | Container image registry URL. Provided by the Kaboo team. | (pre-configured) |
| `IMAGE_TAG` | Image version tag | `latest` |
| `REGISTRY_TOKEN` | ECR pull token for accessing private container images. Provided by the Kaboo team (generated via `aws ecr get-login-password`). | -- |

### Database

| Variable | Description | Default |
|----------|-------------|---------|
| `DB_HOST` | PostgreSQL server hostname. For local Docker databases use `host.docker.internal`. | -- |
| `DB_PORT` | PostgreSQL port | `5432` |
| `DB_USER` | PostgreSQL username with full DDL/DML privileges on the target database | -- |
| `DB_PASSWORD` | PostgreSQL password | -- |
| `DB_NAME` | Target database name. Must already exist. | `kaboo` |
| `DB_SSL` | Enable SSL for database connections | `true` |

**Requirements:**
- PostgreSQL 14 or later
- The `pg_trgm` extension must be available. The installer validates this automatically. If validation fails:

| Provider | How to enable pg_trgm |
|----------|----------------------|
| Azure PostgreSQL | Server Parameters > `azure.extensions` > add `PG_TRGM` |
| AWS RDS | Available by default, no action needed |
| Self-hosted | Install the `postgresql-contrib` package |

### Redis

| Variable | Description | Default |
|----------|-------------|---------|
| `REDIS_HOST` | Redis server hostname. For local Docker instances use `host.docker.internal`. | -- |
| `REDIS_PORT` | Redis port | `6379` |
| `REDIS_PASSWORD` | Redis password (leave empty if none) | -- |
| `REDIS_TLS` | Enable TLS for Redis connections | `false` |

**Requirements:** Redis 6 or later.

### LLM Provider

The installer presents a numbered menu to select your LLM provider. Each provider requires different credentials.

#### Option 1: OpenRouter

| Variable | Description | Default |
|----------|-------------|---------|
| `OPENROUTER_KEY` | OpenRouter API key. Create an account at [openrouter.ai](https://openrouter.ai) and generate a key at [openrouter.ai/keys](https://openrouter.ai/keys). Keys start with `sk-or-v1-`. | -- |
| `WORKFLOW_MODEL` | OpenRouter model identifier. Browse available models at [openrouter.ai/models](https://openrouter.ai/models). | `anthropic/claude-sonnet-4.5` |

#### Option 2: AWS Bedrock

| Variable | Description | Default |
|----------|-------------|---------|
| `AWS_ACCESS_KEY_ID` | IAM access key ID with Bedrock permissions | -- |
| `AWS_SECRET_ACCESS_KEY` | IAM secret access key | -- |
| `AWS_REGION` | AWS region where Bedrock model access is enabled | `us-east-1` |
| `WORKFLOW_MODEL` | Bedrock model ID. See [supported model IDs](https://docs.aws.amazon.com/bedrock/latest/userguide/models-supported.html). | `us.anthropic.claude-sonnet-4-6` |

**Prerequisites:**

1. **AWS account with Bedrock access** -- [Request access](https://docs.aws.amazon.com/bedrock/latest/userguide/setting-up.html) if you haven't already.
2. **Enable model access** -- In the [AWS Console](https://console.aws.amazon.com/bedrock/home), go to **Bedrock > Model access** and request access for the Claude models in your target region. See [Manage model access](https://docs.aws.amazon.com/bedrock/latest/userguide/model-access-modify.html).
3. **Create IAM credentials** -- Create an IAM user or role with the following permissions and generate an access key pair. See [Creating IAM users](https://docs.aws.amazon.com/IAM/latest/UserGuide/id_users_create.html) and [Managing access keys](https://docs.aws.amazon.com/IAM/latest/UserGuide/id_credentials_access-keys.html).

Required IAM permissions:

```json
{
  "Effect": "Allow",
  "Action": [
    "bedrock:InvokeModel",
    "bedrock:InvokeModelWithResponseStream"
  ],
  "Resource": "arn:aws:bedrock:*::foundation-model/*"
}
```

#### Option 3: Azure AI Foundry

| Variable | Description | Default |
|----------|-------------|---------|
| `AZURE_OPENAI_ENDPOINT` | Azure OpenAI resource endpoint, e.g. `https://<resource>.openai.azure.com` | -- |
| `AZURE_OPENAI_API_KEY` | API key from your Azure OpenAI resource | -- |
| `AZURE_OPENAI_API_VERSION` | API version (check your Azure portal for the correct value) | -- |
| `WORKFLOW_MODEL` | Your model deployment name (user-defined when creating the deployment in Azure) | -- |

**Prerequisites:**

1. **Create an Azure OpenAI resource** -- In the [Azure Portal](https://portal.azure.com), search for "Azure OpenAI" and create a new resource. See [Create and deploy an Azure OpenAI Service resource](https://learn.microsoft.com/en-us/azure/ai-services/openai/how-to/create-resource).
2. **Deploy a model** -- Go to your Azure OpenAI resource, then **Model deployments > Deploy model**. Choose a model (e.g. GPT-4o, Claude) and give it a deployment name. This deployment name is what you enter as `WORKFLOW_MODEL`. See [Deploy a model](https://learn.microsoft.com/en-us/azure/ai-services/openai/how-to/create-resource#deploy-a-model).
3. **Get your endpoint and API key** -- In your Azure OpenAI resource, go to **Resource Management > Keys and Endpoint**. Copy `KEY 1` (or `KEY 2`) and the `Endpoint` URL. See [Retrieve key and endpoint](https://learn.microsoft.com/en-us/azure/ai-services/openai/quickstart#retrieve-key-and-endpoint).
4. **Find your API version** -- The API version is shown in your Azure portal under the deployment details, or check the [Azure OpenAI API version reference](https://learn.microsoft.com/en-us/azure/ai-services/openai/reference#api-specs).

### Ingress

| Variable | Description | Default |
|----------|-------------|---------|
| `INGRESS_HOST` | Hostname for the ingress rule. Leave empty for a catch-all rule that matches any hostname. | (empty) |
| `INGRESS_TLS` | Enable TLS termination at the ingress | `false` |

## Accessing the Application

After the install completes, you need to expose the ingress controller to your machine. The install script prints these options, but here they are for reference:

### Option 1 -- Port-forward (works on any cluster)

Run this in a **separate terminal** and leave it running:

```bash
kubectl port-forward -n ingress-nginx svc/ingress-nginx-controller 8080:80
```

Then open **http://localhost:8080** in your browser.

### Option 2 -- Minikube tunnel (minikube only)

Run this in a **separate terminal** (it will ask for your sudo password):

```bash
minikube tunnel
```

Then open **http://localhost** in your browser.

### Option 3 -- Cloud load balancer (AKS, EKS, GKE)

Your cloud provider automatically assigns an external IP to the ingress controller. Find it with:

```bash
kubectl get ingress -n kaboo
```

Use the `ADDRESS` column value to access the application in your browser.

## Minikube Quick Start

If you want to test locally with minikube:

```bash
# 1. Start minikube
minikube start --memory=4096 --cpus=2

# 2. Enable the ingress controller
minikube addons enable ingress

# 3. Make sure your PostgreSQL and Redis are accessible
#    If running locally via Docker, use "host.docker.internal" as the host
#    when the installer prompts you.

# 4. Run the installer
bash install.sh

# 5. After install completes, open a separate terminal and run:
kubectl port-forward -n ingress-nginx svc/ingress-nginx-controller 8080:80

# 6. Open http://localhost:8080 in your browser
```

## Re-running / Upgrading

On subsequent runs, the installer loads the saved `.env` file and asks whether to reuse the existing config. This makes upgrades a single confirmation step:

```bash
bash install.sh
# -> "Use existing configuration? (y/n) [y]:" -- press Enter
```

## Architecture

All three services run inside Kubernetes behind an NGINX Ingress:

```
NGINX Ingress Controller
├── /api, /projects, /socket.io  →  backend    (port 3000)
├── /workflow                    →  workflow    (port 8000)
└── / (catch-all)                →  frontend   (port 80)
```

The frontend uses relative paths for all API calls, so the ingress handles routing to the correct service.

## Operations

### Check pod status

```bash
kubectl get pods -n kaboo
```

### View logs

```bash
kubectl logs -n kaboo -l app=kaboo-backend -f
kubectl logs -n kaboo -l app=kaboo-workflow-service -f
kubectl logs -n kaboo -l app=kaboo-frontend -f
```

### Helm release status

```bash
helm status kaboo -n kaboo
```

### Uninstall

```bash
helm uninstall kaboo -n kaboo
kubectl delete namespace kaboo
```
