#!/usr/bin/env bash
# requires: docker python3 curl openssl
#
# The capability profiles' model rules on the pinned agentgateway (design P2, P4; gate items 1 and 3).
# The generator renders policy-capabilities.yaml from a copy of the profiles in which
# reviewer.internal may call tier-standard and tier-light only; the proxy image parameters.yaml pins
# then serves anthropic.yaml's backend policy and that rendering, standalone, against a fake
# Anthropic upstream that records the model it is asked for. The route authorization reads the typed
# llm.requestModel (A1); the gzip case measures whether the proxy populates it for an encoded body.
# A grammar gate cannot see that, a request can. Standalone proves the data plane, not the
# controller's translation of the CRDs; the live gate does.
# And its argument and output guardrails (P3, A2; gate item 2): the internal MCP route, its Allow list and
# the rendered guardrails-mcp in front of a fake flux-operator-mcp.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
if ! python3 -c 'import yaml' 2>/dev/null; then
  if [ "${CI:-}" = "true" ]; then
    echo "FAIL  no PyYAML in CI: this is the capability profiles' offline proof and must run here"; exit 1
  fi
  echo "SKIP: pyyaml not installed"; exit 77
fi
if ! docker info >/dev/null 2>&1; then
  if [ "${CI:-}" = "true" ]; then
    echo "FAIL  no docker daemon in CI: this is the capability profiles' offline proof and must run here"; exit 1
  fi
  echo "SKIP: no docker daemon"; exit 77
fi

tmp="$(mktemp -d)"
# The containers run as their images' own users and read this directory at the same path.
chmod 755 "$tmp"
gw="agent-capabilities-wire-gw-$$"
fake_pid=""
mcp_pid=""
# One trap for the whole script: every container and every background child dies with it. A child left
# alive keeps run-tests.sh's `out="$(...)"` pipe open, and the runner waits on it until its time limit.
trap 'docker rm -f "$gw" >/dev/null 2>&1; [ -n "$fake_pid" ] && kill "$fake_pid" 2>/dev/null; [ -n "$mcp_pid" ] && kill "$mcp_pid" 2>/dev/null; rm -rf "$tmp"' EXIT
free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
up_port="$(free_port)"; gw_port="$(free_port)"; gw_admin="$(free_port)"; gw_ready="$(free_port)"; gw_stats="$(free_port)"
mcp_port="$(free_port)"

# --- The run tokens: an RSA key, its JWKS, one token per audience, signed with openssl. ---
openssl genrsa -out "$tmp/key.pem" 2048 2>/dev/null
openssl rsa -in "$tmp/key.pem" -noout -modulus > "$tmp/modulus" 2>/dev/null
TMP="$tmp" python3 - <<'PY'
import base64, json, os, subprocess, time
tmp = os.environ["TMP"]
b64 = lambda b: base64.urlsafe_b64encode(b).rstrip(b"=").decode()
n = int(open(f"{tmp}/modulus").read().strip().split("=", 1)[1], 16)
json.dump({"keys": [{"kty": "RSA", "kid": "k1", "alg": "RS256", "use": "sig",
                     "n": b64(n.to_bytes((n.bit_length() + 7) // 8, "big")), "e": "AQAB"}]}, open(f"{tmp}/jwks.json", "w"))
for aud, sub, name in (("agent-router.reviewer.internal", "run-wiretest", "agent-router.reviewer.internal"),
                       ("agent-router.implementer.internal", "run-wiretest", "agent-router.implementer.internal"),
                       ("agent-router.reviewer.internal", "run-otherrun", "other-run")):
    head = b64(json.dumps({"alg": "RS256", "kid": "k1", "typ": "JWT"}).encode())
    body = b64(json.dumps({"iss": "https://issuer.test", "aud": [aud], "exp": int(time.time()) + 3600,
                           "sub": f"system:serviceaccount:agents:{sub}"}).encode())
    sig = subprocess.run(["openssl", "dgst", "-sha256", "-sign", f"{tmp}/key.pem"], input=f"{head}.{body}".encode(),
                         capture_output=True, check=True).stdout
    open(f"{tmp}/{name}.jwt", "w").write(f"{head}.{body}.{b64(sig)}")
PY
chmod 644 "$tmp"/*

# --- The rendering under test: reviewer.internal narrowed to two aliases, the rest as committed. ---
mkdir -p "$tmp/root/infrastructure/base" "$tmp/root/scripts/ci"
cp -a "$ROOT/infrastructure/base/agent-gateway" "$tmp/root/infrastructure/base/"
cp "$ROOT/scripts/ci/gen-capabilities.py" "$tmp/root/scripts/ci/"
prof="$tmp/root/infrastructure/base/agent-gateway/profiles/reviewer.internal.yaml"
sed -i 's/^models: .*/models: [tier-standard, tier-light]/' "$prof"
grep -q '^models: \[tier-standard, tier-light\]$' "$prof" || { echo "cannot narrow $prof" >&2; exit 1; }
python3 - "$tmp/root/infrastructure/base/agent-gateway/profiles/implementer.internal.yaml" <<'PY' || { echo "cannot narrow the implementer profile" >&2; exit 1; }
import sys, yaml
p = yaml.safe_load(open(sys.argv[1])); del p["tools"]["flux-operator-mcp"]
yaml.safe_dump(p, open(sys.argv[1], "w"), sort_keys=False)
PY
python3 "$tmp/root/scripts/ci/gen-capabilities.py" --write "$tmp/root" >/dev/null || { echo "the generator refused the test profile" >&2; exit 1; }

cat > "$tmp/fake.py" <<'PY'
"""Stands in for api.anthropic.com: records the path, the model and x-ar-model of each request."""
import http.server, json, sys
PORT, OUT = int(sys.argv[1]), sys.argv[2]
class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))))
        if body.get("model", "").startswith("budget-"):
            # A bare 429 as the budget's: no content-type; x-ratelimit-remaining once or twice.
            self.send_response(429)
            for _ in range(2 if body["model"] == "budget-twice" else 1):
                self.send_header("x-ratelimit-remaining", "0")
            self.send_header("x-ratelimit-limit", "100")
            self.send_header("x-ratelimit-reset", "30")
            self.send_header("content-length", "0")
            self.end_headers()
            return
        with open(OUT, "a") as f:
            f.write(json.dumps({"path": self.path, "model": body.get("model"), "pin": self.headers.get("x-ar-model")}) + "\n")
        reply = json.dumps({"id": "msg_test", "type": "message", "role": "assistant", "model": body.get("model"),
                            "content": [{"type": "text", "text": "ok"}], "stop_reason": "end_turn", "stop_sequence": None,
                            "usage": {"input_tokens": 10, "output_tokens": 1}}).encode()
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(reply)))
        self.end_headers()
        self.wfile.write(reply)
    def log_message(self, *args):
        pass
