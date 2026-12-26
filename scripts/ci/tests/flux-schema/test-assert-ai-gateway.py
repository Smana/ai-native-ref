#!/usr/bin/env python3
"""Tests for assert-ai-gateway.py. The compliant shape is the committed base itself; each
case breaks one thing in a copy and expects the rule that names it.

Run: python3 scripts/ci/tests/flux-schema/test-assert-ai-gateway.py
"""
import copy
import importlib.util
import pathlib
import sys

import yaml

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[3]
SUBJECT_DIR = HERE.parent.parent / "flux-schema"
sys.path.insert(0, str(SUBJECT_DIR))
spec = importlib.util.spec_from_file_location("assert_ai_gateway", SUBJECT_DIR / "assert-ai-gateway.py")
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)

BASE = [d for f in sorted((ROOT / "infrastructure/base/ai-gateway").rglob("*.yaml"))
        for d in yaml.safe_load_all(f.read_text()) if isinstance(d, dict) and d.get("kind") != "Kustomization"]
FAILURES = []


def check(name, condition, detail=""):
    print(f"  {'ok  ' if condition else 'FAIL'} {name}{'' if condition else ' -- ' + detail}")
    if not condition:
        FAILURES.append(name)


def errors(objs):
    return [e for c in gate.CHECKS for e in c(objs)]


def get(objs, kind, name):
    return next(o for o in objs if o["kind"] == kind and o["metadata"]["name"] == name)


def broken(name, rule, change):
    objs = copy.deepcopy(BASE)
    change(objs)
    got = errors(objs)
    check(name, len(got) >= 1 and all(e.startswith(rule + ":") for e in got), f"wanted {rule}, got {got}")


def drop(kind, name):
    return lambda objs: objs.remove(get(objs, kind, name))


def traffic(objs):
    return get(objs, "AgentgatewayPolicy", "clients")["spec"]["traffic"]


def client(objs):
    return get(objs, "ExternalSecret", "client-openwebui")["spec"]


def set_entry(text):
    def change(objs):
        client(objs)["target"]["template"]["data"] = {"openwebui": text}
    return change


def fim(name):
    return {"kind": "HTTPRoute", "metadata": {"name": name, "namespace": "llm"},
            "spec": {"parentRefs": [{"name": "ai-gateway", "namespace": "ai-gateway"}],
                     "rules": [{"matches": [{"path": {"type": "Exact", "value": "/v1/completions"}}]}]}}


check("the committed base passes", errors(BASE) == [], str(errors(BASE)))
check("an empty bundle does not pass", {e[:4] for e in errors([])} == {"AIG1", "AIG2", "AIG3", "AIG4"}, str(errors([])))

listener = lambda o: get(o, "Gateway", "ai-gateway")["spec"]["listeners"][0]  # noqa: E731
broken("the Envoy class", "AIG1", lambda o: get(o, "Gateway", "ai-gateway")["spec"].update(gatewayClassName="envoy-ai-gateway"))
broken("routes from every namespace", "AIG1", lambda o: listener(o)["allowedRoutes"].update(namespaces={"from": "All"}))
broken("route kinds left to the default", "AIG1", lambda o: listener(o)["allowedRoutes"].pop("kinds"))
broken("no key policy", "AIG2", lambda o: traffic(o).pop("apiKeyAuthentication"))
broken("Permissive keys", "AIG2", lambda o: traffic(o)["apiKeyAuthentication"].update(mode="Permissive"))
broken("a bare key with no client", "AIG3", set_entry("{{ .password }}"))
broken("a key with no metadata.client", "AIG3", set_entry('{"key":"{{ .password }}"}'))
broken("a key naming another client", "AIG3", set_entry('{"key":"{{ .password }}","metadata":{"client":"smana"}}'))
broken("a literal key", "AIG3", set_entry('{"key":"sk-1","metadata":{"client":"openwebui"}}'))
broken("a key redrawn on refresh", "AIG3", lambda o: client(o).pop("refreshPolicy"))
broken("a key nobody can read", "AIG3", drop("PushSecret", "client-openwebui"))
broken("a revoked key left in the store", "AIG3", lambda o: get(o, "PushSecret", "client-openwebui")["spec"].pop("deletionPolicy"))
broken("no limit", "AIG4", lambda o: traffic(o).pop("rateLimit"))
broken("one bucket for everybody", "AIG4", lambda o: traffic(o)["rateLimit"]["conditional"][1]["policy"]["local"][0].pop("key"))
broken("tier-frontier's own limit gone", "AIG4", lambda o: traffic(o)["rateLimit"]["conditional"].pop(0))
broken("a prompt in the access log", "AIG5", lambda o: get(o, "AgentgatewayPolicy", "frontend")["spec"]["frontend"]
       ["accessLog"]["attributes"]["add"].append({"name": "p", "expression": "llm.prompt"}))
broken("a hosted model with no price", "AIG6", lambda o: get(o, "AgentgatewayModel", "tier-frontier")["spec"]
       ["policies"]["transformations"][0].update(expression='"glm-0"'))
broken("two owners of /v1/completions", "AIG7", lambda o: o.extend([fim("a"), fim("b")]))
broken("the agents' gateway named", "AIG8", lambda o: get(o, "VMPodScrape", "ai-gateway")["spec"]
       .update(namespaceSelector={"matchNames": ["agent-gateway"]}))
one = copy.deepcopy(BASE) + [fim("a")]
check("one owner of /v1/completions passes", errors(one) == [], str(errors(one)))
broken("an Envoy object left behind", "AIG9", lambda o: o.append(
    {"apiVersion": "gateway.envoyproxy.io/v1alpha1", "kind": "Backend", "metadata": {"name": "b", "namespace": "llm"}}))

print("all passed" if not FAILURES else f"{len(FAILURES)} failed: {', '.join(FAILURES)}")
sys.exit(1 if FAILURES else 0)
