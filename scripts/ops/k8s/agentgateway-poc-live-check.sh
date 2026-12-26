#!/usr/bin/env bash
# Live checks L1-L8 (open-issues research, 2026-10-15; the gap matrix's P1-P8
# adapted) against the agent-gateway/agent-router Gateway.
#
# usage: agentgateway-poc-live-check.sh [--gateway real] [--skip-drain] [--skip-restart] [--log FILE]
#
# Uses the CURRENT kube context, and writes the whole run to a log (default
# ./agentgateway-live-check-real-<UTC time>.log): L8 needs a full captured log.
#
# Creates a throwaway Sandbox client in agents, an echo Deployment, Service and
# HTTPRoute (/echo) in agent-system, an echo MCP backend with a generated key
# and its route (/mcp with header x-agw-check: mcp) and Allow list, and one
# additive CNP each in agents, agent-system and agent-gateway (all labelled
# agw-live-check=true and deleted on exit). It makes five GLM-5.3 calls of
# max_tokens 16 on the agents' own Z.ai key (L1-L2), lists and calls MCP tools
# as a non-run implementer (L3: the room broker refuses a non-run, so its key is
# proven by its rejection counter), restarts the agentgateway controller and the
# throwaway echo once (L3), reads the proxies' token metrics (L6) and deletes
# the proxy pods once (L4).
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CHECKS="$HERE/agentgateway-poc-checks.py"
ECHO_SERVER="$HERE/agentgateway-echo-server.py"
GATEWAY=real SKIP_DRAIN=false SKIP_RESTART=false LOG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --gateway) GATEWAY=${2:?}; shift ;;
    --skip-drain) SKIP_DRAIN=true ;;
    --skip-restart) SKIP_RESTART=true ;;
    --log) LOG=${2:?}; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done
case "$GATEWAY" in real) ;; *) echo "--gateway must be real (the PoC was removed)" >&2; exit 2 ;; esac
LOG=${LOG:-agentgateway-live-check-$GATEWAY-$(date -u +%Y%m%dT%H%M%SZ).log}
exec > >(tee -a "$LOG") 2>&1
K=kubectl
IMAGE="docker.io/library/python:3.13-alpine@sha256:79e7a9b9ff1cbceff819f856fb374477792a5967759d94df266de7b7b4120e6f"
echo "context: $($K config current-context)  gateway: $GATEWAY  log: $LOG  started: $(date -u +%FT%TZ)"
FAILED=0
fail() { echo "FAIL $*"; FAILED=1; }
pass() { echo "PASS $*"; }
assert() { # message command...
  local msg=$1; shift
  if "$@"; then pass "$msg"; else fail "$msg"; fi
}

run() { # namespace pod check args... (AGW_URL/AGW_SUB_NS pass through `env`)
  local ns=$1 p=$2; shift 2
  $K -n "$ns" exec -i "$p" -- env "AGW_URL=${AGW_URL:-}" "AGW_SUB_NS=${AGW_SUB_NS:-}" python3 - "$@" < "$CHECKS" || FAILED=1
}

scrape() { # namespace selector port grep-regex: matching metric lines from every selected pod
  local ns=$1 sel=$2 port=$3 re=$4 local_port=15120 pf p
  for p in $($K -n "$ns" get pod -l "$sel" -o name); do
    $K -n "$ns" port-forward "$p" "$local_port:$port" >/dev/null 2>&1 &
    pf=$!
    sleep 2
    curl -s "localhost:$local_port/metrics" | grep -E "$re" || true
    kill "$pf" 2>/dev/null || true
    local_port=$((local_port + 1))
  done
}
broker_rejects() { # "<mcp_key> <mcp_identity+run_not_live>" summed over the room-broker pods
  scrape agent-system app.kubernetes.io/name=room-broker 9090 '^maku_rooms_rejected_actions_total\{' | awk '
    /reason="mcp_key"/ {k += $NF} /reason="(mcp_identity|run_not_live)"/ {o += $NF}
    END {printf "%d %d\n", k, o}'
}

