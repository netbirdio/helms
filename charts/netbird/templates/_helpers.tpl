{{/* Chart naming. */}}
{{- define "netbird.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "netbird.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "netbird.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "netbird.namespace" -}}
{{- default .Release.Namespace .Values.global.namespace -}}
{{- end -}}

{{/* Component namespace: <component>.namespace, else global.namespace, else the release namespace. Context: root, component. */}}
{{- define "netbird.componentNamespace" -}}
{{- $values := ternary .root.Values.dashboard (get .root.Values.backend.split .component) (eq .component "dashboard") -}}
{{- default (include "netbird.namespace" .root) $values.namespace -}}
{{- end -}}

{{/* The edition, after checking it is community or enterprise. Context: root.
Unset means community: helm upgrade --reuse-values renders with the old release's
values, which predate the edition key. */}}
{{- define "netbird.edition" -}}
{{- $edition := toString (default "community" .Values.edition) -}}
{{- if not (has $edition (list "community" "enterprise")) -}}
{{- fail (printf "edition must be community or enterprise, not %q" $edition) -}}
{{- end -}}
{{- $edition -}}
{{- end -}}

{{/* Each edition's default image per component; an empty image.repository or image.tag takes these. Bump them together with Chart.yaml's appVersion. */}}
{{- define "netbird.editionImages" -}}
community:
  dashboard: {repository: netbirdio/dashboard, tag: v2.96.0}
  management: {repository: netbirdio/management, tag: 0.82.0}
  signal: {repository: netbirdio/signal, tag: 0.82.0}
enterprise:
  dashboard: {repository: ghcr.io/netbirdio/dashboard-cloud, tag: v2.96.0}
  management: {repository: ghcr.io/netbirdio/management-cloud, tag: 0.82.0-enterprise.1}
  signal: {repository: ghcr.io/netbirdio/signal-cloud, tag: 0.82.0-enterprise.1}
{{- end -}}

{{/* Image reference: [global.imageRegistry/]repository, then @digest or :tag, with tagSuffix appended unless the tag already ends with it. With component, an empty repository or tag takes the edition's default. Context: root, image, component (optional), tagSuffix (optional). */}}
{{- define "netbird.image" -}}
{{- $image := .image -}}
{{- with .component -}}
{{- $editions := include "netbird.editionImages" $.root | fromYaml -}}
{{- $edition := include "netbird.edition" $.root -}}
{{- if eq $edition "enterprise" -}}
{{- /* A community image left in the values (helm upgrade --reuse-values keeps the old
chart's defaults) would keep the community build, or ask the enterprise repository
for a tag it does not have. */ -}}
{{- $community := index $editions "community" . -}}
{{- $enterprise := index $editions "enterprise" . -}}
{{- if or (eq (toString $image.repository) $community.repository) (and (ne $community.tag $enterprise.tag) (eq (toString $image.tag) $community.tag)) -}}
{{- fail (printf "%s.image (repository %q, tag %q) is the community image; with edition: enterprise, clear its repository, tag and digest (see docs/enterprise.md)" (ternary "dashboard" (printf "backend.split.%s" .) (eq . "dashboard")) (toString (default "" $image.repository)) (toString (default "" $image.tag))) -}}
{{- end -}}
{{- end -}}
{{- $default := index $editions $edition . -}}
{{- $image = merge (dict "repository" (default $default.repository $image.repository) "tag" (default $default.tag (toString (default "" $image.tag)))) $image -}}
{{- end -}}
{{- $repository := $image.repository -}}
{{- with .root.Values.global.imageRegistry -}}{{- $repository = printf "%s/%s" (trimSuffix "/" .) $repository -}}{{- end -}}
{{- if $image.digest -}}
{{- printf "%s@%s" $repository $image.digest -}}
{{- else -}}
{{- $tag := toString $image.tag -}}
{{- with .tagSuffix -}}{{- if not (hasSuffix . $tag) -}}{{- $tag = printf "%s%s" $tag . -}}{{- end -}}{{- end -}}
{{- printf "%s:%s" $repository $tag -}}
{{- end -}}
{{- end -}}

{{/* Restricted Pod Security Standard defaults for rootless components. Context: kind (pod, backendPod or container). */}}
{{- define "netbird.rootlessSecurityContext" -}}
{{- if eq .kind "container" -}}
allowPrivilegeEscalation: false
capabilities:
  drop:
    - ALL
{{- else -}}
runAsNonRoot: true
{{- if eq .kind "backendPod" }}
{{- /* The backend images default to root. */}}
runAsUser: 65532
runAsGroup: 65532
fsGroup: 65532
{{- end }}
seccompProfile:
  type: RuntimeDefault
{{- end -}}
{{- end -}}

{{/*
Security context: the rootless defaults when rootless is set, then each key of
securityContext replaces its default (null removes it). Pod contexts lose
runAsUser, runAsGroup and fsGroup on OpenShift.
Context: root, rootless, kind (pod, backendPod or container), securityContext.
*/}}
{{- define "netbird.securityContext" -}}
{{- $context := dict -}}
{{- if .rootless -}}
{{- $context = include "netbird.rootlessSecurityContext" . | fromYaml -}}
{{- end -}}
{{- range $key, $value := default dict .securityContext -}}
{{- if kindIs "invalid" $value -}}
{{- $_ := unset $context $key -}}
{{- else -}}
{{- $_ := set $context $key $value -}}
{{- end -}}
{{- end -}}
{{- if ne .kind "container" -}}
{{- $mode := .root.Values.global.compatibility.openshift.adaptSecurityContext -}}
{{- if not (has $mode (list "auto" "force" "disabled")) -}}
{{- fail (printf "global.compatibility.openshift.adaptSecurityContext must be auto, force or disabled, got %q" $mode) -}}
{{- end -}}
{{- if or (eq $mode "force") (and (eq $mode "auto") (.root.Capabilities.APIVersions.Has "security.openshift.io/v1")) -}}
{{- $context = omit $context "runAsUser" "runAsGroup" "fsGroup" -}}
{{- end -}}
{{- end -}}
{{- toYaml $context -}}
{{- end -}}

{{/* Container port: container.port, else rootlessPort when rootless, else 80. Context: values, rootlessPort. */}}
{{- define "netbird.containerPort" -}}
{{- if not (kindIs "invalid" .values.container.port) -}}
{{- .values.container.port -}}
{{- else if .values.rootless -}}
{{- .rootlessPort -}}
{{- else -}}
80
{{- end -}}
{{- end -}}

{{/* Generic component metadata. Context: root, component. */}}
{{- define "netbird.componentName" -}}
{{- $prefixLength := sub 62 (len .component) -}}
{{- $prefix := include "netbird.fullname" .root | trunc (int $prefixLength) | trimSuffix "-" -}}
{{- printf "%s-%s" $prefix .component -}}
{{- end -}}

{{/* Selectors are immutable: keep the v1 form <chart name>-<component>, without the release name. */}}
{{- define "netbird.selectorLabels" -}}
app.kubernetes.io/name: {{ printf "%s-%s" (include "netbird.name" .root | trunc (int (sub 62 (len .component))) | trimSuffix "-") .component }}
app.kubernetes.io/instance: {{ .root.Release.Name }}
{{- end -}}

{{- define "netbird.labels" -}}
helm.sh/chart: {{ include "netbird.chart" .root }}
{{ include "netbird.selectorLabels" . }}
{{- if .root.Chart.AppVersion }}
app.kubernetes.io/version: {{ .root.Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .root.Release.Service }}
app.kubernetes.io/component: {{ .component }}
{{- end -}}

{{/* Context: root, component, values. */}}
{{- define "netbird.serviceAccountName" -}}
{{- if .values.serviceAccount.create -}}
{{- default (include "netbird.componentName" (dict "root" .root "component" .component)) .values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/* One env entry: a literal, or a map holding only valueFrom, so a parent chart's default can be replaced per key. Context: name, value. */}}
{{- define "netbird.envEntry" -}}
- name: {{ .name }}
{{- if kindIs "map" .value }}
{{- if or (ne (len .value) 1) (not (hasKey .value "valueFrom")) }}
{{- fail (printf "env.%s must be a string or a map with only valueFrom" .name) }}
{{- end }}
  {{- toYaml .value | nindent 2 }}
{{- else }}
  value: {{ .value | quote }}
{{- end }}
{{- end -}}

{{/* User-supplied environment entries. Context: values, reserved (names the chart sets). */}}
{{- define "netbird.env" -}}
{{- $names := list -}}
{{- range $key := keys .values.env -}}{{- $names = append $names $key -}}{{- end -}}
{{- range .values.envRaw -}}{{- $names = append $names (get . "name") -}}{{- end -}}
{{- range $key := keys .values.envFromSecret -}}{{- $names = append $names $key -}}{{- end -}}
{{- $seen := default list .reserved -}}
{{- range $name := $names -}}
{{- if has $name $seen -}}
{{- fail (printf "environment variable %s is set more than once; it is either set by the chart or repeated across env, envRaw and envFromSecret" $name) -}}
{{- end -}}
{{- $seen = append $seen $name -}}
{{- end -}}
{{- range $key := keys .values.env | sortAlpha }}
{{ include "netbird.envEntry" (dict "name" $key "value" (index $.values.env $key)) }}
{{- end }}
{{- with .values.envRaw }}
{{ toYaml . }}
{{- end }}
{{- range $key := keys .values.envFromSecret | sortAlpha }}
{{- $reference := index $.values.envFromSecret $key -}}
{{- $parts := splitList "/" $reference -}}
{{- if ne (len $parts) 2 -}}
{{- fail (printf "%s envFromSecret reference must use secretName/secretKey" $key) -}}
{{- end }}
- name: {{ $key }}
  valueFrom:
    secretKeyRef:
      name: {{ index $parts 0 }}
      key: {{ index $parts 1 }}
{{- end }}
{{- end -}}

{{/* Validate an optional Secret key selector. Context: ref, value, path. */}}
{{- define "netbird.validateSecretRef" -}}
{{- with .ref -}}
{{- if not (kindIs "map" .) -}}
{{- fail (printf "%s must be an object with name and key" $.path) -}}
{{- end -}}
{{- if not (get . "name") -}}
{{- fail (printf "%s.name is required" $.path) -}}
{{- end -}}
{{- if not (get . "key") -}}
{{- fail (printf "%s.key is required" $.path) -}}
{{- end -}}
{{- if not (empty $.value) -}}
{{- fail (printf "%s and %s are mutually exclusive" (trimSuffix "Ref" $.path) $.path) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Render a validated Secret key selector. Context: ref, value, path. */}}
{{- define "netbird.secretKeyRef" -}}
{{- include "netbird.validateSecretRef" . -}}
name: {{ get .ref "name" | quote }}
key: {{ get .ref "key" | quote }}
{{- end -}}

{{/* Fail unless an inline value or a reference is set. Context: value, ref, path, hint (optional). */}}
{{- define "netbird.requireSecret" -}}
{{- if and (empty .value) (empty .ref) -}}
{{- fail (printf "%s or %sRef is required%s" .path .path (ternary "" (printf "; %s" .hint) (empty .hint))) -}}
{{- end -}}
{{- end -}}

{{/*
Whether a secret field is served from a Secret instead of the ConfigMap.
Inline values that are already management placeholders ({{ .ENV }}) stay inline.
Context: value, ref. Returns "true" or "".
*/}}
{{- define "netbird.externalize" -}}
{{- $value := toString (default "" .value) -}}
{{- if or .ref (and $value (not (regexMatch "^\\s*\\{\\{.*\\}\\}\\s*$" $value))) -}}true{{- end -}}
{{- end -}}

{{/* Pod checksum over values that may hold inline secrets. Context: root, data. */}}
{{- define "netbird.credentialsChecksum" -}}
{{- /* ponytail: release-scoped salt stops precomputed lookups only; weak inline secrets stay guessable, use *Ref for those. */ -}}
{{- printf "%s/%s/%s" (include "netbird.namespace" .root) .root.Release.Name (toJson .data) | sha256sum -}}
{{- end -}}

{{/* The split management embedded-IDP owner field consumes a bcrypt hash. */}}
{{- define "netbird.passwordHash" -}}
{{- $password := toString (default "" .password) -}}
{{- if $password -}}
{{- $checksum := sha256sum $password -}}
{{- $existing := lookup "v1" "Secret" (include "netbird.componentNamespace" (dict "root" .root "component" "management")) .name -}}
{{- if and $existing (hasKey $existing.data .hashKey) (hasKey $existing.data .checksumKey) (eq ((index $existing.data .checksumKey) | b64dec) $checksum) -}}
{{- index $existing.data .hashKey | b64dec -}}
{{- else -}}
{{- htpasswd "netbird" $password | trimPrefix "netbird:" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
topologySpreadConstraints for a component's pod spec: the user's value, or, when
"spread" is true, a soft spread over zones and nodes. Args: root, component, values, spread.
*/}}
{{- define "netbird.topologySpreadConstraints" -}}
{{- if .values.topologySpreadConstraints }}
topologySpreadConstraints:
  {{- toYaml .values.topologySpreadConstraints | nindent 2 }}
{{- else if .spread }}
topologySpreadConstraints:
  {{- range $key := list "topology.kubernetes.io/zone" "kubernetes.io/hostname" }}
  - maxSkew: 1
    topologyKey: {{ $key }}
    whenUnsatisfiable: ScheduleAnyway
    labelSelector:
      matchLabels:
        {{- include "netbird.selectorLabels" (dict "root" $.root "component" $.component) | nindent 8 }}
  {{- end }}
{{- end }}
{{- end }}

{{/*
PodDisruptionBudget for a component with more than one replica, unless
podDisruptionBudget.enabled is false. Args: root, component, values.
*/}}
{{- define "netbird.podDisruptionBudget" -}}
{{- if and .values.podDisruptionBudget.enabled (gt (int .values.replicaCount) 1) }}
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: {{ include "netbird.componentName" (dict "root" .root "component" .component) }}
  namespace: {{ include "netbird.componentNamespace" (dict "root" .root "component" .component) }}
  labels:
    {{- include "netbird.labels" (dict "root" .root "component" .component) | nindent 4 }}
spec:
  maxUnavailable: {{ .values.podDisruptionBudget.maxUnavailable }}
  selector:
    matchLabels:
      {{- include "netbird.selectorLabels" (dict "root" .root "component" .component) | nindent 6 }}
{{- end }}
{{- end }}
