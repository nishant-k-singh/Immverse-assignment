{{- define "platform-app.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "platform-app.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "platform-app.commonLabels" -}}
app.kubernetes.io/part-of: cloud-agnostic-platform
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/version: {{ .Values.image.version | default .Chart.AppVersion | quote }}
platform.io/environment: {{ .Values.environment | quote }}
platform.io/tenant: {{ .Values.tenant | quote }}
{{- end -}}

{{- define "platform-app.apiLabels" -}}
app.kubernetes.io/name: {{ include "platform-app.name" . }}-api
app.kubernetes.io/component: api
{{ include "platform-app.commonLabels" . }}
{{- end -}}

{{- define "platform-app.apiSelectorLabels" -}}
app.kubernetes.io/name: {{ include "platform-app.name" . }}-api
app.kubernetes.io/component: api
platform.io/tenant: {{ .Values.tenant | quote }}
{{- end -}}

{{- define "platform-app.workerLabels" -}}
app.kubernetes.io/name: {{ include "platform-app.name" . }}-worker
app.kubernetes.io/component: worker
{{ include "platform-app.commonLabels" . }}
{{- end -}}

{{- define "platform-app.workerSelectorLabels" -}}
app.kubernetes.io/name: {{ include "platform-app.name" . }}-worker
app.kubernetes.io/component: worker
platform.io/tenant: {{ .Values.tenant | quote }}
{{- end -}}

{{- define "platform-app.imageRef" -}}
{{- if .Values.image.digest -}}
{{- printf "%s@%s" .Values.image.repository .Values.image.digest -}}
{{- else -}}
{{- printf "%s:%s" .Values.image.repository (.Values.image.tag | default .Chart.AppVersion) -}}
{{- end -}}
{{- end -}}
