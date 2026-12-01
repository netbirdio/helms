#!/usr/bin/env bash
# Render-only chart checks. Run: charts/netbird/tests/render.sh
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
render() { helm template t "$chart" --namespace netbird "$@"; }
fails_with() { local want="$1"; shift; local out; if out="$(render "$@" 2>&1)"; then echo "FAIL: render passed, want error: $want"; exit 1; fi; grep -qiF -- "$want" <<<"$out" || { echo "FAIL: want error '$want', got: $out"; exit 1; }; }
has() { grep -qF -- "$1" <<<"$2" || { echo "FAIL: missing '$1'"; exit 1; }; }
lacks() { ! grep -qF -- "$1" <<<"$2" || { echo "FAIL: unexpected '$1'"; exit 1; }; }

required=(
  --set backend.split.management.config.dataStoreEncryptionKey=datastore-key
  --set backend.split.management.config.embeddedIdp.sessionCookieEncryptionKey=cookie-key
  --set backend.split.relay.config.authSecret=relay-secret
)

# 1. No generation: every required credential needs a value or a ref.
fails_with "backend.split.relay.config.authSecretRef is required" "${required[@]:0:4}"
fails_with "dataStoreEncryptionKeyRef is required" "${required[@]:2:4}"
fails_with "sessionCookieEncryptionKeyRef is required" "${required[@]:0:2}" "${required[@]:4:2}"

# 2. Rendering is deterministic without a cluster.
a="$(render "${required[@]}" --set backend.split.management.config.embeddedIdp.owner.email=a@b.c --set backend.split.management.config.embeddedIdp.owner.password=pw)"
b="$(render "${required[@]}" --set backend.split.management.config.embeddedIdp.owner.email=a@b.c --set backend.split.management.config.embeddedIdp.owner.password=pw | sed '/owner-password-hash/d')"
test "$(sed '/owner-password-hash/d' <<<"$a")" = "$b" || { echo "FAIL: renders differ"; exit 1; }

# 3. The cookie key is not required when the embedded IdP is disabled.
out="$(render "${required[@]:0:2}" "${required[@]:4:2}" --set backend.split.management.config.embeddedIdp.enabled=false)"
lacks NB_IDP_SESSION_COOKIE_ENCRYPTION_KEY "$out"
lacks idp-session-cookie-encryption-key "$out"

# 4. Inline secret fields go to the Secret, never the ConfigMap.
out="$(render "${required[@]}" \
  --set backend.split.management.config.turnConfig.secret=turn-secret-value \
  --set backend.split.management.config.signal.password=signal-password-value \
  --set 'backend.split.management.config.stuns[0].uri=stun:x:3478' --set 'backend.split.management.config.stuns[0].password=stun-password-value' \
  --set 'backend.split.management.config.turnConfig.turns[0].uri=turn:x:3478' --set 'backend.split.management.config.turnConfig.turns[0].password=turn-password-value' \
  --set backend.split.management.config.embeddedIdp.storage.config.dsn=dsn-value)"
configmap="$(awk '/^kind: ConfigMap/,/^---/' <<<"$out")"
for v in turn-secret-value signal-password-value stun-password-value turn-password-value dsn-value; do
  lacks "$v" "$configmap"; has "$v" "$out"
done
for p in NB_MANAGEMENT_TURN_SECRET NB_MANAGEMENT_SIGNAL_PASSWORD NB_MANAGEMENT_STUN_PASSWORD_0 NB_MANAGEMENT_TURN_PASSWORD_0 NB_IDP_STORAGE_DSN; do
  has "{{ .$p }}" "$configmap"
done

# 5. Inline values that are already placeholders stay in the ConfigMap.
out="$(render "${required[@]}" --set-json 'backend.split.management.config.turnConfig.secret="{{ .MY_TURN }}"')"
has '"secret": "{{ .MY_TURN }}"' "$out"
lacks NB_MANAGEMENT_TURN_SECRET "$out"

# 6. References only: the chart renders no Secret.
out="$(render --values "$chart/tests/values/secret-refs.yaml")"
lacks "kind: Secret" "$out"