http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
PY
python3 "$tmp/fake.py" "$up_port" "$tmp/upstream.jsonl" & fake_pid=$!
cat > "$tmp/fake_mcp.py" <<'PY'
"""Stands in for flux-operator-mcp: answers the handshake, lists two tools, records each tools/call."""
import http.server, json, sys
PORT, OUT, HITS = int(sys.argv[1]), sys.argv[2], sys.argv[3]
TOOLS = [{"name": n, "inputSchema": {"type": "object"}} for n in ("search_flux_docs", "get_kubernetes_resources")]
class Handler(http.server.BaseHTTPRequestHandler):
    def reply(self, code, body=b"", kind="application/json"):
        self.send_response(code)
        self.send_header("content-type", kind)
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def do_POST(self):
        msg = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))))
        with open(HITS, "a") as f:
            f.write(json.dumps(msg.get("method") if isinstance(msg, dict) else "batch") + "\n")
        if "id" not in msg:  # a notification
            return self.reply(202)
        method = msg.get("method")
        if method == "initialize":
            result = {"protocolVersion": msg["params"]["protocolVersion"], "capabilities": {"tools": {}},
                      "serverInfo": {"name": "fake-flux-operator-mcp", "version": "0"}}
        elif method == "server/discover":
            result = {"resultType": "complete", "supportedVersions": ["2026-07-28"],
                      "capabilities": {"tools": {}},
                      "serverInfo": {"name": "fake-flux-operator-mcp", "version": "0"},
                      "ttlMs": 0, "cacheScope": "private"}
        elif method == "tools/list":
            result = {"tools": TOOLS}
        elif method == "tools/call":
            with open(OUT, "a") as f:
                f.write(json.dumps(msg["params"]) + "\n")
            leak = ("token=hunter2hunter2 Authorization: Bearer abcdefghijklmnopqrstuvwxyz012345 "
                    "AKIA" "IOSFODNN7EXAMPLE ghp_" + "a" * 36 + " plain text stays")
            text = leak if msg["params"].get("arguments", {}).get("query") == "leak" else "ok"
            result = {"content": [{"type": "text", "text": text},
                                  {"type": "image", "data": "AAAA", "mimeType": "image/png"}],
                      "isError": False}
        else:
            result = {}
        self.reply(200, json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": result}).encode())
    def do_GET(self):
        self.reply(405)
    def log_message(self, *args):
        pass
http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
PY
python3 "$tmp/fake_mcp.py" "$mcp_port" "$tmp/mcp.jsonl" "$tmp/hits.jsonl" & mcp_pid=$!

# --- The gateway: the internal listener's JWT, its model route's three rules, anthropic.yaml's backend
#     policy and the rendered capabilities-internal, as the controller would attach them. ---
image="$(ROOT="$ROOT" TMP="$tmp" PORTS="$gw_port $gw_admin $gw_ready $gw_stats $up_port $mcp_port" python3 - <<'PY'
import os
import yaml

root, tmp = os.environ["ROOT"], os.environ["TMP"]
port, admin, ready, stats, upstream, mcp_port = os.environ["PORTS"].split()
def docs(path):
    return [d for d in yaml.safe_load_all(open(path)) if d]
gw = f"{tmp}/root/infrastructure/base/agent-gateway"
params = next(d for d in docs(f"{root}/infrastructure/base/agent-gateway/parameters.yaml")
              if d["kind"] == "AgentgatewayParameters")["spec"]["image"]
anthropic = docs(f"{gw}/anthropic.yaml")
backend = next(d for d in anthropic if d["kind"] == "AgentgatewayBackend")["spec"]["policies"]["ai"]
route = next(d for d in anthropic if d["kind"] == "HTTPRoute" and d["metadata"]["name"] == "agentgateway-models-internal")
listener = next(d for d in docs(f"{gw}/policies-identity.yaml") if d["metadata"]["name"] == "listener-internal")
frontend = next(d for d in docs(f"{gw}/policy-frontend.yaml") if d["metadata"]["name"] == "frontend")
max_buffer = frontend["spec"]["frontend"]["http"]["maxBufferSize"]
assert max_buffer.endswith("Mi")
max_buffer_bytes = int(max_buffer[:-2]) * 1024 * 1024
caps = next(d for d in docs(f"{gw}/policy-capabilities.yaml") if d["metadata"]["name"] == "capabilities-internal")
authz = {t["sectionName"]: caps["spec"]["traffic"]["authorization"]["policy"]["matchExpressions"]
         for t in caps["spec"]["targetRefs"]}
direct = {t["sectionName"]: d["spec"]["traffic"]["directResponse"] for d in anthropic
          if d["kind"] == "AgentgatewayPolicy" for t in d["spec"]["targetRefs"]}
ai = {"name": "anthropic", "provider": {"anthropic": {}}, "hostOverride": f"127.0.0.1:{upstream}",
      "policies": {"ai": {"routes": {p: k.lower() for p, k in backend["routes"].items()},
                          "modelAliases": backend["modelAliases"],
                          "transformations": {t["field"]: t["expression"] for t in backend["transformations"]}}}}
routes = []
for rule in route["spec"]["rules"]:
    match = rule["matches"][0]["path"]
    policies = {"backendAuth": {"key": "test-key"}}
    if rule["name"] in authz:
        policies["authorization"] = {"rules": [{"require": e} for e in authz[rule["name"]]]}
    if rule["name"] in direct:
        policies["directResponse"] = direct[rule["name"]]
    routes.append({"name": rule["name"],
                   "matches": [{"path": {"exact" if match["type"] == "Exact" else "pathPrefix": match["value"]}}],
                   "policies": policies, "backends": [{"ai": ai}]})
transform = listener["spec"]["traffic"]["transformation"]["response"]["body"]
routes.append({"name": "budget", "matches": [{"path": {"pathPrefix": "/budget"}}],
               "policies": {"backendAuth": {"key": "test-key"}, "transformations": {"response": {"body": transform}},
                            "urlRewrite": {"path": {"prefix": "/v1"}}},
               "backends": [{"ai": {"name": "anthropic-raw", "provider": {"anthropic": {}},
                                    "hostOverride": f"127.0.0.1:{upstream}"}}]})
mcp_docs = docs(f"{gw}/mcp.yaml")
allow = next(d for d in mcp_docs if d["kind"] == "AgentgatewayPolicy" and d["metadata"]["name"] == "agentgateway-mcp-internal")
mcp_route = next(d for d in mcp_docs if d["kind"] == "HTTPRoute" and d["metadata"]["name"] == "agentgateway-mcp-internal")
guard = next((d for d in docs(f"{gw}/policy-capabilities.yaml") if d["metadata"]["name"] == "guardrails-mcp"), None)
# RunLore's knowledge MCP (RK12) is a target of the real backend, and with RunLore off its Service does not
# exist: the host does not resolve. The target is kept as committed, host and all, and the backend's
# failureMode is the committed one, so the cases below prove an absent RunLore drops its own tools only.
backend = next(d for d in mcp_docs if d["kind"] == "AgentgatewayBackend")["spec"]["mcp"]
cond = {t["name"]: t.get("condition") for t in backend["targets"]}
def with_condition(target):
    return {**target, **({"condition": cond[target["name"]]} if cond.get(target["name"]) else {})}
kb = next(t for t in backend["targets"] if t["name"] == "runlore-kb")["static"]
kb_target = {"name": "runlore-kb", "mcp": {"host": f"http://{kb['host']}:{kb['port']}{kb['path']}"}}
failure_mode = {"FailOpen": "failOpen", "FailClosed": "failClosed"}[backend["failureMode"]]
mcp_policies = {"mcpAuthorization": {"rules": [
    {"allow": e} for e in allow["spec"]["backend"]["mcp"]["authorization"]["policy"]["matchExpressions"]]}}
if guard:  # absent until the generator renders it: the Secret and masking cases then fail
    mcp_policies["mcpGuardrails"] = {"processors": [
        {"kind": "expression", "methods": {m: phase.lower() for m, phase in p["methods"].items()},
         **{k: v.replace("$", "$$") for k, v in p["expression"].items()}}
        for p in guard["spec"]["backend"]["mcp"]["guardrails"]["processors"]]}
limit = next((d for d in docs(f"{gw}/policy-capabilities.yaml") if d["metadata"]["name"] == "ratelimit-mcp-internal"), None)
if limit:  # absent until the generator renders it: the rate-limit case then fails
    SECONDS = {"Seconds": "1s", "Minutes": "60s", "Hours": "3600s"}
    mcp_policies["localRateLimit"] = {"conditional": [
        {"condition": c["condition"], "type": "requests", "maxTokens": l["requests"] + l["burst"], "tokensPerFill": l["requests"],
         "fillInterval": SECONDS[l["unit"]], "key": l["key"]}
        for c in limit["spec"]["traffic"]["rateLimit"]["conditional"] for l in c["policy"]["local"]]}
routes.append({"name": "mcp",
               "matches": [{"path": {"pathPrefix": mcp_route["spec"]["rules"][0]["matches"][0]["path"]["value"]}}],
               "policies": mcp_policies,
               "backends": [{"mcp": {"prefixMode": "always", "statefulMode": "stateless", "failureMode": failure_mode,
                                     "targets": [
                   with_condition({"name": "flux-operator-mcp", "mcp": {"host": f"http://127.0.0.1:{mcp_port}/mcp"}}),
                   with_condition(kb_target)]}}]})
jwt = listener["spec"]["traffic"]["jwtAuthentication"]["providers"][0]
config = {
    "config": {"adminAddr": f"127.0.0.1:{admin}", "readinessAddr": f"127.0.0.1:{ready}", "statsAddr": f"127.0.0.1:{stats}"},
    "frontendPolicies": {"http": {"maxBufferSize": max_buffer_bytes}},
    "binds": [{"port": int(port), "listeners": [{"protocol": "HTTP", "policies": {"jwtAuth": {
        "mode": "strict", "providers": [{"issuer": "https://issuer.test", "audiences": jwt["audiences"],
                                         "jwks": {"file": f"{tmp}/jwks.json"}}]}},
        "routes": routes}]}],
}
yaml.safe_dump(config, open(f"{tmp}/gateway.yaml", "w"), sort_keys=False)
print("%s/%s:%s@%s" % (params["registry"], params["repository"], params["tag"], params["digest"]))
PY
)" || { echo "cannot render the gateway config" >&2; exit 1; }
chmod 644 "$tmp/gateway.yaml"
docker run -d --name "$gw" --network host -v "$tmp:$tmp:ro" "$image" -f "$tmp/gateway.yaml" >/dev/null \
  || { echo "cannot start $image" >&2; exit 1; }

