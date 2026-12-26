#!/usr/bin/env python3
"""Gate the rendered bundle on ai-gateway invariants that span objects.

Every object below is valid alone; breaking a rule leaves the gateway serving, but wrong.

  AIG1  One Gateway ai-gateway/ai-gateway of class agentgateway, one listener on 8080,
        admitting AgentgatewayModel and HTTPRoute from ai-gateway and llm only.
  AIG2  A policy on the whole Gateway demands an API key: mode Strict, Secrets by label.
  AIG3  Every key Secret holds one JSON entry naming its own client, drawn once, and is
        copied to ai-gateway/clients/<client>. Without metadata.client the limit's key
        fails to evaluate and all such clients share one bucket.
  AIG4  Token limits are local, hourly and keyed on apiKey.client; tier-frontier has its
        own, and the last entry has no condition.
  AIG5  No log, metric or trace attribute reads a prompt, an answer or a body.
  AIG6  Hosted models live in ai-gateway, and the name they send has a price.
  AIG7  At most one HTTPRoute claims /v1/completions: the path carries no model, so a
        second claim's autocomplete would be answered by the first one's model.
  AIG8  Nothing in ai-gateway names the agents' gateway namespace.
  AIG9  No envoyproxy.io object is left in the bundle.

Usage: assert-ai-gateway.py [BUNDLE_DIR]    (default .bundle)
Exit:  0 clean, 1 violations (each printed), 2 bundle missing.
"""
import json
import pathlib
import re
import sys

import yaml

from yamlcompat import YAML_LOADER

NS = NAME = "ai-gateway"
CLASS = "agentgateway"
KEY_LABEL = {"ai-gateway.ogenki.io/api-key": "true"}
CLIENT_KEY = "apiKey.client"  # pragma: allowlist secret
HOSTED_LIMIT = 'llm.requestModel == "tier-frontier"'
CONTENT = re.compile(r"llm\.(prompt|completion)|request\.body|response\.body|\bmessages\b|\binput\b")
MODEL_LITERAL = re.compile(r'^"([^"]+)"$')


def meta(obj):
    return obj.get("metadata") or {}


def spec_of(obj):
    return obj.get("spec") or {}


def ref(obj):
    return f"{obj.get('kind')} {meta(obj).get('namespace', '')}/{meta(obj).get('name', '')}"


def load_objects(bundle_dir):
    objs = []
    for path in sorted(pathlib.Path(bundle_dir).glob("*.yaml")):
        for doc in yaml.load_all(path.read_text(), Loader=YAML_LOADER):
            if isinstance(doc, dict) and doc.get("kind"):
                objs.append(doc)
    return objs


def of(objs, kind, namespace=NS):
    return [o for o in objs if o.get("kind") == kind and namespace in (None, meta(o).get("namespace"))]


def on_gateway(refs, own_ns):
    return any(r.get("name") == NAME and r.get("kind", "Gateway") == "Gateway"
               and (r.get("namespace") or own_ns) == NS for r in refs or [])


def gateway_policies(objs):
    """Policies on the whole Gateway: one with a sectionName covers a listener only."""
    return [p for p in of(objs, "AgentgatewayPolicy")
            if any(t.get("kind") == "Gateway" and t.get("name") == NAME and not t.get("sectionName")
                   for t in spec_of(p).get("targetRefs") or [])]


