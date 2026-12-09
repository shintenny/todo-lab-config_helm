{{/* 리소스 이름: fullnameOverride → 차트 이름 */}}
{{- define "todo-app.fullname" -}}
{{- default .Chart.Name .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
selector 라벨 — Deployment selector 는 생성 후 바꿀 수 없으므로(immutable)
Kustomize 시절과 똑같이 name 하나만 둔다. 여기에 라벨을 추가하면 기존 Deployment Sync 가 실패한다.
*/}}
{{- define "todo-app.selectorLabels" -}}
app.kubernetes.io/name: {{ include "todo-app.fullname" . }}
{{- end -}}

{{/* 메타데이터 라벨 (selector 에는 넣지 않음) */}}
{{- define "todo-app.labels" -}}
{{ include "todo-app.selectorLabels" . }}
{{- with .Values.environment }}
app.kubernetes.io/environment: {{ . }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}

{{/* 이미지: 태그가 비었거나 latest 면 렌더링 단계에서 실패시킨다 */}}
{{- define "todo-app.image" -}}
{{- $tag := required "image.tag 를 envs/<env>/values.yaml 에 커밋 SHA 로 지정하세요" .Values.image.tag -}}
{{- if eq (toString $tag) "latest" -}}
{{- fail "image.tag 에 latest 는 쓸 수 없습니다 — 커밋 SHA 를 쓰세요" -}}
{{- end -}}
{{- printf "%s:%s" .Values.image.repository (toString $tag) -}}
{{- end -}}