# 7. A user env var cannot shadow a chart-managed one.
fails_with "NB_AUTH_SECRET is set more than once" "${required[@]}" --set backend.split.relay.envFromSecret.NB_AUTH_SECRET=s/k
fails_with "NB_RELAY_AUTH_SECRET is set more than once" "${required[@]}" --set backend.split.management.env.NB_RELAY_AUTH_SECRET=x

# 8. Selectors keep the v1 form <chart>-<component>, for any release name.
out="$(render "${required[@]}")"
has "app.kubernetes.io/name: netbird-management" "$out"
lacks "app.kubernetes.io/name: t-netbird" "$out"

# 9. A v1 values file (top-level management/signal/relay) is rejected.
fails_with "additional propert" "${required[@]}" --set management.enabled=true
fails_with "imagePullSecrets" "${required[@]}" --set "dashboard.imagePullSecrets[0].name=r"

# 9b. A long nameOverride keeps the component suffix, so selectors stay distinct.
out="$(render "${required[@]}" --set nameOverride=$(printf 'n%.0s' {1..70}))"
[ "$(grep -o 'app.kubernetes.io/name: .*' <<<"$out" | sort -u | wc -l)" -ge 4 ] || { echo "FAIL: selectors collide with a long nameOverride"; exit 1; }
has "nnnnnn-management" "$out"

# 10. One ServiceMonitor per component with metrics, selecting only that component.
out="$(render "${required[@]}" --set metrics.serviceMonitor.enabled=true --set backend.split.signal.metrics.enabled=true --show-only templates/monitoring/service-monitor.yaml)"
test "$(grep -c "^kind: ServiceMonitor" <<<"$out")" = 1 || { echo "FAIL: want 1 ServiceMonitor"; exit 1; }
has "app.kubernetes.io/name: netbird-signal" "$out"

# 11. Embedded IdP disabled: no embeddedIdp block in management.json.
out="$(render "${required[@]:0:2}" "${required[@]:4:2}" --set backend.split.management.config.embeddedIdp.enabled=false --show-only templates/split/management/configmap.yaml)"
lacks '"embeddedIdp"' "$out"

# 12. Single-account mode is a typed value; "" turns it off, which the embedded IdP does not support.
fails_with "required while the embedded IdP is enabled" "${required[@]}" --set backend.split.management.server.singleAccountModeDomain=
out="$(render "${required[@]:0:2}" "${required[@]:4:2}" --set backend.split.management.config.embeddedIdp.enabled=false --set backend.split.management.server.singleAccountModeDomain= --show-only templates/split/management/deployment.yaml)"
has "--disable-single-account-mode=true" "$out"
lacks "--single-account-mode-domain" "$out"

# 12b. Empty dashboard redirects follow the IdP mode.
out="$(render "${required[@]}" --show-only templates/dashboard/deployment.yaml)"
has '/nb-silent-auth' "$out"
out="$(render "${required[@]:0:2}" "${required[@]:4:2}" --set backend.split.management.config.embeddedIdp.enabled=false --show-only templates/dashboard/deployment.yaml)"
lacks '/nb-auth' "$out"

# 13. postgres needs a DSN, served from a Secret; mysql is rejected.
fails_with "storeConfig.dsnRef is required" "${required[@]}" --set backend.split.management.config.storeConfig.engine=postgres
fails_with "removed the mysql store" "${required[@]}" --set backend.split.management.config.storeConfig.engine=mysql
out="$(render "${required[@]}" --set backend.split.management.config.storeConfig.engine=postgres --set backend.split.management.config.storeConfig.dsn=dsn-value)"
has NB_STORE_ENGINE_POSTGRES_DSN "$out"
lacks dsn-value "$(awk '/^kind: ConfigMap/,/^---/' <<<"$out")"

# 14. Persistence: Recreate strategy and a kept PVC.
out="$(render "${required[@]}")"
has "type: Recreate" "$out"
has "helm.sh/resource-policy: keep" "$out"