def check_gateway(objs):
    gws = [g for g in of(objs, "Gateway") if meta(g).get("name") == NAME]
    if not gws:
        return ["AIG1: no Gateway ai-gateway/ai-gateway in the bundle (a layout regression, not compliance)"]
    out = []
    for g in gws:
        if spec_of(g).get("gatewayClassName") != CLASS:
            out.append(f"AIG1: {ref(g)} is of class {spec_of(g).get('gatewayClassName')}, not {CLASS}")
        listeners = spec_of(g).get("listeners") or []
        if [lst.get("port") for lst in listeners] != [8080]:
            out.append(f"AIG1: {ref(g)} must have one listener, on 8080")
        for lst in listeners:
            allowed = lst.get("allowedRoutes") or {}
            if {k.get("kind") for k in allowed.get("kinds") or []} != {"AgentgatewayModel", "HTTPRoute"}:
                out.append(f"AIG1: {ref(g)} must admit AgentgatewayModel and HTTPRoute, and name them")
            ns = allowed.get("namespaces") or {}
            exprs = (ns.get("selector") or {}).get("matchExpressions") or []
            if ns.get("from") != "Selector" or [(e.get("key"), e.get("operator"), sorted(e.get("values") or []))
                                                for e in exprs] != [("kubernetes.io/metadata.name", "In", [NS, "llm"])]:
                out.append(f"AIG1: {ref(g)} must admit routes from {NS} and llm only")
    return out


def check_keys_required(objs):
    auth = [(p, (spec_of(p).get("traffic") or {}).get("apiKeyAuthentication")) for p in gateway_policies(objs)]
    auth = [(p, a) for p, a in auth if a]
    if not auth:
        return ["AIG2: no policy on the whole Gateway demands an API key"]
    out = []
    for p, a in auth:
        if a.get("mode") != "Strict":
            out.append(f"AIG2: {ref(p)} apiKeyAuthentication.mode must be written Strict, got {a.get('mode')}")
        if (a.get("secretSelector") or {}).get("matchLabels") != KEY_LABEL:
            out.append(f"AIG2: {ref(p)} must select key Secrets by {KEY_LABEL}")
    return out


def check_key_secrets(objs):
    out, clients = [], {}
    pushes = {((spec_of(p).get("selector") or {}).get("secret") or {}).get("name"): p for p in of(objs, "PushSecret")}
    for es in of(objs, "ExternalSecret"):
        target = spec_of(es).get("target") or {}
        template = target.get("template") or {}
        if ((template.get("metadata") or {}).get("labels") or {}) != KEY_LABEL:
            continue
        data = template.get("data") or {}
        try:
            (entry, text), = data.items()
            body = json.loads(text.replace("{{ .password }}", "k"))
            client = body["metadata"]["client"]
            if body["key"] != "k" or client != entry:
                raise ValueError
        except (ValueError, KeyError, TypeError):
            out.append(f"AIG3: {ref(es)} must hold one JSON entry with a generated key and metadata.client "
                       "equal to the entry's name")
            continue
        clients[client] = clients.get(client, set()) | {meta(es).get("name")}
        if spec_of(es).get("refreshPolicy") != "CreatedOnce":
            out.append(f"AIG3: {ref(es)} must set refreshPolicy CreatedOnce, or each refresh locks {client} out")
        push = pushes.get(target.get("name"))
        keys = [((d.get("match") or {}).get("remoteRef") or {}).get("remoteKey")
                for d in spec_of(push or {}).get("data") or []]
        if keys != [f"{NS}/clients/{client}"]:
            out.append(f"AIG3: {ref(es)} is not copied to {NS}/clients/{client}, so its owner cannot read it")
        elif spec_of(push).get("deletionPolicy") != "Delete":
            out.append(f"AIG3: {ref(push)} must set deletionPolicy Delete, or a revoked key stays in the store")
    out += [f"AIG3: client {c} has several keys: {', '.join(sorted(n))}" for c, n in clients.items() if len(n) > 1]
    return out if clients else out + ["AIG3: no client key in the bundle"]


def check_limits(objs):
    limits = [(p, (spec_of(p).get("traffic") or {}).get("rateLimit")) for p in gateway_policies(objs)]
    limits = [(p, r) for p, r in limits if r]
    if not limits:
        return ["AIG4: no policy on the whole Gateway sets a token limit"]
    out = []
    for p, r in limits:
        entries = r.get("conditional") or []
        if [e.get("condition") for e in entries] != [HOSTED_LIMIT, None]:
            out.append(f"AIG4: {ref(p)} must hold two limits: {HOSTED_LIMIT}, then one with no condition")
        for e in entries or [{"policy": r}]:
            policy = e.get("policy") or {}
            if policy.get("global"):
                out.append(f"AIG4: {ref(p)} uses a rate-limit server; ai-gateway's limits are local")
            for rule in policy.get("local") or [{}]:
                if rule.get("key") != CLIENT_KEY or rule.get("unit") != "Hours" or not rule.get("tokens"):
                    out.append(f"AIG4: {ref(p)} limit {rule} must count tokens per hour, keyed on {CLIENT_KEY}")
    return out