# ---------------------------------------------------------------- the real Gateway
real_objects() { # the throwaway echo, its routes and the client (all agw-live-check=true)
  # A throwaway key, generated here and handed over on stdin: never in git, never on argv.
  head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n' \
    | $K -n agent-system create secret generic agw-check-mcp-key --from-file=key=/dev/stdin \
      --dry-run=client -o yaml | $K label --local -f - agw-live-check=true -o yaml | $K apply -f - >/dev/null
  $K -n agent-system create configmap agw-check-echo --from-file=echo-server.py="$ECHO_SERVER" \
    --dry-run=client -o yaml | $K label --local -f - agw-live-check=true -o yaml | $K apply -f - >/dev/null
  $K apply -f - >/dev/null <<EOF
apiVersion: v1
kind: ServiceAccount
metadata: {name: agw-check, namespace: agents, labels: {agw-live-check: "true"}}
automountServiceAccountToken: false
---
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata: {name: agw-check, namespace: agents, labels: {agw-live-check: "true"}}
spec:
  endpointSelector: {matchLabels: {agents.ogenki.io/run-id: agwcheck}}
  egress:
    - toEndpoints: [{matchLabels: {io.kubernetes.pod.namespace: kube-system, k8s-app: kube-dns}}]
      toPorts: [{ports: [{port: "53", protocol: UDP}, {port: "53", protocol: TCP}], rules: {dns: [{matchPattern: "*"}]}}]
    - toEndpoints: [{matchLabels: {io.kubernetes.pod.namespace: agent-gateway, gateway.networking.k8s.io/gateway-name: agent-router}}]
      toPorts: [{ports: [{port: "8080", protocol: TCP}, {port: "8081", protocol: TCP}]}]
---
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata: {name: agw-check-echo, namespace: agent-gateway, labels: {agw-live-check: "true"}}
spec:
  endpointSelector: {matchLabels: {gateway.networking.k8s.io/gateway-name: agent-router}}
  egress:
    - toEndpoints: [{matchLabels: {io.kubernetes.pod.namespace: agent-system, app.kubernetes.io/name: agw-check-echo}}]
      toPorts: [{ports: [{port: "8080", protocol: TCP}]}]
---
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata: {name: agw-check-echo, namespace: agent-system, labels: {agw-live-check: "true"}}
spec:
  endpointSelector: {matchLabels: {app.kubernetes.io/name: agw-check-echo}}
  ingress:
    - fromEndpoints: [{matchLabels: {io.kubernetes.pod.namespace: agent-gateway, gateway.networking.k8s.io/gateway-name: agent-router}}]
      toPorts: [{ports: [{port: "8080", protocol: TCP}]}]
    - fromEntities: [host]
      toPorts: [{ports: [{port: "8080", protocol: TCP}]}]
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: agw-check-echo, namespace: agent-system, labels: {agw-live-check: "true"}}
spec:
  replicas: 1
  selector: {matchLabels: {app.kubernetes.io/name: agw-check-echo}}
  template:
    metadata: {labels: {app.kubernetes.io/name: agw-check-echo}}
    spec:
      automountServiceAccountToken: false
      securityContext: {runAsNonRoot: true, runAsUser: 65534, runAsGroup: 65534, seccompProfile: {type: RuntimeDefault}}
      containers:
        - name: echo
          image: $IMAGE
          command: ["python3", "-u", "/app/echo-server.py", "8080"]
          ports: [{name: http, containerPort: 8080, protocol: TCP}]
          readinessProbe: {httpGet: {path: /healthz, port: http}}
          livenessProbe: {httpGet: {path: /healthz, port: http}, periodSeconds: 20}
          resources: {requests: {cpu: 10m, memory: 32Mi}, limits: {cpu: 200m, memory: 64Mi}}
          securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: ["ALL"]}}
          volumeMounts: [{name: app, mountPath: /app, readOnly: true}]
      volumes: [{name: app, configMap: {name: agw-check-echo}}]