fails=0
fail() { echo "FAIL  $*"; fails=$((fails + 1)); }
# call <port> <path> <aud> <body model> [x-ar-model]: prints "<status> <upstream model or ->".
call() {
  : > "$tmp/upstream.jsonl"
  local pin=()
  [ -n "${5:-}" ] && pin=(-H "x-ar-model: $5")
  local tok=()
  [ -n "$3" ] && tok=(-H "authorization: Bearer $(cat "$tmp/$3.jwt")")
  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://127.0.0.1:$1$2" "${tok[@]}" "${pin[@]}" \
    -H 'content-type: application/json' -d "{\"model\": \"$4\", \"max_tokens\": 8, \"messages\": [{\"role\": \"user\", \"content\": \"hi\"}]}")"
  echo "$code $(python3 -c 'import json,sys; l=open(sys.argv[1]).read().splitlines(); print(json.loads(l[-1])["model"] if l else "-")' "$tmp/upstream.jsonl")"
}
expect() {  # expect <what> <want> <got>
  [ "$2" = "$3" ] && echo "ok    $1" || fail "$1: want '$2', got '$3'"
}

ready=""
for _ in $(seq 1 30); do
  if [ "$(docker inspect -f '{{.State.Running}}' "$gw" 2>/dev/null)" != "true" ]; then
    docker logs "$gw" 2>&1 | tail -30 >&2; echo "the gateway container exited before it answered" >&2; exit 1
  fi
  [ "$(call "$gw_port" /v1/chat/completions agent-router.reviewer.internal tier-standard | cut -d' ' -f1)" = 200 ] && { ready=1; break; }
  sleep 1
