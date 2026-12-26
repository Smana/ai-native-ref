#!/usr/bin/env python3
# requires: kubectl python3
"""The serving layer: one default claim, the same on both clouds; one small GPU node; closed sign-up."""
import pathlib
import re
import subprocess
import sys

import yaml

ROOT = pathlib.Path(__file__).resolve().parents[3]
failed = 0


def check(name, ok, detail=""):
    global failed
    failed += not ok
    print("ok   " if ok else "FAIL ", name, "" if ok else detail)


def build(path):
    out = subprocess.run(["kubectl", "kustomize", "--load-restrictor=LoadRestrictionsNone", str(ROOT / path)],
                         capture_output=True, text=True, check=True).stdout
    return [d for d in yaml.safe_load_all(out) if d]


def quantity(value):
    return int(value.removesuffix("Gi"))


claims = {c: [d for d in build(p) if d["kind"] == "InferenceService"]
          for c, p in (("aws", "apps/llm"), ("gcp", "apps/gcp-0/llm"))}
check("one default claim", [len(v) for v in claims.values()] == [1, 1], {c: len(v) for c, v in claims.items()})
check("the claim is the same on both clouds", claims["aws"] == claims["gcp"])
spec = claims["aws"][0]["spec"]
image = spec["model"].get("image", "")
check("weights from the platform's registry, by digest",
      bool(re.fullmatch(r"\$\{model_registry\}/[a-z0-9.-]+@sha256:[0-9a-f]{64}", image)) and "0" * 64 not in image, image)
check("coding clients can call tools", bool(spec["model"].get("toolCallParser")))
# A g6.xlarge and a g2-standard-4 have 16 GiB; the node keeps some for itself.
res = spec.get("resources", {})
check("the pod fits a 16 GiB node",
      quantity(res.get("requests", {}).get("memory", "99Gi")) <= 11 and quantity(res.get("limits", {}).get("memory", "99Gi")) <= 14, res)

gpu = {d["kind"]: d["spec"] for d in build("infrastructure/base/karpenter-nodepools-gpu")}
check("one GPU at most", gpu["NodePool"]["limits"]["nvidia.com/gpu"] == "1")
want = re.search(r'variable "kubernetes_version".*?default\s*=\s*"([\d.]+)"',
                 (ROOT / "opentofu/aws/eks/init/variables.tf").read_text(), re.S).group(1)
ami = gpu["EC2NodeClass"]["amiSelectorTerms"][0]["ssmParameter"]
check("the GPU node image follows the cluster version", f"aws-k8s-{want}-nvidia" in ami, f"{ami}, cluster {want}")

app = next(d for d in build("apps/base/openwebui") if d["kind"] == "App")["spec"]
env = {e["name"]: e.get("value") for e in app["env"]}
for name, value in {"DEFAULT_USER_ROLE": "pending", "ENABLE_SIGNUP": "false", "ENABLE_PASSWORD_AUTH": "false",  # pragma: allowlist secret
                    "ENABLE_LOGIN_FORM": "false", "ENABLE_PERSISTENT_CONFIG": "false"}.items():
    check(f"OpenWebUI {name}={value}", env.get(name) == value, env.get(name))
check("OpenWebUI uses the default claim", env.get("DEFAULT_MODELS") == claims["aws"][0]["metadata"]["name"])

cron = next(d for d in build("tooling/base/promptfoo") if d["kind"] == "CronJob")["spec"]
check("the evaluation does not start a GPU every night", cron.get("suspend") is True)
sys.exit(failed)