# 15. Per-component enabled and namespace: a relay-only render needs only relay values.
out="$(render --set backend.split.relay.config.authSecret=relay-secret --set dashboard.enabled=false --set backend.split.management.enabled=false --set backend.split.signal.enabled=false --set backend.split.relay.namespace=edge)"
test "$(grep "app.kubernetes.io/component:" <<<"$out" | sort -u | tr -d ' ')" = "app.kubernetes.io/component:relay" || { echo "FAIL: relay-only render has other components"; exit 1; }
test "$(grep "^  namespace:" <<<"$out" | sort -u | tr -d ' ')" = "namespace:edge" || { echo "FAIL: relay namespace"; exit 1; }

# 16. Management keeps its own copy of the relay secret, so namespaces can differ.
out="$(render "${required[@]}" --set backend.split.relay.namespace=edge --show-only templates/split/management/secret.yaml)"
has "relay-auth-secret" "$out"

# 17. appProtocol h2c on the management http and signal grpc ports only.
out="$(render "${required[@]}")"
test "$(grep -c "appProtocol: kubernetes.io/h2c" <<<"$out")" = 2 || { echo "FAIL: want 2 h2c ports"; exit 1; }

# 18. Image digest and global registry.
out="$(render "${required[@]}" --set global.imageRegistry=reg.example.com --set backend.split.relay.image.digest=sha256:abc --show-only templates/split/relay/workload.yaml)"
has 'image: "reg.example.com/netbirdio/relay@sha256:abc"' "$out"

# 19. Fixed STUN node ports.
out="$(render "${required[@]}" --set backend.split.relay.config.stun.enabled=true --set backend.split.relay.stunService.enabled=true --set backend.split.relay.stunService.type=NodePort --set-json 'backend.split.relay.stunService.nodePorts={"3478":30478}' --show-only templates/split/relay/stun-service.yaml)"
has "nodePort: 30478" "$out"
out="$(render "${required[@]}" --set backend.split.relay.config.stun.enabled=true --set backend.split.relay.stunService.enabled=true --set backend.split.relay.stunService.type=ClusterIP --set-json 'backend.split.relay.stunService.nodePorts={"3478":30478}' --show-only templates/split/relay/stun-service.yaml)"
lacks "nodePort" "$out"

# 20. rootless is off by default: no security context, port 80.
out="$(render "${required[@]}")"
lacks "runAsNonRoot" "$out"
test "$(grep -c "containerPort: 80$" <<<"$out")" = 3 || { echo "FAIL: want port 80 on dashboard, management and signal"; exit 1; }
has 'image: "netbirdio/dashboard:v2.96.0"' "$out"

# 20b. examples/rootless: restricted Pod Security; OpenShift drops the fixed IDs.
rootless=(--values "$chart/examples/rootless/values.yaml")
out="$(render "${required[@]}" "${rootless[@]}")"
test "$(grep -c "runAsNonRoot: true" <<<"$out")" = 4 || { echo "FAIL: want runAsNonRoot on 4 pods"; exit 1; }
test "$(grep -c "allowPrivilegeEscalation: false" <<<"$out")" = 4 || { echo "FAIL: want allowPrivilegeEscalation false on 4 containers"; exit 1; }
test "$(grep -c "runAsUser: 65532" <<<"$out")" = 3 || { echo "FAIL: want runAsUser on 3 backend pods"; exit 1; }
test "$(grep -c "containerPort: 8080$" <<<"$out")" = 2 || { echo "FAIL: want port 8080 on dashboard and management"; exit 1; }
has "containerPort: 10000" "$out"
has 'image: "netbirdio/dashboard:v2.96.0-rootless"' "$out"
! grep -qE "containerPort: (80|443)$" <<<"$out" || { echo "FAIL: privileged container port"; exit 1; }
out="$(render "${required[@]}" "${rootless[@]}" --api-versions security.openshift.io/v1)"
lacks "runAsUser" "$out"; lacks "runAsGroup" "$out"; lacks "fsGroup" "$out"
has "runAsNonRoot: true" "$out"
out="$(render "${required[@]}" "${rootless[@]}" --api-versions security.openshift.io/v1 --set global.compatibility.openshift.adaptSecurityContext=disabled)"
has "runAsUser: 65532" "$out"
lacks "runAsUser" "$(render "${required[@]}" "${rootless[@]}" --set global.compatibility.openshift.adaptSecurityContext=force)"
fails_with "adaptSecurityContext must be auto, force or disabled" "${required[@]}" --set global.compatibility.openshift.adaptSecurityContext=yes