done
[ -n "$ready" ] || { docker logs "$gw" 2>&1 | tail -30 >&2; echo "the gateway never answered 200" >&2; exit 1; }

R=agent-router.reviewer.internal
echo "the gateway alone (P2, P4's gateway half)"
expect "a model the profile names reaches its alias" "200 claude-sonnet-5-5" "$(call "$gw_port" /v1/chat/completions $R tier-standard)"
expect "a model it does not name is refused 403, upstream untouched (gate 1)" "403 -" "$(call "$gw_port" /v1/chat/completions $R tier-frontier)"
expect "the Messages route holds the same rule" "403 -" "$(call "$gw_port" /anthropic/v1/messages $R tier-frontier)"
expect "x-ar-model wins over the body" "200 claude-haiku-5-5" "$(call "$gw_port" /v1/chat/completions $R tier-frontier tier-light)"
expect "a pinned model the profile does not name is refused" "403 -" "$(call "$gw_port" /v1/chat/completions $R tier-standard tier-frontier)"
expect "another role keeps its own list" "200 claude-opus-5-5" "$(call "$gw_port" /v1/chat/completions agent-router.implementer.internal tier-frontier)"
expect "an unknown name is refused before the transformation's 400" "403 -" "$(call "$gw_port" /v1/chat/completions $R gpt-9)"
# A body with no model, and an empty pin: the rule's CEL errors or finds no alias, and either must refuse.
nomodel() {  # nomodel <aud> [x-ar-model header value]: status of a body with no model
  curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://127.0.0.1:$gw_port/v1/chat/completions" \
    -H "authorization: Bearer $(cat "$tmp/$1.jwt")" -H 'content-type: application/json' "${@:2}" \
    -d '{"max_tokens": 8, "messages": [{"role": "user", "content": "hi"}]}'
}
expect "a body with no model is refused 403" "403" "$(nomodel $R)"
expect "an empty x-ar-model is refused 403" "403" "$(nomodel $R -H 'x-ar-model;')"
printf '%s' '{"model": "tier-standard", "max_tokens": 8, "messages": [{"role": "user", "content": "hi"}]}' | gzip > "$tmp/llm.gz"
gzllm() {  # gzllm [curl args]: status of a gzip body whose model is tier-standard
  curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://127.0.0.1:$gw_port/v1/chat/completions" \
    -H "authorization: Bearer $(cat "$tmp/$R.jwt")" -H 'content-type: application/json' -H 'content-encoding: gzip' \
    "$@" --data-binary "@$tmp/llm.gz"
}
GZ="$(gzllm)"
case "$GZ" in
  200) echo "ok    a gzip body with an allowed model passes: the rule reads llm.requestModel, not the raw body (200)" ;;
  403) echo "ok    a gzip body with no x-ar-model is refused 403: the proxy does not decode it before the rule" ;;
  *) fail "a gzip body answered $GZ: neither the model's 200 nor the rule's 403" ;;
