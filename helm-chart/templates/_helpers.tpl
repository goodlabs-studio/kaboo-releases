{{- define "kaboo.fullname" -}}
{{- .Release.Name }}
{{- end }}

{{- define "kaboo.labels" -}}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/instance: {{ .Release.Name }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end }}