# 20c. rootless per component; user keys replace defaults, null removes one, a numeric port wins.
out="$(render "${required[@]}" --set backend.split.relay.rootless=true)"
test "$(grep -c "runAsNonRoot: true" <<<"$out")" = 1 || { echo "FAIL: want runAsNonRoot on relay only"; exit 1; }
out="$(render "${required[@]}" --set backend.split.signal.rootless=true \
  --set backend.split.signal.pod.securityContext.runAsUser=1000 --set backend.split.signal.pod.securityContext.fsGroup=null \
  --set backend.split.signal.container.port=9999 --show-only templates/split/signal/deployment.yaml)"
has "runAsUser: 1000" "$out"; has "runAsGroup: 65532" "$out"; lacks "fsGroup" "$out"
has "containerPort: 9999" "$out"; has "--port=9999" "$out"

# 20d. A rootless dashboard runs the -rootless tag variant; an explicit variant or a digest is kept.
out="$(render "${required[@]}" --set dashboard.rootless=true --set dashboard.image.tag=v2.96.0-rootless --show-only templates/dashboard/deployment.yaml)"
has 'image: "netbirdio/dashboard:v2.96.0-rootless"' "$out"
out="$(render "${required[@]}" --set dashboard.rootless=true --set dashboard.image.digest=sha256:abc --show-only templates/dashboard/deployment.yaml)"
has 'image: "netbirdio/dashboard@sha256:abc"' "$out"

# 21. Without persistence, management still gets a writable data directory.
out="$(render "${required[@]}" --set backend.split.management.persistence.enabled=false --show-only templates/split/management/deployment.yaml)"
has "emptyDir: {}" "$out"
has "mountPath: /var/lib/netbird" "$out"

# 22. 0.77.0 fields reach the environment.
out="$(render "${required[@]}" --set-string backend.split.signal.config.pprofAddress=127.0.0.1:6061 --set-string backend.split.relay.config.trustedProxies=10.0.0.0/8)"
grep -A1 "name: NB_PPROF_ADDR" <<<"$out" | grep -qF '"127.0.0.1:6061"' || { echo "FAIL: NB_PPROF_ADDR"; exit 1; }
grep -A1 "name: NB_TRUSTED_PROXIES" <<<"$out" | grep -qF '"10.0.0.0/8"' || { echo "FAIL: NB_TRUSTED_PROXIES"; exit 1; }

# 23. env takes a valueFrom map, for backends and the dashboard, and rejects anything else in a map.
out="$(render "${required[@]}" \
  --set backend.split.management.env.FROM_SECRET.valueFrom.secretKeyRef.name=s \
  --set backend.split.management.env.FROM_SECRET.valueFrom.secretKeyRef.key=k \
  --set dashboard.env.AUTH_AUDIENCE.valueFrom.secretKeyRef.name=dash \
  --set dashboard.env.AUTH_AUDIENCE.valueFrom.secretKeyRef.key=aud)"
grep -A4 "name: FROM_SECRET" <<<"$out" | grep -qF "name: s" || { echo "FAIL: env valueFrom"; exit 1; }
grep -A4 "name: AUTH_AUDIENCE" <<<"$out" | grep -qF "name: dash" || { echo "FAIL: dashboard env valueFrom"; exit 1; }
fails_with "env.BAD must be a string or a map with only valueFrom" "${required[@]}" --set backend.split.signal.env.BAD.value=x