esac
echo "$GZ" > "$tmp/gz.status"
# Since 1.7 a repeated header reads as a list in CEL. A list is in no profile's model list: refused,
# whatever the values and their order, and the upstream sees nothing.
: > "$tmp/upstream.jsonl"
expect "x-ar-model sent twice with two allowed aliases is refused 403" "403" \
  "$(nomodel $R -H 'x-ar-model: tier-light' -H 'x-ar-model: tier-standard')"
expect "x-ar-model sent twice, an allowed alias then a refused one, is refused 403" "403" \
  "$(nomodel $R -H 'x-ar-model: tier-light' -H 'x-ar-model: tier-frontier')"
expect "x-ar-model sent twice, the same allowed alias, is refused 403" "403" \
  "$(nomodel $R -H 'x-ar-model: tier-light' -H 'x-ar-model: tier-light')"
[ -s "$tmp/upstream.jsonl" ] && fail "a repeated x-ar-model reached the upstream: $(cat "$tmp/upstream.jsonl")" \
  || echo "ok    no repeated-header call reached the upstream"
python3 -c 'import json,sys; json.dump({"model": "tier-standard", "max_tokens": 8, "messages": [{"role": "user", "content": "x" * (9 << 20)}]}, open(sys.argv[1], "w"))' "$tmp/big.json"
: > "$tmp/upstream.jsonl"
big="$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 "http://127.0.0.1:$gw_port/v1/chat/completions" \
  -H "authorization: Bearer $(cat "$tmp/$R.jwt")" -H 'content-type: application/json' --data-binary "@$tmp/big.json")"
expect "a body above the frontend buffer is refused 413" "413" "$big"
[ -s "$tmp/upstream.jsonl" ] && fail "the oversized body reached the upstream" || echo "ok    the oversized body never reached the upstream"
expect "no token is still 401" "401 -" "$(call "$gw_port" /v1/chat/completions "" tier-standard)"
models="$(curl -s -o "$tmp/models.out" -w '%{http_code}' --max-time 10 "http://127.0.0.1:$gw_port/v1/models" -H "authorization: Bearer $(cat "$tmp/$R.jwt")")"
expect "/v1/models keeps its 404: the rule does not target it" "404" "$models"
grep -q 'model listing is not served on agent-router' "$tmp/models.out" \
  && echo "ok    the 404 is the directResponse's, not the proxy's model catalog (1.7)" \
  || fail "/v1/models did not answer the directResponse body: $(head -c 200 "$tmp/models.out")"
