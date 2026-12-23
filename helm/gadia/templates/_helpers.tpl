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

{{- /* The tools of PostgreSQL, whose certificate is checked like Gadia does */ -}}
{{- define "gadia.postgres" -}}
{{- range $name, $key := dict "PGHOST" "DB_HOST" "PGUSER" "DB_USER" "PGPASSWORD" "DB_PASSWORD" "PGDATABASE" "DB_DATABASE" }}
- { name: {{ $name }}, valueFrom: { secretKeyRef: { name: {{ $.Values.secretName | quote }}, key: {{ $key }} } } }
{{- end }}
- { name: PGPORT, value: {{ .Values.database.port | quote }} }
- { name: PGCONNECT_TIMEOUT, value: "30" }
{{- if .Values.database.tls }}
- { name: PGSSLMODE, value: verify-full }
- { name: PGSSLROOTCERT, value: /work/ca.pem }
{{- end }}
{{- end }}

{{- define "gadia.prepare" -}}
image: {{ include "gadia.image" . | quote }}
imagePullPolicy: {{ .Values.image.pullPolicy }}
command: [node, /scripts/prepare.mjs]
{{ include "gadia.container" . }}
{{- end }}

{{- define "gadia.ca" -}}
- { name: DB_SSL_CA_BASE64, valueFrom: { secretKeyRef: { name: {{ .Values.secretName | quote }}, key: DB_SSL_CA_BASE64, optional: true } } }
{{- end }}