# 24. More than one relay needs a per-pod address; a malformed template is rejected.
fails_with "replicaCount > 1 needs backend.split.relay.config.exposedAddressTemplate" "${required[@]}" --set backend.split.relay.replicaCount=2
fails_with "must contain %d exactly once" "${required[@]}" --set backend.split.relay.config.exposedAddressTemplate=rels://relay.example.com:443/relay
fails_with "must contain %d exactly once" "${required[@]}" --set backend.split.relay.config.exposedAddressTemplate=rels://relay-%d-%d.example.com:443/relay
fails_with "must look like rels://relay-%d.example.com:443/relay" "${required[@]}" --set backend.split.relay.config.exposedAddressTemplate=https://relay-%d.example.com/relay
fails_with "must put %d in the hostname" "${required[@]}" --set backend.split.relay.config.exposedAddressTemplate=rels://netbird.example.com:443/relay-%d
fails_with "must put %d in the hostname" "${required[@]}" --set backend.split.relay.config.exposedAddressTemplate=rels://netbird.example.com:44%d/relay
fails_with "externalIPs cannot be used with more than one per-pod relay" "${required[@]}" --set backend.split.relay.replicaCount=2 --set backend.split.relay.config.exposedAddressTemplate=rels://relay-%d.example.com:443/relay --set "backend.split.relay.service.externalIPs[0]=203.0.113.10"
render "${required[@]}" --set backend.split.relay.config.exposedAddressTemplate=rels://relay-%d.example.com:443/relay --set "backend.split.relay.service.externalIPs[0]=203.0.113.10" >/dev/null
fails_with "shorten fullnameOverride" "${required[@]}" --set backend.split.relay.config.exposedAddressTemplate=rels://relay-%d.x:443/relay --set fullnameOverride=$(printf 'n%.0s' {1..50})