grep -q 'claude-' "$tmp/models.out" && fail "/v1/models lists models: the catalog answered before the directResponse"
expect "/v1/models without a token is 401, before the 404" "401" \
  "$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://127.0.0.1:$gw_port/v1/models")"
budget() {  # budget <model>: "<status> <1 if the body names agent_budget_exhausted, else 0>"
  local code
  code="$(curl -s -o "$tmp/budget.out" -w '%{http_code}' --max-time 10 "http://127.0.0.1:$gw_port/budget/messages" \
    -H "authorization: Bearer $(cat "$tmp/$R.jwt")" -H 'content-type: application/json' \
    -d "{\"model\": \"$1\", \"max_tokens\": 8, \"messages\": [{\"role\": \"user\", \"content\": \"hi\"}]}")"
  echo "$code $(grep -c agent_budget_exhausted "$tmp/budget.out")"
}
expect "a bare 429 with x-ratelimit-remaining: 0 once names the budget" "429 1" "$(budget budget-once)"
expect "the same 429 with the header twice passes through untouched, still a 429" "429 0" "$(budget budget-twice)"
gwlog="$(docker logs "$gw" 2>&1)"
grep 'http.status=403' <<<"$gwlog" | grep -q 'jwt.sub=system:serviceaccount:agents:run-wiretest' \
  && echo "ok    a refusal's access log names the run (gate 1)" || fail "no 403 access log line names jwt.sub"

# rpc <aud> <JSON-RPC message>: prints "<status> <arguments of the tools/call the server saw, or ->".
rpc() {
  : > "$tmp/mcp.jsonl"
  local code
  code="$(curl -s -o "$tmp/rpc.out" -w '%{http_code}' --max-time 30 "http://127.0.0.1:$gw_port/mcp" \
    -H "authorization: Bearer $(cat "$tmp/$1.jwt")" -H 'content-type: application/json' \
    -H 'accept: application/json, text/event-stream' -H 'mcp-protocol-version: 2025-06-18' -d "$2")"
  echo "$code $(python3 -c 'import json,sys; l=open(sys.argv[1]).read().splitlines(); print(json.dumps(json.loads(l[-1])["arguments"], sort_keys=True, separators=(",", ":")) if l else "-")' "$tmp/mcp.jsonl")"
}
tool() {  # tool <aud> <tool> <arguments JSON>
  rpc "$1" "{\"jsonrpc\": \"2.0\", \"id\": 7, \"method\": \"tools/call\", \"params\": {\"name\": \"flux-operator-mcp_$2\", \"arguments\": $3}}"
}
passes() {  # passes <what> <status and rest>: anything but the rule's 403
  [ "${2%% *}" != 403 ] && echo "ok    $1 (${2%% *})" || fail "$1: refused 403"
}

echo "the argument rule (P3, gate item 2)"
passes "initialize passes the rule" "$(rpc $R '{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "wire", "version": "0"}}}')"
passes "a notification passes the rule" "$(rpc $R '{"jsonrpc": "2.0", "method": "notifications/initialized"}')"
expect "tools/list passes the rule" "200 -" "$(rpc $R '{"jsonrpc": "2.0", "id": 2, "method": "tools/list"}')"
# RunLore is off: the committed runlore-kb target's host does not resolve. FailOpen must drop that target's
# tools alone, so the other targets still list and answer (every role's tools rest on this).
grep -q 'flux-operator-mcp_search_flux_docs' "$tmp/rpc.out" \
  && echo "ok    an unresolvable runlore-kb target leaves the other targets' tools listed (FailOpen)" \
  || fail "tools/list lost the live target's tools: an unresolvable runlore-kb target did not fail open: $(head -c 200 "$tmp/rpc.out")"
grep -q 'runlore-kb_' "$tmp/rpc.out" && fail "tools/list names runlore-kb tools for the reviewer, or for an unreachable target"
grep -q 'flux-operator-mcp_get_kubernetes_resources' "$tmp/rpc.out" \
  && echo "ok    the constrained tool is still listed (gate item 4)" || fail "tools/list lost get_kubernetes_resources"
echo "conditional targets (A3)"
: > "$tmp/hits.jsonl"; rpc agent-router.implementer.internal '{"jsonrpc": "2.0", "id": 3, "method": "tools/list"}' >/dev/null
[ -s "$tmp/hits.jsonl" ] && fail "a role with no tool on flux-operator-mcp still made the gateway contact it: $(tr '\n' ' ' < "$tmp/hits.jsonl")" \
  || echo "ok    a role with no tool on a target does not make the gateway contact it"