def check_no_content(objs):
    out = []
    for p in of(objs, "AgentgatewayPolicy"):
        frontend = spec_of(p).get("frontend") or {}
        for where in ("accessLog", "metrics", "tracing"):
            for a in ((frontend.get(where) or {}).get("attributes") or {}).get("add") or []:
                if CONTENT.search(a.get("expression", "")):
                    out.append(f"AIG5: {ref(p)} {where} attribute {a.get('name')} records content: {a['expression']}")
    return out


def check_hosted_models(objs):
    catalog = next((json.loads(c["data"]["catalog.json"]) for c in of(objs, "ConfigMap")
                    if meta(c).get("name") == "ai-gateway-model-catalog"), {"providers": {}})
    out = []
    for m in of(objs, "AgentgatewayModel", None):
        s = spec_of(m)
        if not on_gateway(s.get("parentRefs"), meta(m).get("namespace")) or not s.get("provider"):
            continue
        if (s.get("custom") or {}).get("backendRef"):
            continue
        if meta(m).get("namespace") != NS:
            out.append(f"AIG6: {ref(m)} is a hosted model outside {NS}")
        sent = next((t.get("expression", "") for t in (s.get("policies") or {}).get("transformations") or []
                     if t.get("field") == "model"), f'"{(s.get("match") or {}).get("model") or meta(m).get("name")}"')
        name = MODEL_LITERAL.match(sent)
        provider = (s.get("custom") or {}).get("providerOverride") or ""
        if not name or name.group(1) not in ((catalog["providers"].get(provider) or {}).get("models") or {}):
            out.append(f"AIG6: {ref(m)} sends model {sent}, which has no {provider or 'custom'} price: "
                       "its spend would count as $0")
    return out


def check_completions(objs):
    claims = sorted({ref(r) for r in of(objs, "HTTPRoute", None)
                     if on_gateway(spec_of(r).get("parentRefs"), meta(r).get("namespace"))
                     and any((m.get("path") or {}).get("value") == "/v1/completions"
                             for rule in spec_of(r).get("rules") or [] for m in rule.get("matches") or [])})
    return [f"AIG7: /v1/completions is claimed by {', '.join(claims)}; it can serve one model"] if len(claims) > 1 else []


def check_independence(objs):
    return [f"AIG8: {ref(o)} names agent-gateway; the two gateways share the controller only"
            for o in objs if meta(o).get("namespace") == NS and re.search(r'"agent-gateway"', json.dumps(o, default=str))]


def check_no_envoy(objs):
    return [f"AIG9: {ref(o)} is an {o['apiVersion']} object; ai-gateway runs on agentgateway"
            for o in objs if "envoyproxy.io" in str(o.get("apiVersion"))]


CHECKS = [check_gateway, check_keys_required, check_key_secrets, check_limits, check_no_content,
          check_hosted_models, check_completions, check_independence, check_no_envoy]


def main(argv):
    bundle = pathlib.Path(argv[0] if argv else ".bundle")
    if not bundle.is_dir():
        print(f"error: bundle directory {bundle} not found; run render-bundle.py first", file=sys.stderr)
        return 2
    objs = load_objects(bundle)
    # A base and its overlays are all in the bundle: report one defect once.
    errors = list(dict.fromkeys(e for check in CHECKS for e in check(objs)))
    for error in errors:
        print(f"FAIL {error}", file=sys.stderr)
    print(f"ai-gateway invariants: {len(CHECKS)} checks, {len(errors)} violations")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
