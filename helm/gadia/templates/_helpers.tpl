{{- define "gadia.labels" -}}
app.kubernetes.io/name: gadia
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "gadia.selector" -}}
app.kubernetes.io/name: gadia
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "gadia.image" -}}
{{- with .Values.image -}}
{{ .repository }}{{ if .digest }}@{{ .digest }}{{ else }}:{{ .tag | default $.Chart.AppVersion }}{{ end }}
{{- end }}
{{- end }}

{{- /* What every pod has: no privilege, and no access to Kubernetes */ -}}
{{- define "gadia.pod" -}}
automountServiceAccountToken: false
# The addresses of the services would otherwise become settings
enableServiceLinks: false
securityContext:
  runAsNonRoot: true
  runAsUser: 1000
  runAsGroup: 1000
  fsGroup: 1000
  fsGroupChangePolicy: OnRootMismatch
  seccompProfile: { type: RuntimeDefault }
{{- with .Values.imagePullSecrets }}
imagePullSecrets: {{ toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.nodeSelector }}
nodeSelector: {{ toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.tolerations }}
tolerations: {{ toYaml . | nindent 2 }}
{{- end }}
{{- end }}

{{- define "gadia.container" -}}
securityContext:
  allowPrivilegeEscalation: false
  readOnlyRootFilesystem: true
  capabilities: { drop: [ALL] }
{{- end }}

{{- /* The settings that are not secret */ -}}
{{- define "gadia.settings" -}}
APP_URL: {{ printf "https://%s" .Values.domain | quote }}
DB_PORT: {{ .Values.database.port | quote }}
DB_SSL: {{ ternary "on" "off" .Values.database.tls | quote }}
TRUSTED_PROXIES: {{ .Values.trustedProxies | quote }}
{{ include "gadia.storage" . }}
{{- end }}

{{- define "gadia.storage" -}}
STORAGE_DISK: {{ .Values.storage.disk | quote }}
{{- if eq .Values.storage.disk "s3" }}
{{- with .Values.storage.s3 }}
S3_REGION: {{ .region | quote }}
S3_BUCKET: {{ .bucket | quote }}
S3_FORCE_PATH_STYLE: {{ .forcePathStyle | quote }}
{{- if .endpoint }}
S3_ENDPOINT: {{ .endpoint | quote }}
{{- end }}
{{- end }}
{{- end }}
{{- with .Values.env }}
{{ toYaml . }}
{{- end }}
{{- end }}

{{- define "gadia.env" -}}
envFrom:
  - secretRef: { name: {{ .Values.secretName | quote }} }
env:
  {{- range $name, $value := include "gadia.settings" . | fromYaml }}
  - { name: {{ $name }}, value: {{ $value | quote }} }
  {{- end }}
{{- end }}

{{- define "gadia.claim" -}}
{{ .Values.storage.existingClaim | default (printf "%s-files" .Release.Name) }}
{{- end }}