---
apiVersion: v1
kind: Service
metadata: {name: agw-check-echo, namespace: agent-system, labels: {agw-live-check: "true"}}
spec:
  selector: {app.kubernetes.io/name: agw-check-echo}
  ports: [{name: http, port: 8080, targetPort: http}]
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: agw-check-echo, namespace: agent-system, labels: {agw-live-check: "true"}}
spec:
  parentRefs:
    - {group: gateway.networking.k8s.io, kind: Gateway, namespace: agent-gateway, name: agent-router, sectionName: public}
    - {group: gateway.networking.k8s.io, kind: Gateway, namespace: agent-gateway, name: agent-router, sectionName: internal}
  rules:
    - matches: [{path: {type: PathPrefix, value: /echo}}]
      backendRefs: [{name: agw-check-echo, port: 8080}]
---
# L3/P4 on the real Gateway: a target key in its own header, never Authorization.
# Header-matched, so it outranks the agents' /mcp route for this client only.
apiVersion: agentgateway.dev/v1alpha1
kind: AgentgatewayBackend
metadata: {name: agw-check-mcp, namespace: agent-system, labels: {agw-live-check: "true"}}
spec:
  mcp:
    # A lone target is unprefixed by default; Always keeps echo_echo_headers, as on agent-mcp.
    prefixMode: Always
    sessionRouting: Stateless
    targets:
      - name: echo
        static:
          host: agw-check-echo.agent-system.svc.cluster.local
          port: 8080
          path: /mcp
          protocol: StreamableHTTP
          policies:
            auth:
              credentials:
                - location: {header: {name: x-echo-mcp-key}}
                  secretRef: {name: agw-check-mcp-key, key: key}
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: agw-check-mcp, namespace: agent-system, labels: {agw-live-check: "true"}}
spec:
  parentRefs:
    - {group: gateway.networking.k8s.io, kind: Gateway, namespace: agent-gateway, name: agent-router, sectionName: public}
  rules:
    - matches: [{path: {type: PathPrefix, value: /mcp}, headers: [{name: x-agw-check, value: mcp}]}]
      backendRefs: [{group: agentgateway.dev, kind: AgentgatewayBackend, name: agw-check-mcp}]
---
apiVersion: agentgateway.dev/v1alpha1
kind: AgentgatewayPolicy
metadata: {name: agw-check-mcp, namespace: agent-system, labels: {agw-live-check: "true"}}
spec:
  targetRefs: [{group: gateway.networking.k8s.io, kind: HTTPRoute, name: agw-check-mcp}]
  backend:
    mcp:
      authorization:
        action: Allow
        policy:
          matchExpressions:
            - '"agent-router.implementer.public" in jwt.aud && mcp.tool.target == "echo" && mcp.tool.name == "echo_headers"'
---
# Shaped like scripts/ops/k8s/agent-probe.yaml: Kyverno admits only Sandbox pods
# under gVisor in agents, and reserves these audiences for that namespace.
apiVersion: agents.x-k8s.io/v1beta1
kind: Sandbox
metadata: {name: agw-check, namespace: agents, labels: {agw-live-check: "true"}}
spec:
  service: false
  shutdownPolicy: Delete
  shutdownTime: "$(date -u -d '+1 hour' +%FT%TZ)"
  podTemplate:
    metadata:
      labels: {agents.ogenki.io/run-id: agwcheck, agents.ogenki.io/role: implementer}
    spec:
      serviceAccountName: agw-check
      automountServiceAccountToken: false
      runtimeClassName: gvisor
      restartPolicy: Never
      activeDeadlineSeconds: 3600
      securityContext: {runAsNonRoot: true, runAsUser: 10001, runAsGroup: 10001, seccompProfile: {type: RuntimeDefault}}
      containers:
        - name: c
          image: $IMAGE
          command: ["sleep", "3600"]
          readinessProbe: {exec: {command: ["sh", "-c", "test -s /var/run/agw/public && test -s /var/run/agw/internal"]}}
          livenessProbe: {exec: {command: ["true"]}}
          resources: {requests: {cpu: 10m, memory: 32Mi}, limits: {cpu: 500m, memory: 128Mi}}
          securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: ["ALL"]}, seccompProfile: {type: RuntimeDefault}}
          volumeMounts: [{name: tok, mountPath: /var/run/agw, readOnly: true}]
      volumes:
        - name: tok
          projected:
            sources:
              - serviceAccountToken: {audience: agent-router.implementer.public, expirationSeconds: 3600, path: public}
              - serviceAccountToken: {audience: agent-router.implementer.internal, expirationSeconds: 3600, path: internal}