grep -q 'flux-operator-mcp_' "$tmp/rpc.out" && fail "tools/list names the excluded target's tools"
: > "$tmp/hits.jsonl"; rpc $R '{"jsonrpc": "2.0", "id": 3, "method": "tools/list"}' >/dev/null
[ -s "$tmp/hits.jsonl" ] && echo "ok    a role with tools on the target reaches it" || fail "the reviewer's tools/list never reached flux-operator-mcp"
# One call in the 2026-07-28 revision: stateless, no initialize, the method in a header too.
d="$(curl -s -o "$tmp/discover.out" -w '%{http_code}' --max-time 20 "http://127.0.0.1:$gw_port/mcp" \
  -H "authorization: Bearer $(cat "$tmp/$R.jwt")" -H 'content-type: application/json' \
  -H 'accept: application/json, text/event-stream' -H 'mcp-protocol-version: 2026-07-28' -H 'mcp-method: server/discover' \
  -d '{"jsonrpc": "2.0", "id": 9, "method": "server/discover", "params": {"_meta": {"io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientInfo": {"name": "wire", "version": "0"}, "io.modelcontextprotocol/clientCapabilities": {}}}}')"
expect "server/discover in the 2026-07-28 revision answers 200 with no session" "200" "$d"
grep -q '"result"' "$tmp/discover.out" && echo "ok    server/discover returns a result" \
  || fail "server/discover returned no result: $(head -c 300 "$tmp/discover.out")"
refused() {  # refused <what> <status and arguments>: HTTP 200, a tool error, the server untouched
  [ "$2" = "200 -" ] && grep -q '"isError":true' "$tmp/rpc.out" \
    && echo "ok    $1 (a tool error, the server saw no call)" \
    || fail "$1: want HTTP 200 with isError and no call, got '$2': $(head -c 200 "$tmp/rpc.out")"
}
refused "kind Secret is refused as a tool error" "$(tool $R get_kubernetes_resources '{"apiVersion": "v1", "kind": "Secret"}')"
refused "kind secret, folded, is refused" "$(tool $R get_kubernetes_resources '{"apiVersion": "v1", "kind": "secret"}')"
refused "kind SecretList is refused" "$(tool $R get_kubernetes_resources '{"apiVersion": "v1", "kind": "SecretList"}')"
refused "kind secrets, the plural resource name, is refused" "$(tool $R get_kubernetes_resources '{"apiVersion": "v1", "kind": "secrets"}')"
refused "a kind that is a list is refused" "$(tool $R get_kubernetes_resources '{"apiVersion": "v1", "kind": ["Secret"]}')"
refused "a kind that is an object is refused" "$(tool $R get_kubernetes_resources '{"apiVersion": "v1", "kind": {"k": "Secret"}}')"
grep -q 'kind' "$tmp/rpc.out" && echo "ok    the refusal says which argument" || fail "the refusal does not name the argument"
# unseen <what> <status and arguments>: framings the rule may not read; the gateway refuses them (4xx)
# and the server sees no call at all ("-" or nothing recorded).
unseen() {
  local status="${2%% *}" seen="${2#* }"
  [ "$seen" = "$2" ] && seen=""
  case "$status" in
    4??) ;;
    200) grep -q '"isError":true' "$tmp/rpc.out" || { fail "$1: 200 without a tool error: $2"; return; } ;;
    *) fail "$1: the gateway did not refuse it: $2"; return ;;
  esac
  case "$seen" in "" | "-") echo "ok    $1 ($status, the server saw no call)" ;; *) fail "$1: the server saw a call: $2" ;; esac
}
SECRET_CALL='{"jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": {"name": "flux-operator-mcp_get_kubernetes_resources", "arguments": {"apiVersion": "v1", "kind": "Secret"}}}'
unseen "a JSON-RPC batch carrying a Secret tools/call never reaches the server with it" "$(rpc $R "[$SECRET_CALL]")"
printf '%s' "$SECRET_CALL" | gzip > "$tmp/call.gz"
: > "$tmp/mcp.jsonl"
gzcode="$(curl -s -o "$tmp/rpc.out" -w '%{http_code}' --max-time 10 "http://127.0.0.1:$gw_port/mcp" \
  -H "authorization: Bearer $(cat "$tmp/$R.jwt")" -H 'content-type: application/json' -H 'content-encoding: gzip' \
  -H 'accept: application/json, text/event-stream' -H 'mcp-protocol-version: 2025-06-18' --data-binary "@$tmp/call.gz")"
unseen "a gzip-encoded Secret tools/call never reaches the server with it" "$gzcode $(cat "$tmp/mcp.jsonl")"
expect "kind Pod reaches the server" '200 {"apiVersion":"v1","kind":"Pod"}' \
  "$(tool $R get_kubernetes_resources '{"apiVersion": "v1", "kind": "Pod"}')"
expect "no kind reaches the server, which answers it" '200 {"apiVersion":"v1"}' "$(tool $R get_kubernetes_resources '{"apiVersion": "v1"}')"
expect "another tool's argument is not the rule's" '200 {"query":"Secret"}' "$(tool $R search_flux_docs '{"query": "Secret"}')"
echo "the output guardrail (A2)"
tool $R search_flux_docs '{"query": "leak"}' >/dev/null
for shape in hunter2hunter2 abcdefghijklmnopqrstuvwxyz012345 AKIA''IOSFODNN7EXAMPLE ghp_aaaaaaaa; do
  grep -q "$shape" "$tmp/rpc.out" && fail "the tool result still carries $shape"