# 25. Per-pod relays: a StatefulSet with one address, Service and ingress rule per pod, all advertised by management.
perPod=(--set backend.split.relay.replicaCount=2 --set backend.split.relay.config.exposedAddressTemplate=rels://relay-%d.example.com:443/relay --set backend.split.relay.ingress.enabled=true)
out="$(render "${required[@]}" "${perPod[@]}")"
workload="$(render "${required[@]}" "${perPod[@]}" --show-only templates/split/relay/workload.yaml)"
has "kind: StatefulSet" "$workload"; lacks "kind: Deployment" "$workload"
has 'exposed-address=rels://relay-$(RELAY_POD_INDEX).example.com:443/relay' "$workload"
has "fieldPath: metadata.labels['apps.kubernetes.io/pod-index']" "$workload"
has "serviceName: t-netbird-relay-headless" "$workload"
has "topologyKey: topology.kubernetes.io/zone" "$workload"
has "statefulset.kubernetes.io/pod-name: t-netbird-relay-1" "$out"
ingress="$(render "${required[@]}" "${perPod[@]}" --show-only templates/split/relay/ingress.yaml)"
has 'host: "relay-1.example.com"' "$ingress"; has "name: t-netbird-relay-1" "$ingress"; lacks 'host: "netbird.example.com"' "$ingress"
has '"rels://relay-0.example.com:443/relay",' "$out"; has '"rels://relay-1.example.com:443/relay"' "$out"
has "kind: PodDisruptionBudget" "$out"
lacks "kind: PodDisruptionBudget" "$(render "${required[@]}" "${perPod[@]}" --set backend.split.relay.podDisruptionBudget.enabled=false)"
lacks "kind: PodDisruptionBudget" "$(render "${required[@]}" "${perPod[@]}" --set backend.split.relay.replicaCount=1)"
fails_with "RELAY_POD_INDEX is set more than once" "${required[@]}" "${perPod[@]}" --set backend.split.relay.env.RELAY_POD_INDEX=x

# 26. Only per-pod Services carry metrics, so a ServiceMonitor scrapes each relay once.
out="$(render "${required[@]}" "${perPod[@]}" --set backend.split.relay.config.metrics.enabled=true --show-only templates/split/relay/service.yaml)"
test "$(grep -c "name: metrics" <<<"$out")" = 2 || { echo "FAIL: want metrics on the 2 per-pod Services only"; exit 1; }

# 27. Editions: empty image fields take the edition's defaults; the relay has no enterprise build.
out="$(render "${required[@]}")"
has 'image: "netbirdio/management:0.82.0"' "$out"; has 'image: "netbirdio/signal:0.82.0"' "$out"
lacks NB_SINGLE_INSTANCE_MODE "$out"; lacks SINGLE_NODE_MODE "$out"; lacks NETBIRD_ENCRYPTION_KEY "$out"
enterprise=(--set edition=enterprise)
out="$(render "${required[@]}" "${enterprise[@]}")"
has 'image: "ghcr.io/netbirdio/management-cloud:0.82.0-enterprise.1"' "$out"
has 'image: "ghcr.io/netbirdio/signal-cloud:0.82.0-enterprise.1"' "$out"
has 'image: "ghcr.io/netbirdio/dashboard-cloud:v2.96.0"' "$out"
has 'image: "netbirdio/relay:0.82.0"' "$out"
has 'image: "ghcr.io/netbirdio/dashboard-cloud:v2.96.0-rootless"' "$(render "${required[@]}" "${enterprise[@]}" --set dashboard.rootless=true)"
has 'image: "ghcr.io/netbirdio/management-cloud:0.82.0-enterprise.2"' "$(render "${required[@]}" "${enterprise[@]}" --set backend.split.management.image.tag=0.82.0-enterprise.2)"
has 'image: "mirror.example.com/management-cloud:0.82.0-enterprise.1"' "$(render "${required[@]}" "${enterprise[@]}" --set backend.split.management.image.repository=mirror.example.com/management-cloud)"
fails_with "must be one of" "${required[@]}" --set edition=pro
# A community image left in the values fails under enterprise, instead of keeping
# the community build or asking the enterprise repository for a community tag.
fails_with "backend.split.management.image (repository \"netbirdio/management\", tag \"\") is the community image" "${required[@]}" "${enterprise[@]}" --set backend.split.management.image.repository=netbirdio/management
fails_with "backend.split.signal.image (repository \"\", tag \"0.82.0\") is the community image" "${required[@]}" "${enterprise[@]}" --set backend.split.signal.image.tag=0.82.0
fails_with "dashboard.image (repository \"netbirdio/dashboard\"" "${required[@]}" "${enterprise[@]}" --set dashboard.image.repository=netbirdio/dashboard
# The dashboard tag is the same in both editions, so a leftover one is fine.
has 'image: "ghcr.io/netbirdio/dashboard-cloud:v2.96.0"' "$(render "${required[@]}" "${enterprise[@]}" --set dashboard.image.tag=v2.96.0 --show-only templates/dashboard/deployment.yaml)"
# A release from before the edition key (helm upgrade --reuse-values) renders as community.
has "image: \"netbirdio/management:0.82.0\"" "$(render "${required[@]}" --set edition=null --show-only templates/split/management/deployment.yaml)"

# 28. Enterprise environment: single instance, and the integrations store shares the datastore key.
grep -A1 "name: NB_SINGLE_INSTANCE_MODE" <<<"$out" | grep -qF '"true"' || { echo "FAIL: NB_SINGLE_INSTANCE_MODE"; exit 1; }
grep -A1 "name: SINGLE_NODE_MODE" <<<"$out" | grep -qF '"true"' || { echo "FAIL: SINGLE_NODE_MODE"; exit 1; }
grep -A4 "name: NETBIRD_ENCRYPTION_KEY" <<<"$out" | grep -qF "key: datastore-encryption-key" || { echo "FAIL: NETBIRD_ENCRYPTION_KEY"; exit 1; }
test "$(grep -c '^  datastore-encryption-key:' <<<"$out")" = 1 || { echo "FAIL: the datastore key is stored once"; exit 1; }
out="$(render "${enterprise[@]}" --values "$chart/tests/values/secret-refs.yaml")"
test "$(grep -A4 -E 'name: (NB_MANAGEMENT_DATASTORE_ENCRYPTION_KEY|NETBIRD_ENCRYPTION_KEY)$' <<<"$out" | grep -E '^ +(name|key): ' | grep -vE 'name: (NB_MANAGEMENT_DATASTORE|NETBIRD)_ENCRYPTION_KEY' | sort -u | grep -c .)" = 2 \
  || { echo "FAIL: NETBIRD_ENCRYPTION_KEY must read dataStoreEncryptionKeyRef"; exit 1; }
fails_with "NB_SINGLE_INSTANCE_MODE is set more than once" "${required[@]}" "${enterprise[@]}" --set backend.split.management.env.NB_SINGLE_INSTANCE_MODE=false
fails_with "NETBIRD_ENCRYPTION_KEY is set more than once" "${required[@]}" "${enterprise[@]}" --set backend.split.management.envFromSecret.NETBIRD_ENCRYPTION_KEY=s/k
fails_with "set NETBIRD_ENCRYPTION_KEY in env or envFromSecret" "${required[@]}" "${enterprise[@]}" --set-string backend.split.management.overrideConfig='{}'
has "name: NETBIRD_ENCRYPTION_KEY" "$(render "${required[@]}" "${enterprise[@]}" --set-string backend.split.management.overrideConfig='{}' --set backend.split.management.envFromSecret.NETBIRD_ENCRYPTION_KEY=s/k)"

# 29. The enterprise edition runs single instance unless ha is enabled.
fails_with "backend.split.management.replicaCount above 1 needs ha.enabled" "${required[@]}" "${enterprise[@]}" --set backend.split.management.replicaCount=2
fails_with "backend.split.signal.replicaCount above 1 needs ha.enabled" "${required[@]}" "${enterprise[@]}" --set backend.split.signal.replicaCount=2
render "${required[@]}" --set backend.split.management.replicaCount=2 >/dev/null
render "${enterprise[@]}" --values "$chart/examples/kind/values.yaml" >/dev/null

# 30. HA: replicas share Postgres, Redis and NATS; nothing stays on a replica's disk.
ha=(--values "$chart/examples/ha/values.yaml")
out="$(render "${required[@]}" "${ha[@]}")"
management="$(render "${required[@]}" "${ha[@]}" --show-only templates/split/management/deployment.yaml)"
signal="$(render "${required[@]}" "${ha[@]}" --show-only templates/split/signal/deployment.yaml)"
has "replicas: 2" "$management"; has "replicas: 2" "$signal"
grep -A1 "name: NB_SINGLE_INSTANCE_MODE" <<<"$management" | grep -qF 'value: "false"' || { echo "FAIL: HA management must not run single instance"; exit 1; }
grep -A1 "name: SINGLE_NODE_MODE" <<<"$signal" | grep -qF 'value: "false"' || { echo "FAIL: HA signal must not run single node"; exit 1; }
grep -A1 "name: NB_ACTIVITY_EVENT_STORE_ENGINE" <<<"$management" | grep -qF "value: postgres" || { echo "FAIL: HA activity store must be postgres"; exit 1; }
for env in NB_STORE_ENGINE_POSTGRES_DSN NETBIRD_CLOUD_POSTGRES_DSN NB_ACTIVITY_EVENT_POSTGRES_DSN; do
  grep -A4 "name: $env\$" <<<"$management" | grep -qF 'key: "store-dsn"' || { echo "FAIL: $env must read the store DSN"; exit 1; }
done
grep -A4 "name: NB_CACHE_REDIS_ADDRESS" <<<"$management" | grep -qF 'key: "redis-url"' || { echo "FAIL: NB_CACHE_REDIS_ADDRESS"; exit 1; }
grep -A4 "name: NB_NATS_ENDPOINTS" <<<"$management" | grep -qF 'key: "nats-urls"' || { echo "FAIL: NB_NATS_ENDPOINTS"; exit 1; }
grep -A4 "name: NATS_ENDPOINTS" <<<"$signal" | grep -qF 'key: "nats-urls"' || { echo "FAIL: signal NATS_ENDPOINTS"; exit 1; }
lacks "kind: PersistentVolumeClaim" "$out"
# Replicas spread softly over zones and nodes and get a PodDisruptionBudget; a raw value replaces the defaults.
for c in management signal; do
  has "topologyKey: topology.kubernetes.io/zone" "$(render "${required[@]}" "${ha[@]}" --show-only templates/split/$c/deployment.yaml)"
  has "kind: PodDisruptionBudget" "$(render "${required[@]}" "${ha[@]}" --show-only templates/split/$c/pdb.yaml)"
done
custom="$(render "${required[@]}" "${ha[@]}" --set 'backend.split.management.topologySpreadConstraints[0].topologyKey=example.com/rack' --set 'backend.split.management.topologySpreadConstraints[0].maxSkew=2' --set 'backend.split.management.topologySpreadConstraints[0].whenUnsatisfiable=DoNotSchedule' --show-only templates/split/management/deployment.yaml)"
has "topologyKey: example.com/rack" "$custom"; lacks "topologyKey: topology.kubernetes.io/zone" "$custom"
lacks "kind: PodDisruptionBudget" "$(render "${required[@]}" "${ha[@]}" --set backend.split.signal.podDisruptionBudget.enabled=false --show-only templates/split/signal/pdb.yaml 2>/dev/null || true)"
single="$(render "${required[@]}")"
lacks "topologySpreadConstraints" "$(render "${required[@]}" --show-only templates/split/management/deployment.yaml)"
lacks "name: t-netbird-management" "$(awk '/^kind: PodDisruptionBudget/,/^---/' <<<"$single")"
# Inline URLs: Redis goes to the credentials Secret, signal reads NATS as a plain value.
inline=(--set ha.redis.urlRef=null --set ha.redis.url=redis://:p@redis:6379 --set ha.nats.urlsRef=null --set "ha.nats.urls={nats://a:4222,nats://b:4222}")
out="$(render "${required[@]}" "${ha[@]}" "${inline[@]}")"
has 'ha-redis-url: "redis://:p@redis:6379"' "$out"
has 'value: "nats://a:4222,nats://b:4222"' "$out"
# Prerequisites.
fails_with "ha.enabled needs edition: enterprise" "${required[@]}" "${ha[@]}" --set edition=community
fails_with "ha.redis.url or ha.redis.urlRef is required" "${required[@]}" "${ha[@]}" --set ha.redis.urlRef=null
fails_with "ha.nats.urls or ha.nats.urlsRef is required" "${required[@]}" "${ha[@]}" --set ha.nats.urlsRef=null
fails_with "storeConfig.engine: postgres" "${required[@]}" "${ha[@]}" --set backend.split.management.config.storeConfig.engine=sqlite
fails_with "embeddedIdp.storage.type: postgres" "${required[@]}" "${ha[@]}" --set backend.split.management.config.embeddedIdp.storage.type=sqlite3
fails_with "persistence.enabled: false" "${required[@]}" "${ha[@]}" --set backend.split.management.persistence.enabled=true
fails_with "does not support backend.split.management.overrideConfig" "${required[@]}" "${ha[@]}" --set-string backend.split.management.overrideConfig='{}'
fails_with "embeddedIdp.storage.config.dsn or" "${required[@]}" "${ha[@]}" --set backend.split.management.config.embeddedIdp.storage.config.dsnRef=null
# Without HA the store DSN still feeds the enterprise integrations store, and nothing else changes.
out="$(render "${required[@]}" "${enterprise[@]}" --set backend.split.management.config.storeConfig.engine=postgres --set backend.split.management.config.storeConfig.dsn=postgres://x --show-only templates/split/management/deployment.yaml)"
has "name: NETBIRD_CLOUD_POSTGRES_DSN" "$out"; lacks "NB_ACTIVITY_EVENT" "$out"; lacks "NB_CACHE_REDIS_ADDRESS" "$out"
lacks "NETBIRD_CLOUD_POSTGRES_DSN" "$(render "${required[@]}" --set backend.split.management.config.storeConfig.engine=postgres --set backend.split.management.config.storeConfig.dsn=postgres://x)"

echo "render checks passed"