EOF
}
real_cleanup() {
  for ns in agents agent-system agent-gateway; do
    $K -n "$ns" delete sandbox,deploy,svc,httproute,configmap,secret,ciliumnetworkpolicy,serviceaccount \
      -l agw-live-check=true --ignore-not-found --wait=false >/dev/null 2>&1 || true
    $K -n "$ns" delete agentgatewaybackend,agentgatewaypolicy \
      -l agw-live-check=true --ignore-not-found --wait=false >/dev/null 2>&1 || true
  done
}

real() {
  local sel=gateway.networking.k8s.io/gateway-name=agent-router
  trap real_cleanup EXIT
  echo "== preconditions"
  $K -n agent-gateway wait gateway/agent-router --for=condition=Programmed --timeout=60s
  $K -n agentgateway-system get deploy agentgateway -o jsonpath='controller image: {.spec.template.spec.containers[0].image}{"\n"}'

  echo "== proxy shape (B.6)"
  local want got
  want=$($K -n agent-gateway get agentgatewayparameters agent-router -o jsonpath='{.spec.image.digest}')
  for p in $($K -n agent-gateway get pod -l "$sel" -o name); do
    got=$($K -n agent-gateway get "$p" -o jsonpath='{.status.containerStatuses[0].imageID}')
    assert "B.6 $p runs $got, pinned $want (else touch the Gateway)" [ "${got##*@}" = "$want" ]
  done
  got=$($K -n agent-gateway get svc agent-router -o jsonpath='{.spec.type}')
  assert "B.6 Service type $got is ClusterIP" [ "$got" = ClusterIP ]
  got=$($K -n agent-gateway get deploy agent-router -o jsonpath='{.spec.template.spec.terminationGracePeriodSeconds}')
  assert "B.6 terminationGracePeriodSeconds $got >= 660" [ "${got:-0}" -ge 660 ]
  got=$($K -n agent-gateway get deploy agent-router -o jsonpath='{.status.readyReplicas}')
  assert "B.6 ${got:-0} proxies ready, expected 2" [ "${got:-0}" -ge 2 ]
  $K -n agent-gateway get pod -l "$sel" -o custom-columns=POD:.metadata.name,NODE:.spec.nodeName --no-headers

  echo "== JWKS: the listeners trust this cluster's current issuer (it changes on every rebuild)"
  local iss
  iss=$($K get --raw /.well-known/openid-configuration | python3 -c 'import json,sys; print(json.load(sys.stdin)["issuer"])')
  for l in public internal; do
    got=$($K -n agent-gateway get agentgatewaypolicy "listener-$l" -o jsonpath='{.spec.traffic.jwtAuthentication.providers[0].issuer}')
    assert "JWKS listener-$l issuer $got is the cluster's $iss" [ "$got" = "$iss" ]
  done
  echo "   (a 200 below proves the controller fetched this issuer's keys and served them over xDS)"

  echo "== throwaway echo, route and client"
  real_objects
  $K -n agent-system rollout status deploy/agw-check-echo --timeout=120s >/dev/null
  $K -n agents wait sandbox/agw-check --for=condition=Ready --timeout=10m >/dev/null
  echo "   route Accepted per listener: $($K -n agent-system get httproute agw-check-echo \
    -o jsonpath='{.status.parents[*].conditions[?(@.type=="Accepted")].status}')"
  export AGW_URL=http://agent-router.agent-gateway.svc.cluster.local AGW_SUB_NS=agents

  echo "== L8/P1/P2 identity from EKS projected tokens, public and internal"
  run agents agw-check identity
  echo "== L8/P1 wrong namespace: Kyverno refuses to mint the audience outside agents"
  if $K -n agent-gateway create token default --audience agent-router.implementer.public >/dev/null 2>&1; then
    fail "L8/P1 a token for agent-router.implementer.public was minted outside agents"
  else
    pass "L8/P1 agent-router.* refused outside agents (and the data-plane CNP admits only run pods)"
  fi

  echo "== L5 requiredClaims on every listener (#3523)"
  for l in public internal; do
    got=$($K -n agent-gateway get agentgatewaypolicy "listener-$l" \
      -o jsonpath='{.spec.traffic.jwtAuthentication.providers[0].validation.requiredClaims}')
    assert "L5 listener-$l requires $got (exp)" grep -q 'exp' <<<"$got"
    assert "L5 listener-$l requires $got (sub)" grep -q 'sub' <<<"$got"
  done
  echo "   a sub-less token cannot be minted against the EKS JWKS; the 401 itself is proven on kind only"

  echo "== phase C routes Accepted (agent-system)"
  $K -n agent-system get httproute agentgateway-models agentgateway-mcp-public agentgateway-mcp-internal \
    agw-check-mcp -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.parents[*].conditions[?(@.type=="Accepted")].status}{"\n"}{end}'
  $K -n agent-system get agentgatewaybackend zai zai-anthropic agent-mcp agw-check-mcp

  echo "== L7/N3 /v1/models"; run agents agw-check models
  echo "== L1/L2 Z.ai (real GLM-5.3 calls on the agents' key, max_tokens 16)"; run agents agw-check llm real

  echo "== L3 MCP federation, Allow lists and per-target keys"
  local before after
  before=$(broker_rejects)
  run agents agw-check mcp-real open
  after=$(broker_rejects)
  echo "   room-broker rejections (mcp_key other) before: $before  after: $after"
  # The broker 401s a missing or wrong key (mcp_key) before it judges the caller,
  # and 403s a non-run (mcp_identity, run_not_live): only the second may rise.
  local keyed=false
  [ "${before% *}" = "${after% *}" ] && [ "${after#* }" -gt "${before#* }" ] && keyed=true
  assert "L3/P4 room-broker got its x-room-mcp-key (no mcp_key rejection, a non-run refused after it)" "$keyed"
  if ! $SKIP_RESTART; then
    $K -n agentgateway-system rollout restart deploy/agentgateway >/dev/null
    $K -n agentgateway-system rollout status deploy/agentgateway --timeout=180s >/dev/null
    run agents agw-check mcp-real after-controller-restart
    $K -n agent-system rollout restart deploy/agw-check-echo >/dev/null
    $K -n agent-system rollout status deploy/agw-check-echo --timeout=120s >/dev/null
    run agents agw-check mcp-real after-target-restart
  fi

  echo "== L6 gen_ai token usage by type (every real proxy replica)"
  scrape agent-gateway "$sel" 15020 '^agentgateway_gen_ai_client_token_usage_sum' \
    | sed -E 's/.*gen_ai_token_type="([a-z_]+)".*\} (.*)/  \1 \2/'
  echo "  expect input and output (no ar_agent label until phase E's telemetry policy)"

  if ! $SKIP_DRAIN; then
    echo "== L4/N1 drain: a 200s stream, every real proxy pod deleted 10s in"
    $K -n agents exec -i agw-check -- env "AGW_URL=$AGW_URL" "AGW_SUB_NS=$AGW_SUB_NS" python3 - drain 200 < "$CHECKS" &
    local stream=$!
    sleep 10
    $K -n agent-gateway delete pod -l "$sel" --wait=false
    wait "$stream" || FAILED=1
  fi
}

real
echo "finished: $(date -u +%FT%TZ)  log: $LOG"
if [ "$FAILED" != 0 ]; then echo "SOME CHECKS FAILED"; exit 1; fi
echo "ALL CHECKS PASSED"
