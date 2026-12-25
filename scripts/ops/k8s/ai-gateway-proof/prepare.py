"""kustomize output of infrastructure/base/ai-gateway on stdin -> what a bare k3d can apply.
Kept: the Gateway, its parameters, policies, catalog and tier-frontier, unchanged except that
tier-frontier calls the fake, and the limits are low enough to reach."""
import sys

import yaml

KEEP = {"Gateway", "AgentgatewayParameters", "AgentgatewayPolicy", "AgentgatewayModel", "ConfigMap"}
LIMITS = (150, 100000)
docs = [d for d in yaml.safe_load_all(sys.stdin) if d and d["kind"] in KEEP]
for d in docs:
    if d["kind"] == "AgentgatewayModel":
        d["spec"]["baseURL"] = "http://fake-llm.llm.svc.cluster.local:8000/api/paas/v4"
    limits = ((d["spec"] if "spec" in d else {}).get("traffic") or {}).get("rateLimit")
    for entry, tokens in zip((limits or {}).get("conditional") or [], LIMITS):
        entry["policy"]["local"][0]["tokens"] = tokens
yaml.safe_dump_all(docs, sys.stdout, sort_keys=False)