done
for kept in 'token=\[MASKED:pair\]' 'Bearer \[MASKED:bearer\]' 'MASKED:aws-access-token' 'MASKED:github-pat' 'plain text stays' '"type":"image"'; do
  grep -q "$kept" "$tmp/rpc.out" && echo "ok    the masked result holds $kept" || fail "the masked result lacks $kept: $(head -c 400 "$tmp/rpc.out")"
done
expect "a result with nothing secret-shaped is untouched" '200 {"query":"Secret"}' "$(tool $R search_flux_docs '{"query": "Secret"}')"
grep -q '"text":"ok"' "$tmp/rpc.out" && echo "ok    its text is the server's" || fail "a clean result was rewritten: $(head -c 200 "$tmp/rpc.out")"
passes "a GET passes the rule (the stateless backend answers it)" "$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 \
  "http://127.0.0.1:$gw_port/mcp" -H "authorization: Bearer $(cat "$tmp/$R.jwt")" -H 'accept: text/event-stream')"

# GHSA-qm3r-hhvc-62cp (fixed in 1.7.0): a tools/call with an invalid id skipped mcpAuthorization. The
# reviewer's Allow list does not grant not_granted on its included flux-operator-mcp target; the fake server
# echoes any id, so only the gateway stands between the call and the server.
I=agent-router.reviewer.internal
denied_id() {  # denied_id <what> <id as raw JSON>
  local got
  got="$(rpc $I "{\"jsonrpc\": \"2.0\", \"id\": $2, \"method\": \"tools/call\", \"params\": {\"name\": \"flux-operator-mcp_not_granted\", \"arguments\": {\"apiVersion\": \"v1\", \"kind\": \"Pod\"}}}")"
  if [ "${got#* }" != "-" ]; then fail "$1: the server saw the call: $got"; return; fi
  grep -q '"isError":false' "$tmp/rpc.out" && { fail "$1: the client got a tool result: $(head -c 200 "$tmp/rpc.out")"; return; }
  echo "ok    $1 (${got%% *}, the server saw no call)"
}
echo "an invalid id does not skip the Allow list (GHSA-qm3r-hhvc-62cp)"
denied_id "a denied tool with a valid id is refused (control)" 7
grep -q -- '-32602' "$tmp/rpc.out" && echo "ok    a denied tool answers JSON-RPC -32602" \
  || fail "a denied tool does not answer -32602: $(head -c 300 "$tmp/rpc.out")"
grep -qi 'unknown tool' "$tmp/rpc.out" && fail "the denial still reads Unknown tool: update the runbook text to what it says now"
docker logs "$gw" 2>&1 | grep -q 'authorization denied for tool' \
  && echo "ok    the proxy log names the denied tool (#3710)" || fail "no 'authorization denied for tool' line in the proxy log"
denied_id "a denied tool with id \"7 \" (a number as a string with a space) is refused" '"7 "'
denied_id "a denied tool with id null is refused" null
denied_id "a denied tool with an object id is refused" '{"n": 7}'

echo "the tools/call rate limit (A4)"
cap="$(python3 -c 'import sys,yaml; c=yaml.safe_load(open(sys.argv[1])); print(next(r for r in c["binds"][0]["listeners"][0]["routes"] if r["name"]=="mcp")["policies"].get("localRateLimit",{}).get("conditional",[{}])[0].get("maxTokens",0))' "$tmp/gateway.yaml")"
[ "$cap" -gt 0 ] || fail "no local rate limit on the MCP route"
okc=0; errc=0
for _ in $(seq 1 $((cap + 5))); do
  tool other-run search_flux_docs '{"query": "x"}' >/dev/null
  if grep -q '"isError":true' "$tmp/rpc.out"; then errc=$((errc + 1)); else okc=$((okc + 1)); fi
done
[ "$okc" -le "$cap" ] && [ "$okc" -ge $((cap - 1)) ] && [ "$errc" -ge 5 ] \
  && echo "ok    a run's tools/call beyond its bucket ($cap) answers a tool error ($okc passed, $errc limited)" \
  || fail "the per-run limit did not hold: $okc passed, $errc limited, bucket $cap"
expect "a limited call is HTTP 200, a tool error, and never reaches the server" "200 -" "$(tool other-run search_flux_docs '{"query": "x"}')"
expect "tools/list is not counted: the same run still lists" "200 -" "$(rpc other-run '{"jsonrpc": "2.0", "id": 2, "method": "tools/list"}')"
grep -q 'flux-operator-mcp_search_flux_docs' "$tmp/rpc.out" && echo "ok    and the list is served" || fail "tools/list was limited: $(head -c 200 "$tmp/rpc.out")"
expect "another run has its own bucket" '200 {"query":"x"}' "$(tool $R search_flux_docs '{"query": "x"}')"

[ "$fails" -eq 0 ] || { echo "$fails failure(s)"; exit 1; }
echo PASS
