#!/usr/bin/env python3
"""The model lab: every model is pinned, stops by itself, and nothing deploys it through Flux."""
import pathlib
import re
import subprocess
import sys

import yaml

ROOT = pathlib.Path(__file__).resolve().parents[3]
LAB = ROOT / "scripts/ops/k8s/model-lab"
failed = 0


def check(name, ok):
    global failed
    failed += not ok
    print("ok   " if ok else "FAIL ", name)


for model in ("gemma", "muse", "devstral", "nano"):
    text = subprocess.run([str(LAB / "lab.sh"), "render", model], capture_output=True, text=True, check=True).stdout
    job = next(d for d in yaml.safe_load_all(text) if d["kind"] == "Job")
    pod = job["spec"]["template"]["spec"]
    c = pod["containers"][0]
    check(f"{model}: image pinned by digest", bool(re.search(r"@sha256:[0-9a-f]{64}$", c["image"])))
    check(f"{model}: weights pinned by commit", any(re.fullmatch(r"--revision=[0-9a-f]{40}", a) for a in c["args"]))
    check(f"{model}: stops within two hours", job["spec"]["activeDeadlineSeconds"] <= 7200)
    check(f"{model}: every argument is a string", all(isinstance(a, str) for a in c["args"]))
    check(f"{model}: no cluster token", pod["automountServiceAccountToken"] is False)
pool = yaml.safe_load((LAB / "gpu-h100.yaml").read_text())["spec"]
check("h100: one GPU at most", pool["limits"]["nvidia.com/gpu"] == "1")
check("h100: the node expires", pool["template"]["spec"]["expireAfter"] == "3h")
sys.exit(failed)
