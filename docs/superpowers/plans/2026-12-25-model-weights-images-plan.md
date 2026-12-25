# Model weights as signed images: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. Steps marked **OWNER** bill money, change a cloud account or delete data: an agent prepares them and stops.

**Goal:** A model's weights reach the GPU pod as a signed, read-only container image built by CI, and namespace `llm` refuses any other image volume.

**Architecture:** A catalogue file in Git fixes the source revision and every file hash. One workflow streams each file into its own uncompressed layer, pushes the image to ECR, copies the same digest to Artifact Registry and signs it in both. OpenTofu in `cloud-native-ref` owns the registries and the CI identities. The host publishes `model_registry`; a Kyverno policy checks registry, digest and signature.

**Tech Stack:** Python 3 (standard library and PyYAML), `oras` 1.5.0, cosign 3, GitHub Actions OIDC, OpenTofu (`aws` ~> 6.0, `google` ~> 8.0), Kyverno `ImageValidatingPolicy` (`policies.kyverno.io/v1`), Flux.

**Spec:** [model weights as signed images](../specs/2026-12-25-model-weights-images-design.md) · **Overview:** [self-hosted serving](../specs/2026-12-25-self-hosted-serving-overview.md)

## Global Constraints

- Two repositories: **ANR** = `Smana/ai-native-ref`, **CNREF** = `Smana/cloud-native-ref`. Each task names its own. Work in a git worktree from a freshly fetched `origin/main`, and run `mise trust` in it.
- A host change is a CNREF PR first, then a `HOST_REF` bump in ANR.
- `task check` in ANR is the evidence before any claim of done. One suite alone: `task host-profile && (cd .composite && python3 scripts/ci/tests/<suite>)`.
- Agents never run `tofu apply`, `tofu destroy`, or any cloud deletion.
- Every `uses:` is pinned by commit SHA. Commits are conventional, in English, with no trailers.
- Cluster names start with `xplane-`. No key is stored anywhere: OIDC only. `HF_TOKEN` is a CI secret, needed for gated models only.
- Registry addresses: `<account>.dkr.ecr.eu-west-3.amazonaws.com/xplane-models` and `europe-west4-docker.pkg.dev/<project>/xplane-models`.
- Signing identity, spelled the same everywhere: `https://github.com/Smana/ai-native-ref/.github/workflows/model-weights.yaml@refs/heads/main`, issuer `https://token.actions.githubusercontent.com`.

## Where this plan refines the spec

| Spec | Plan | Why |
|---|---|---|
| Catalogue lists `path` and `sha256`; requires `config.json` | Adds per-file `size`; accepts `config.json` or `adapter_config.json` | Tar headers need the byte length while streaming; LoRA adapters carry `adapter_config.json` |
| Trust "only this workflow" | AWS checks `sub` **and** `job_workflow_ref`; GCP impersonates a repository-scoped Service Account via WIF | `sub` names the branch, not the workflow; SA `access_token` avoids Direct WIF STS 403s and short TTLs during 16.4 GB copies |

## File map

| Repository | File | Responsibility | Task |
|---|---|---|---|
| ANR | `scripts/ops/weights-pull-gate/{seed.py,nodes.yaml,run.sh}` | Measure cold load; deleted once decided | 1 |
| ANR | `scripts/models/weights_image.py`, `scripts/ci/tests/test-weights-image.py`, `mise.toml` | Catalogue and image builder | 2 |
| CNREF | `opentofu/aws/model-registry/`, `opentofu/gcp/model-registry/` | Registries and CI identities | 3 |
| CNREF | `opentofu/gcp/gke/init/registry.tf`, `security/base/epis/kyverno.yaml` | Read access | 4 |
| CNREF, ANR | cluster variables, `ai-boundary.yaml`, `render-bundle.py`, `HOST-CONTRACT.md` | `model_registry` | 5 |
| ANR | `.github/workflows/model-weights.yaml` | Build, copy, sign | 6 |
| ANR | `security/base/llm-policies/`, `clusters/*-llm-platform/security-llm-policies.yaml`, `scripts/ci/tests/test-llm-image-policy.sh` | Admission | 7 |
| ANR, CNREF | old storage and identities | Removal | 8 |

```mermaid
flowchart LR
  T1["1 gate (owner)"] --> T2["2 builder"] --> T6["6 workflow"]
  T1 --> T3["3 registries"] --> T4["4 read access"] --> T5["5 variable"] --> T6
  K["Kyverno 1.20.1"] --> T7["7 policy"]
  T5 --> T7
  T6 --> T8["8 removal"]
  S["specs 1b and 4: claims use the image"] --> T8
  T8 --> T9["9 deletion (owner)"]
```

---

### Task 1: The cold-pull gate (ANR)

It comes first because a bad result changes spec 1's API. It uses random files, so no model is downloaded.

**Files:**
- Create: `scripts/ops/weights-pull-gate/seed.py`, `scripts/ops/weights-pull-gate/nodes.yaml`, `scripts/ops/weights-pull-gate/run.sh`

**Interfaces:**
- Produces: one line, `KEEP the image, pull mode <default|parallel>` or `STREAM from a bucket`. Spec 4's node configuration consumes the pull mode.

- [ ] **Step 1: Write the seed script**

```python
#!/usr/bin/env python3
"""Push one random safetensors file as an image (one uncompressed layer) and to S3.

  seed.py <registry/repo> <bucket> <GiB>     needs oras, aws and twice that much free disk
"""
import hashlib, json, os, struct, subprocess, sys, tarfile, tempfile

repo, bucket, gib = sys.argv[1], sys.argv[2], float(sys.argv[3])
TENSORS, MIB = 8, 1 << 20
per = int(gib * 1024) // TENSORS * MIB
plain = ["--plain-http"] if os.environ.get("ORAS_PLAIN_HTTP") else []
layers = []


def push(path, media):
    with open(path, "rb") as fh:
        digest = "sha256:" + hashlib.file_digest(fh, "sha256").hexdigest()
    size = os.path.getsize(path)
    subprocess.run(["oras", "blob", "push", *plain, "--media-type", media, "--size", str(size),
                    f"{repo}@{digest}", path], check=True)
    return {"mediaType": media, "digest": digest, "size": size}


for n in (1,):  # the default model is one file, so one layer: it cannot be pulled in parallel with itself
    with tempfile.TemporaryDirectory() as d:
        name = f"model-{n}.safetensors"
        head = json.dumps({f"t{n}.{i}": {"dtype": "U8", "shape": [per], "data_offsets": [i * per, (i + 1) * per]}
                           for i in range(TENSORS)}).encode()
        with open(f"{d}/{name}", "wb") as fh:
            fh.write(struct.pack("<Q", len(head)) + head)
            for _ in range(TENSORS * per // MIB):
                fh.write(os.urandom(MIB))
        if bucket != "-":
            subprocess.run(["aws", "s3", "cp", f"{d}/{name}", f"s3://{bucket}/{name}"], check=True)
        with tarfile.open(f"{d}/l.tar", "w") as tar:
            tar.add(f"{d}/{name}", name)
        layers.append(push(f"{d}/l.tar", "application/vnd.oci.image.layer.v1.tar"))
with tempfile.TemporaryDirectory() as d:
    with open(f"{d}/c", "w") as fh:
        json.dump({"architecture": "amd64", "os": "linux",
                   "rootfs": {"type": "layers", "diff_ids": [x["digest"] for x in layers]}}, fh)
    with open(f"{d}/m", "w") as fh:
        json.dump({"schemaVersion": 2, "mediaType": "application/vnd.oci.image.manifest.v1+json",
                   "config": push(f"{d}/c", "application/vnd.oci.image.config.v1+json"), "layers": layers}, fh)
    subprocess.run(["oras", "manifest", "push", *plain, "--media-type",
                    "application/vnd.oci.image.manifest.v1+json", f"{repo}:gate", f"{d}/m"], check=True)
```

- [ ] **Step 2: Write the node pools**

```yaml
# Two throwaway pools: the platform's gpu-l4 class as it is, and the same with parallel pull.
apiVersion: karpenter.k8s.aws/v1
kind: EC2NodeClass
metadata: {name: weights-gate-default}
spec:
  amiFamily: Bottlerocket
  amiSelectorTerms: [{ssmParameter: /aws/service/bottlerocket/aws-k8s-1.37-nvidia/x86_64/latest/image_id}]
  role: Karpenter-${cluster_name}
  instanceStorePolicy: RAID0
  subnetSelectorTerms: [{tags: {karpenter.sh/discovery: "${environment}"}}]
  securityGroupSelectorTerms: [{tags: {karpenter.sh/discovery: "${cluster_name}"}}]
---
apiVersion: karpenter.k8s.aws/v1
kind: EC2NodeClass
metadata: {name: weights-gate-parallel}
spec:
  amiFamily: Bottlerocket
  amiSelectorTerms: [{ssmParameter: /aws/service/bottlerocket/aws-k8s-1.37-nvidia/x86_64/latest/image_id}]
  role: Karpenter-${cluster_name}
  # Omit instanceStorePolicy: RAID0 here: the soci-storage bootstrap command below owns
  # ephemeral-storage init/bind so it does not collide with Karpenter's auto-injected RAID0 command.
  subnetSelectorTerms: [{tags: {karpenter.sh/discovery: "${environment}"}}]
  securityGroupSelectorTerms: [{tags: {karpenter.sh/discovery: "${cluster_name}"}}]
  userData: |
    [settings.container-runtime]
    snapshotter = "soci"
    [settings.container-runtime-plugins.soci-snapshotter]
    pull-mode = "parallel-pull-unpack"
    [settings.container-runtime-plugins.soci-snapshotter.parallel-pull-unpack]
    max-concurrent-downloads-per-image = 10
    concurrent-download-chunk-size = "16mb"
    max-concurrent-unpacks-per-image = 10
    discard-unpacked-layers = true
    [settings.bootstrap-commands.soci-storage]
    commands = [["apiclient", "ephemeral-storage", "init"], ["apiclient", "ephemeral-storage", "bind", "--dirs", "/var/lib/containerd", "/var/lib/kubelet", "/var/log/pods", "/var/lib/soci-snapshotter"]]
    essential = true
    mode = "always"
---
apiVersion: karpenter.sh/v1
kind: NodePool
metadata: {name: weights-gate-default}
spec:
  limits: {nvidia.com/gpu: "1"}
  template:
    spec:
      nodeClassRef: {group: karpenter.k8s.aws, kind: EC2NodeClass, name: weights-gate-default}
      startupTaints: [{key: node.cilium.io/agent-not-ready, value: "true", effect: NoExecute}]
      taints: [{key: weights-gate, value: "true", effect: NoSchedule}]
      requirements:
        - {key: node.kubernetes.io/instance-type, operator: In, values: [g6.xlarge]}
        - {key: karpenter.sh/capacity-type, operator: In, values: [on-demand]}
---
apiVersion: karpenter.sh/v1
kind: NodePool
metadata: {name: weights-gate-parallel}
spec:
  limits: {nvidia.com/gpu: "1"}
  template:
    spec:
      nodeClassRef: {group: karpenter.k8s.aws, kind: EC2NodeClass, name: weights-gate-parallel}
      startupTaints: [{key: node.cilium.io/agent-not-ready, value: "true", effect: NoExecute}]
      taints: [{key: weights-gate, value: "true", effect: NoSchedule}]
      requirements:
        - {key: node.kubernetes.io/instance-type, operator: In, values: [g6.xlarge]}
        - {key: karpenter.sh/capacity-type, operator: In, values: [on-demand]}
```

- [ ] **Step 3: Write the runner**, then `chmod +x scripts/ops/weights-pull-gate/run.sh`

Node boot and vLLM's own image pull are identical across modes and are left out. For `default`/`parallel`, the script times `PodScheduled` to the last byte read and breaks out image pull (`PodScheduled` to container start) vs NVMe read so both stages are visible; for `stream`, it installs CPU `torch` (required by `runai-model-streamer[s3]`) and times only the S3 stream+read after setup so all three modes compare weights delivery apples-to-apples.

```bash
#!/usr/bin/env bash
# Cold weights load on a fresh g6.xlarge, three times per mode. Owner-run: it starts billed nodes.
#   run.sh <image@digest> <bucket>     namespace weights-gate and its Secret aws must exist
#   run.sh decide < results            apply the decision rule to "<mode> <seconds>" lines
set -euo pipefail

decide() {
  sort -k1,1 -k2,2n | awk '
    { v[$1, ++n[$1]] = $2 }
    END {
      for (m in n) { med[m] = v[m, int((n[m] + 1) / 2)]; printf "median %-9s %ds\n", m, med[m] }
      best = med["parallel"] < med["default"] ? "parallel" : "default"
      print (med[best] <= med["stream"] + 60 ? "KEEP the image, pull mode " best : "STREAM from a bucket")
    }'
}
[ "${1:-}" = decide ] && { decide; exit; }

image=$1 bucket=$2 k="kubectl -n weights-gate"
out=$(mktemp)
for run in 1 2 3; do
  for mode in default parallel stream; do
    pool=weights-gate-default; [ "$mode" = parallel ] && pool=weights-gate-parallel
    if [ "$mode" = stream ]; then
      # runai-model-streamer[s3] requires torch; install CPU-only torch + streamer before starting
      # the stopwatch (in production both ship inside the vLLM image, pulled identically in all modes).
      ctr="{name: c, image: 'python:3.12-slim', envFrom: [{secretRef: {name: aws}}],
        env: [{name: RUNAI_STREAMER_MEMORY_LIMIT, value: '8000000000'}, {name: AWS_DEFAULT_REGION, value: eu-west-3}],
        command: [sh, -c, \"pip install -q --index-url https://download.pytorch.org/whl/cpu torch && pip install -q 'runai-model-streamer[s3]' && python -c '
      import time; from runai_model_streamer import SafetensorsStreamer as S; t = time.time(); s = S().__enter__();
      s.stream_files([\\\"s3://$bucket/model-1.safetensors\\\"]);
      n = sum(1 for _ in s.get_tensors()); assert n == 8; print(\\\"seconds\\\", round(time.time() - t))'\"]}"
      vol="[]"
    else
      # Record container start and read end separately so pull+unpack vs NVMe read are both visible.
      ctr="{name: c, image: 'busybox:1.37', volumeMounts: [{name: w, mountPath: /w, readOnly: true}],
        command: [sh, -c, 'start=\$(date +%s); cat /w/*.safetensors >/dev/null && echo \"times \$start \$(date +%s)\"']}"
      vol="[{name: w, image: {reference: '$image', pullPolicy: Always}}]"
    fi
    $k apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: gate}
spec:
  restartPolicy: Never
  nodeSelector: {karpenter.sh/nodepool: $pool}
  tolerations: [{key: weights-gate, operator: Exists}]
  containers: [$ctr]
  volumes: $vol
YAML
    $k wait pod/gate --for=jsonpath='{.status.phase}'=Succeeded --timeout=30m >/dev/null
    log=$($k logs gate | tail -1)
    if [ "$mode" = stream ]; then
      s=${log#seconds }
      echo "$mode $s # pull=0s read=${s}s" | tee -a "$out"
    else
      at=$(date -d "$($k get pod gate -o jsonpath='{.status.conditions[?(@.type=="PodScheduled")].lastTransitionTime}')" +%s)
      read -r _ start end <<<"$log"
      s=$((end - at))
      echo "$mode $s # pull=$((start - at))s read=$((end - start))s" | tee -a "$out"
    fi
    # A new node for every run, or the second pull finds the first one's layers.
    $k delete pod gate --wait >/dev/null
    kubectl delete nodeclaim -l "karpenter.sh/nodepool=$pool" --wait >/dev/null
  done
done
decide <"$out"
```

- [ ] **Step 4: Check the decision rule offline**

```bash
printf 'default 200\ndefault 210\ndefault 190\nparallel 90\nparallel 95\nparallel 300\nstream 40\nstream 45\nstream 41\n' \
  | scripts/ops/weights-pull-gate/run.sh decide | tail -1
printf 'default 200\nparallel 190\nstream 40\n' | scripts/ops/weights-pull-gate/run.sh decide | tail -1
```

Expected: `KEEP the image, pull mode parallel`, then `STREAM from a bucket`.

- [ ] **Step 5: Commit**

```bash
git add scripts/ops/weights-pull-gate
git commit -m "test(llm): measure a cold weights load from an image and from a bucket"
```

- [ ] **Step 6: OWNER. Run it on aws-0**

Needs aws-0 up on Kubernetes 1.35 or later (the first with image volumes on by default), 35 GB of free disk and credentials for the account. It pushes 16.4 GB twice, the size of the default model's single file, from the machine that runs it, then starts nine on-demand `g6.xlarge` nodes, one at a time.

```bash
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
export AWS_DEFAULT_REGION=eu-west-3 REG=$ACCOUNT.dkr.ecr.eu-west-3.amazonaws.com BUCKET=weights-gate-$ACCOUNT
aws ecr create-repository --repository-name weights-gate
aws s3 mb "s3://$BUCKET"
aws ecr get-login-password | oras login --username AWS --password-stdin "$REG"
python3 scripts/ops/weights-pull-gate/seed.py "$REG/weights-gate" "$BUCKET" 15.3

kubectl create namespace weights-gate
kubectl -n weights-gate create secret generic aws \
  --from-env-file=<(aws configure export-credentials --format env-no-export)
cluster_name=aws-0 environment=$(kubectl -n flux-system get cm eks-aws-0-vars -o jsonpath='{.data.environment}') \
  envsubst '$cluster_name $environment' < scripts/ops/weights-pull-gate/nodes.yaml | kubectl apply -f -
scripts/ops/weights-pull-gate/run.sh "$REG/weights-gate@$(oras resolve "$REG/weights-gate:gate")" "$BUCKET"
```

If the exported credentials expire during the run, recreate the Secret and start again.

- [ ] **Step 7: OWNER. Remove what the gate created**

```bash
kubectl delete -f scripts/ops/weights-pull-gate/nodes.yaml
kubectl delete namespace weights-gate
aws ecr delete-repository --repository-name weights-gate --force
aws s3 rb "s3://$BUCKET" --force
```

- [ ] **Step 8: Record and apply the decision**

Paste the nine lines and three medians into the spec's gate section, `git rm -r scripts/ops/weights-pull-gate`, and commit `docs(specs): record the cold weights load measurement`.

| Output | What happens |
|---|---|
| `KEEP …` | Continue. Give the pull mode to spec 4 |
| `STREAM …` | **Stop after Task 2.** Tasks 3 to 7 and spec 1's `spec.model.image` need a revised spec |

---

### Task 2: The catalogue and the image builder (ANR)

**Files:**
- Create: `scripts/models/weights_image.py`, `models/README.md`
- Modify: `mise.toml` (add `oras = "1.5.0"` under `[tools]`)
- Test: `scripts/ci/tests/test-weights-image.py`

**Interfaces:**
- Produces: `weights_image.py lock <repository> <revision> <name>`, `check <catalogue>...`, `tag <catalogue>` (prints the tag), `build <catalogue> <registry/repo>` (prints `sha256:…`, progress on stderr). Environment: `HF_TOKEN`, `HF_ENDPOINT`, `ORAS_PLAIN_HTTP`.
- Each catalogue file entry has `path`, `size` and `sha256`. The size is needed to write a layer header before the download ends.

- [ ] **Step 1: Write the failing test**

```python
#!/usr/bin/env python3
# requires: python3 oras docker
"""weights_image.py against a fake Hugging Face and a throwaway registry."""
import functools, hashlib, http.server, json, os, pathlib, shutil, subprocess, sys, tempfile, threading

ROOT = pathlib.Path(__file__).resolve().parents[3]
TOOL = [sys.executable, str(ROOT / "scripts/models/weights_image.py")]
# Note: docker.io anonymous pulls can hit rate limits on shared CI runners; pin by digest or
# override REGISTRY_IMAGE with a mirror (for example ghcr.io/distribution/distribution:3.0.0).
REGISTRY = os.environ.get("REGISTRY_IMAGE", "docker.io/library/registry:3.0.0")
REV = "a" * 40
FILES = {"config.json": b'{"model_type": "fake"}', "LICENSE": b"Apache-2.0\n",
         "model-00001-of-00001.safetensors": bytes(range(256)) * 5000}
fails = 0


def check(what, ok, detail=""):
    global fails
    print(("ok    " if ok else "FAIL  ") + what + ("" if ok else f": {detail}"))
    fails += not ok


# Always validate committed catalogues, even when Docker is unavailable.
r = subprocess.run([*TOOL, "check", *sorted(map(str, (ROOT / "models").glob("*.yaml")))],
                   capture_output=True, text=True)
check("every committed catalogue is valid", r.returncode == 0, r.stderr)
if fails:
    print(f"{fails} failure(s)")
    sys.exit(1)

if subprocess.run(["docker", "info"], capture_output=True).returncode:
    print("no Docker daemon")
    sys.exit(77)

tmp = pathlib.Path(tempfile.mkdtemp())
web = tmp / "hf"
resolve = web / "org/fake/resolve" / REV
resolve.mkdir(parents=True)
for name, data in FILES.items():
    (resolve / name).write_bytes(data)
api = web / "api/models/org/fake"
(api / "revision").mkdir(parents=True)
(api / "tree").mkdir()
(api / "revision" / REV).write_text(json.dumps({"cardData": {"license": "apache-2.0"}}))
(api / "tree" / REV).write_text(json.dumps(
    [{"type": "file", "path": n, "size": len(d)} for n, d in FILES.items()]
    + [{"type": "file", "path": "modeling_fake.py", "size": 1}]))


class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *a):
        pass


srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Quiet, directory=str(web)))
threading.Thread(target=srv.serve_forever, daemon=True).start()
cid = subprocess.run(["docker", "run", "-d", "--rm", "-p", "127.0.0.1:0:5000", REGISTRY],
                     check=True, capture_output=True, text=True).stdout.strip()
try:
    port = subprocess.run(["docker", "port", cid, "5000/tcp"], check=True, capture_output=True,
                          text=True).stdout.strip().rsplit(":", 1)[1]
    env = {**os.environ, "HF_ENDPOINT": f"http://127.0.0.1:{srv.server_port}", "ORAS_PLAIN_HTTP": "1"}
    env.pop("HF_TOKEN", None)
    run = lambda *a: subprocess.run([*TOOL, *a], cwd=tmp, env=env, capture_output=True, text=True)
    (tmp / "models").mkdir()

    r = run("lock", "org/fake", REV, "fake")
    check("lock writes a valid catalogue", r.returncode == 0, r.stderr)
    text = (tmp / "models/fake.yaml").read_text()
    check("lock leaves Python out and says so",
          "modeling_fake.py" not in text and "left out: modeling_fake.py" in r.stderr, r.stderr)
    check("lock records the real hash", hashlib.sha256(FILES["config.json"]).hexdigest() in text, text)

    a, b = (run("build", "models/fake.yaml", f"127.0.0.1:{port}/{n}") for n in ("one", "two"))
    check("two builds give one digest", a.returncode == 0 and a.stdout == b.stdout, a.stderr + b.stderr)
    again = run("build", "models/fake.yaml", f"127.0.0.1:{port}/one")
    check("rebuild skips existing blobs without BrokenPipeError",
          again.returncode == 0 and again.stdout == a.stdout, again.stderr)
    digest, ref = a.stdout.strip(), f"127.0.0.1:{port}/one"
    man = json.loads(subprocess.run(["oras", "manifest", "fetch", "--plain-http", f"{ref}@{digest}"],
                                    check=True, capture_output=True, text=True).stdout)
    check("one uncompressed layer per file", len(man["layers"]) == len(FILES)
          and all(x["mediaType"].endswith("layer.v1.tar") for x in man["layers"]), man)

    subprocess.run(["docker", "pull", "-q", f"{ref}@{digest}"], check=True, capture_output=True)
    c = subprocess.run(["docker", "create", f"{ref}@{digest}", "x"], check=True, capture_output=True,
                       text=True).stdout.strip()
    subprocess.run(["docker", "cp", f"{c}:/", str(tmp / "out")], check=True, capture_output=True)
    subprocess.run(["docker", "rm", c], check=True, capture_output=True)
    subprocess.run(["docker", "rmi", f"{ref}@{digest}"], capture_output=True)
    check("a container runtime unpacks the files unchanged",
          all((tmp / "out" / n).read_bytes() == d for n, d in FILES.items()))

    (resolve / "config.json").write_bytes(b'{"model_type": "evil"}')
    r = run("build", "models/fake.yaml", f"127.0.0.1:{port}/three")
    check("a changed file fails the build",
          r.returncode != 0 and "config.json: content differs" in r.stderr, r.stderr)

    (tmp / "models/bad.yaml").write_text(
        text.replace("name: fake", "name: bad").replace("LICENSE", "modeling.py").replace(REV, "main"))
    r = run("check", "models/bad.yaml")
    check("Python and a branch name are refused", r.returncode != 0 and "file type refused" in r.stderr
          and "40-character commit" in r.stderr, r.stderr)
finally:
    subprocess.run(["docker", "stop", "-t", "1", cid], capture_output=True)
    srv.shutdown()
    shutil.rmtree(tmp, ignore_errors=True)

print("PASS" if not fails else f"{fails} failure(s)")
sys.exit(bool(fails))
```

- [ ] **Step 2: Run it and see it fail**

Run: `python3 scripts/ci/tests/test-weights-image.py`
Expected: `FAIL  lock writes a valid catalogue: … can't open file '…/scripts/models/weights_image.py'`, then a `FileNotFoundError`.

- [ ] **Step 3: Write the builder**

```python
#!/usr/bin/env python3
"""Build a model's weights image from its catalogue file (models/<name>.yaml).

  weights_image.py lock  <repository> <revision> <name>   write models/<name>.yaml from Hugging Face
  weights_image.py check <catalogue>...                   refuse an incomplete or unsafe catalogue
  weights_image.py tag   <catalogue>                      print the image tag
  weights_image.py build <catalogue> <registry/repo>      download, verify, push; print the digest

The image is an ordinary OCI image: one uncompressed layer per file, files at the root. Each file
is streamed to compute its layer's digest, then — unless that blob already exists in the registry —
streamed straight into the registry. Nothing is written to disk, because one file can be larger
than a CI runner's disk.
"""
import argparse, fnmatch, hashlib, http.client, json, os, re, subprocess, sys, tarfile, tempfile, time
import urllib.error, urllib.request

import yaml

HF = os.environ.get("HF_ENDPOINT", "https://huggingface.co")
CHUNK = 8 * 1024 * 1024
# No code and no pickle: safetensors, JSON, tokenizer data, chat templates and licence texts only.
ALLOWED = ["*.safetensors", "*.json", "*.jinja", "merges.txt", "vocab.txt", "tokenizer.model",
           "*.spm", "*.tiktoken"]
ALLOWED_CI = ["license*", "notice*"]
EPOCH = "1970-01-01T00:00:00Z"
LAYER = "application/vnd.oci.image.layer.v1.tar"
CONFIG = "application/vnd.oci.image.config.v1+json"
MANIFEST = "application/vnd.oci.image.manifest.v1+json"


def allowed(path):
    if "/" in path:
        return False
    low = path.lower()
    return (any(fnmatch.fnmatchcase(path, p) for p in ALLOWED)
            or any(fnmatch.fnmatchcase(low, p) for p in ALLOWED_CI))


def problems(cat, filename):
    """Everything wrong with a parsed catalogue, as readable lines."""
    out = []
    src, files = cat.get("source") or {}, cat.get("files") or []
    name = cat.get("name") or ""
    if name != os.path.basename(filename).removesuffix(".yaml"):
        out.append("name must match the file name")
    if not re.fullmatch(r"[a-z0-9][a-z0-9._-]*", str(name)):
        out.append("name must match ^[a-z0-9][a-z0-9._-]*$ (valid ECR/Artifact Registry repo name)")
    if not re.fullmatch(r"[\w.-]+/[\w.-]+", src.get("repository") or ""):
        out.append("source.repository must be <org>/<model>")
    if not re.fullmatch(r"[0-9a-f]{40}", str(src.get("revision") or "")):
        out.append("source.revision must be a 40-character commit, not a branch")
    if not isinstance(src.get("license"), str) or not src["license"].strip():
        out.append("source.license must be a non-empty string")
    paths = [f.get("path") or "" for f in files]
    if len(set(paths)) != len(paths):
        out.append("a path is listed twice")
    for f in files:
        p = f.get("path") or ""
        if not allowed(p):
            out.append(f"{p!r}: file type refused")
        if not re.fullmatch(r"[0-9a-f]{64}", str(f.get("sha256") or "")):
            out.append(f"{p!r}: sha256 missing or malformed")
        if not isinstance(f.get("size"), int) or f["size"] < 1:
            out.append(f"{p!r}: size missing")
    if "config.json" not in paths and "adapter_config.json" not in paths:
        out.append("config.json or adapter_config.json is missing")
    if not any(p.endswith(".safetensors") for p in paths):
        out.append("no safetensors file")
    return out


def load(filename):
    with open(filename, "rb") as fh:
        raw = fh.read()
    cat = yaml.safe_load(raw)
    bad = problems(cat, filename)
    if bad:
        sys.exit("\n".join(f"{filename}: {b}" for b in bad))
    return cat, hashlib.sha256(raw).hexdigest()


def tag(cat, cat_sha):
    # The catalogue hash is in the tag because tags are immutable: a changed file list at the same
    # revision is a new image.
    return f"r{cat['source']['revision'][:12]}-{cat_sha[:8]}"


def retry_io(fn, label, attempts=4):
    """Retry transient network/stream errors with exponential backoff (for 16.4 GB downloads)."""
    for attempt in range(1, attempts + 1):
        try:
            return fn()
        except (urllib.error.URLError, http.client.HTTPException, TimeoutError, OSError) as err:
            if attempt == attempts or (isinstance(err, urllib.error.HTTPError) and 400 <= err.code < 500 and err.code != 429):
                raise
            delay = 2 ** attempt
            print(f"{label}: retrying in {delay}s ({err})", file=sys.stderr)
            time.sleep(delay)


def get(url):
    def open_url():
        req = urllib.request.Request(url, headers={"User-Agent": "weights-image"})
        # Unredirected: Hugging Face redirects weights to a CDN, which must not see the token.
        if os.environ.get("HF_TOKEN"):
            req.add_unredirected_header("Authorization", f"Bearer {os.environ['HF_TOKEN']}")
        return urllib.request.urlopen(req, timeout=60)
    return retry_io(open_url, url)


def write_layer(entry, src, dst):
    """Stream one file into an uncompressed single-file tar. Returns the layer's sha256 and size."""
    info = tarfile.TarInfo(entry["path"])
    info.size, info.mode, info.mtime = entry["size"], 0o444, 0
    layer, content, total, read = hashlib.sha256(), hashlib.sha256(), 0, 0

    def emit(b):
        nonlocal total
        dst.write(b)
        layer.update(b)
        total += len(b)

    emit(info.tobuf(format=tarfile.PAX_FORMAT))
    while chunk := src.read(CHUNK):
        content.update(chunk)
        read += len(chunk)
        if read > entry["size"]:
            break
        emit(chunk)
    if read != entry["size"] or content.hexdigest() != entry["sha256"]:
        sys.exit(f"{entry['path']}: content differs from the catalogue "
                 f"({read} bytes, sha256 {content.hexdigest()})")
    emit(b"\0" * (-entry["size"] % 512 + 1024))
    return "sha256:" + layer.hexdigest(), total


def oras(*args, **kw):
    extra = ["--plain-http"] if os.environ.get("ORAS_PLAIN_HTTP") else []
    return subprocess.run(["oras", *args[:2], *extra, *args[2:]], check=True, text=True,
                          stdout=subprocess.PIPE, **kw).stdout


def blob_exists(repo, digest):
    plain = ["--plain-http"] if os.environ.get("ORAS_PLAIN_HTTP") else []
    return subprocess.run(
        ["oras", "blob", "fetch", *plain, "--descriptor", f"{repo}@{digest}"],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    ).returncode == 0


def push_layer(base, entry, repo, digest, size):
    plain = ["--plain-http"] if os.environ.get("ORAS_PLAIN_HTTP") else []
    push = subprocess.Popen(["oras", "blob", "push", *plain, "--media-type", LAYER, "--size", str(size),
                             f"{repo}@{digest}", "-"], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL)
    try:
        with get(base + entry["path"]) as resp:
            write_layer(entry, resp, push.stdin)
    except BrokenPipeError:
        pass
    except Exception:
        push.stdin.close()
        push.terminate()
        push.wait()
        raise
    push.stdin.close()
    if push.wait():
        raise OSError(f"{entry['path']}: oras blob push exited {push.returncode}")


def build(filename, repo):
    cat, cat_sha = load(filename)
    src, layers = cat["source"], []
    base = f"{HF}/{src['repository']}/resolve/{src['revision']}/"
    for entry in sorted(cat["files"], key=lambda f: f["path"]):
        print(f"{entry['path']} ({entry['size']} bytes)", file=sys.stderr)
        def digest_pass():
            with get(base + entry["path"]) as resp, open(os.devnull, "wb") as null:
                return write_layer(entry, resp, null)
        digest, size = retry_io(digest_pass, entry["path"])
        if blob_exists(repo, digest):
            print(f"{entry['path']}: blob {digest} already in registry, skipping push", file=sys.stderr)
        else:
            retry_io(lambda: push_layer(base, entry, repo, digest, size), f"push {entry['path']}")
        layers.append({"mediaType": LAYER, "digest": digest, "size": size})
    labels = {
        "org.opencontainers.image.source": f"https://huggingface.co/{src['repository']}",
        "org.opencontainers.image.revision": src["revision"],
        "org.opencontainers.image.licenses": src["license"],
        "io.ogenki.model.name": cat["name"],
        "io.ogenki.model.catalogue-sha256": cat_sha,
    }
    # Uncompressed layers, so a layer's digest is also its diff_id.
    config = json.dumps({
        "created": EPOCH, "architecture": "amd64", "os": "linux", "config": {"Labels": labels},
        "rootfs": {"type": "layers", "diff_ids": [x["digest"] for x in layers]},
    }, sort_keys=True).encode()
    cfg = "sha256:" + hashlib.sha256(config).hexdigest()
    with tempfile.NamedTemporaryFile() as tmp:
        tmp.write(config)
        tmp.flush()
        oras("blob", "push", "--media-type", CONFIG, "--size", str(len(config)), f"{repo}@{cfg}", tmp.name)
    manifest = json.dumps({
        "schemaVersion": 2, "mediaType": MANIFEST,
        "config": {"mediaType": CONFIG, "digest": cfg, "size": len(config)},
        "layers": layers, "annotations": labels,
    }, sort_keys=True).encode()
    with tempfile.NamedTemporaryFile() as tmp:
        tmp.write(manifest)
        tmp.flush()
        oras("manifest", "push", "--media-type", MANIFEST, f"{repo}:{tag(cat, cat_sha)}", tmp.name)
    print("sha256:" + hashlib.sha256(manifest).hexdigest())


def lock(repository, revision, name):
    if not re.fullmatch(r"[0-9a-f]{40}", revision):
        sys.exit("revision must be a 40-character commit")
    with get(f"{HF}/api/models/{repository}/revision/{revision}") as r:
        raw_lic = (json.load(r).get("cardData") or {}).get("license")
    if isinstance(raw_lic, list):
        license_ = " OR ".join(str(x) for x in raw_lic if x) or None
    else:
        license_ = str(raw_lic) if raw_lic else None
    with get(f"{HF}/api/models/{repository}/tree/{revision}") as r:
        tree = json.load(r)
    files = []
    for f in sorted(tree, key=lambda f: f["path"]):
        if f["type"] != "file":
            continue
        if not allowed(f["path"]):
            print(f"left out: {f['path']}", file=sys.stderr)
            continue
        sha = (f.get("lfs") or {}).get("oid")
        if not sha:  # small files carry a git hash only
            with get(f"{HF}/{repository}/resolve/{revision}/{f['path']}") as r:
                sha = hashlib.sha256(r.read()).hexdigest()
        files.append({"path": f["path"], "size": f["size"], "sha256": sha})
    cat = {"name": name, "source": {"repository": repository, "revision": revision,
                                    "license": license_}, "files": files}
    out = f"models/{name}.yaml"
    with open(out, "w") as fh:
        yaml.safe_dump(cat, fh, sort_keys=False)
    load(out)
    print(out)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("lock")
    for a in ("repository", "revision", "name"):
        p.add_argument(a)
    sub.add_parser("check").add_argument("catalogue", nargs="*")
    sub.add_parser("tag").add_argument("catalogue")
    p = sub.add_parser("build")
    p.add_argument("catalogue")
    p.add_argument("repo")
    a = ap.parse_args()
    if a.cmd == "lock":
        lock(a.repository, a.revision, a.name)
    elif a.cmd == "check":
        for c in a.catalogue:
            load(c)
    elif a.cmd == "tag":
        print(tag(*load(a.catalogue)))
    else:
        build(a.catalogue, a.repo)


if __name__ == "__main__":
    main()
```

- [ ] **Step 4: Make the composite carry the catalogue**

`task check` runs the suites in `.composite/`, which copies fixed directories only. In `scripts/ci/host-profile.sh`, add `models` to **both** lists: the `for d in clusters … scripts; do` loop and the `git ls-files -z -- clusters … scripts` line.

- [ ] **Step 5: Run the test**

Run: `python3 scripts/ci/tests/test-weights-image.py`
Expected: ten `ok` lines, then `PASS`. It takes about 6 seconds once the registry image is present.

- [ ] **Step 6: Write `models/README.md`**

```markdown
# Model catalogue

One file per model. CI builds, signs and publishes the image when a file changes on `main`.

Add a model:

1. Add its name to `models` in cloud-native-ref's `opentofu/aws/model-registry/variables.tfvars`; the owner applies.
2. Run `python3 scripts/models/weights_image.py lock <org/model> <40-character commit> <name>`.
3. Check the licence and the list of files left out, then open a PR.

After the merge, the workflow summary shows the digest a claim uses.
```

- [ ] **Step 7: Commit**

```bash
git add models scripts/models scripts/ci/tests/test-weights-image.py scripts/ci/host-profile.sh mise.toml
git commit -m "feat(llm): build model weights as a reproducible image"
```

---

### Task 3: Registries and CI identities (CNREF)

**Files:**
- Create: `opentofu/aws/model-registry/{backend,versions,variables,main,outputs}.tf`, `variables.tfvars`, `stack.tm.hcl`, `workflows.tm.hcl`, `tests/registry.tftest.hcl`
- Create: the same set under `opentofu/gcp/model-registry/`
- Modify: `.github/workflows/ci.yaml` (after the step "Test the AWS-GCP federation stack")

**Interfaces:**
- Produces: outputs `registry` and `push_role_arn` (AWS), `registry`, `workload_identity_provider` and `push_service_account` (GCP). Task 6 reads them as repository variables.
- Consumes: the account's existing GitHub OIDC provider, owned by `opentofu/aws/openbao/lineage`.

- [ ] **Step 1: Write both tests**

`opentofu/aws/model-registry/tests/registry.tftest.hcl`:

```hcl
# Offline: the provider is mocked. Run: tofu init -backend=false && tofu test
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{}" }
  }
  override_data {
    target = data.aws_caller_identity.this
    values = { account_id = "111122223333" }
  }
}

variables {
  models = ["example"]
}

run "one_workflow_pushes_to_one_prefix" {
  command = plan

  assert {
    condition     = aws_ecr_repository.model["example"].name == "xplane-models/example" && aws_ecr_repository.model["example"].image_tag_mutability == "IMMUTABLE"
    error_message = "the repository must be under the prefix, with immutable tags"
  }
  assert {
    condition = one([for c in data.aws_iam_policy_document.trust.statement[0].condition : c.values
    if endswith(c.variable, ":job_workflow_ref")]) == tolist(["Smana/ai-native-ref/.github/workflows/model-weights.yaml@refs/heads/main"])
    error_message = "the role must trust the model-weights workflow on main only"
  }
  assert {
    condition     = jsondecode(aws_ecr_lifecycle_policy.model["example"].policy).rules[0].selection.tagPatternList == ["r*"]
    error_message = "the lifecycle rule must not count signatures"
  }
  assert {
    condition     = output.registry == "111122223333.dkr.ecr.eu-west-3.amazonaws.com/xplane-models"
    error_message = "registry must be what the cluster variable model_registry holds"
  }
}
```

`opentofu/gcp/model-registry/tests/registry.tftest.hcl`:

```hcl
# Offline: the provider is mocked. Run: tofu init -backend=false && tofu test
mock_provider "google" {}

variables {
  project_id = "fixture-project"
}

run "one_workflow_writes_one_repository" {
  command = plan

  assert {
    condition     = google_artifact_registry_repository.models.docker_config[0].immutable_tags
    error_message = "tags must be immutable"
  }
  assert {
    condition     = strcontains(google_iam_workload_identity_pool_provider.github.attribute_condition, "Smana/ai-native-ref/.github/workflows/model-weights.yaml@refs/heads/main")
    error_message = "the pool must admit the model-weights workflow on main only"
  }
  assert {
    condition     = google_service_account_iam_member.wif.role == "roles/iam.workloadIdentityUser"
    error_message = "WIF must impersonate the dedicated push service account"
  }
  assert {
    condition     = google_artifact_registry_repository_iam_member.push.role == "roles/artifactregistry.writer"
    error_message = "CI writes; it never deletes"
  }
  assert {
    condition     = output.registry == "europe-west4-docker.pkg.dev/fixture-project/xplane-models"
    error_message = "registry must be what the cluster variable model_registry holds"
  }
}
```

- [ ] **Step 2: Run them and see them fail**

Run: `for c in aws gcp; do tofu -chdir=opentofu/$c/model-registry init -backend=false && tofu -chdir=opentofu/$c/model-registry test; done`
Expected: both fail with references to undeclared resources.

- [ ] **Step 3: Write the AWS stack**

`main.tf`:

```hcl
locals {
  registry = "${data.aws_caller_identity.this.account_id}.dkr.ecr.${var.region}.amazonaws.com/${var.prefix}"
  workflow = "${var.github_repository}/.github/workflows/model-weights.yaml@refs/heads/main"
}

data "aws_caller_identity" "this" {}

# Owned by opentofu/aws/openbao/lineage: an account can hold only one provider per issuer.
data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

resource "aws_ecr_repository" "model" {
  for_each = var.models

  name                 = "${var.prefix}/${each.key}"
  image_tag_mutability = "IMMUTABLE"
  encryption_configuration {
    encryption_type = "AES256"
  }
  lifecycle {
    prevent_destroy = true
  }
}

# Image tags start with `r`. Signatures are untagged referrers, or tagged `sha256-…`: neither
# counts towards the five.
resource "aws_ecr_lifecycle_policy" "model" {
  for_each = aws_ecr_repository.model

  repository = each.value.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the last 5 weights images"
      selection = {
        tagStatus      = "tagged"
        tagPatternList = ["r*"]
        countType      = "imageCountMoreThan"
        countNumber    = 5
      }
      action = { type = "expire" }
    }]
  })
}

data "aws_iam_policy_document" "trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_repository}:ref:refs/heads/main"]
    }
    # `sub` names the branch only: without this, any workflow on main could push.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:job_workflow_ref"
      values   = [local.workflow]
    }
  }
}

data "aws_iam_policy_document" "push" {
  statement {
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    actions = [
      "ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload", "ecr:UploadLayerPart", "ecr:CompleteLayerUpload", "ecr:PutImage",
    ]
    resources = ["arn:aws:ecr:${var.region}:${data.aws_caller_identity.this.account_id}:repository/${var.prefix}/*"]
  }
}

resource "aws_iam_role" "push" {
  name                 = "xplane-model-weights-push"
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  max_session_duration = 7200
}

resource "aws_iam_role_policy" "push" {
  name   = "push"
  role   = aws_iam_role.push.id
  policy = data.aws_iam_policy_document.push.json
}
```

`variables.tf`:

```hcl
variable "region" {
  type    = string
  default = "eu-west-3"
}

variable "prefix" {
  description = "ECR repository prefix; the last part of the cluster variable model_registry"
  type        = string
  default     = "xplane-models"
}

variable "models" {
  description = "One repository per catalogue file in ai-native-ref's models/ (ECR creates none on push)"
  type        = set(string)
}

variable "github_repository" {
  type    = string
  default = "Smana/ai-native-ref"
}

variable "tags" {
  type    = map(string)
  default = { project = "cloud-native-ref", owner = "Smana" }
}
```

`versions.tf`:

```hcl
terraform {
  required_version = ">= 1.8"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = var.tags
  }
}
```

`outputs.tf`:

```hcl
output "registry" {
  description = "Equals the cluster variable model_registry on aws-0; ai-native-ref's repository variable AWS_MODEL_REGISTRY"
  value       = local.registry
}

output "push_role_arn" {
  description = "ai-native-ref's repository variable AWS_MODEL_PUSH_ROLE_ARN"
  value       = aws_iam_role.push.arn
}
```

`variables.tfvars` (spec 4 adds the chosen model): `models = []`

`backend.tf`:

```hcl
terraform {
  backend "s3" {
    bucket       = "demo-smana-remote-backend"
    key          = "cloud-native-ref/model-registry/opentofu.tfstate"
    region       = "eu-west-3"
    encrypt      = true
    use_lockfile = true
  }
}
```

- [ ] **Step 4: Write the GCP stack**

`main.tf`:

```hcl
locals {
  registry = "${var.location}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.models.repository_id}"
  workflow = "${var.github_repository}/.github/workflows/model-weights.yaml@refs/heads/main"
}

resource "google_project_service" "artifactregistry" {
  project            = var.project_id
  service            = "artifactregistry.googleapis.com"
  disable_on_destroy = false
}

resource "google_artifact_registry_repository" "models" {
  project       = var.project_id
  location      = var.location
  repository_id = "xplane-models"
  description   = "Signed model weights images, copied from ECR by ai-native-ref's CI"
  format        = "DOCKER"
  labels        = var.labels

  docker_config {
    immutable_tags = true
  }

  lifecycle {
    prevent_destroy = true
  }
  depends_on = [google_project_service.artifactregistry]
}

# Its own pool: opentofu/gcp/openbao/lineage's pool admits cloud-native-ref only.
resource "google_iam_workload_identity_pool" "github" {
  project                   = var.project_id
  workload_identity_pool_id = "github-model-weights"
  display_name              = "GitHub model weights"
  description               = "Federates ${local.workflow}"
}

resource "google_iam_workload_identity_pool_provider" "github" {
  project                            = var.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github"
  display_name                       = "GitHub"

  attribute_mapping   = { "google.subject" = "assertion.sub" }
  attribute_condition = "assertion.job_workflow_ref == \"${local.workflow}\" && assertion.ref == \"refs/heads/main\""

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

# Dedicated SA impersonated via WIF so CI mints a standard OAuth2 access_token
# (Direct WIF STS tokens hit 403 / short TTLs during 16.4 GB copies).
resource "google_service_account" "push" {
  project      = var.project_id
  account_id   = "xplane-model-weights-push"
  display_name = "Model weights CI pusher"
}

resource "google_service_account_iam_member" "wif" {
  service_account_id = google_service_account.push.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principal://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/subject/repo:${var.github_repository}:ref:refs/heads/main"
}

# On this repository, not the project. Writer cannot delete.
resource "google_artifact_registry_repository_iam_member" "push" {
  project    = var.project_id
  location   = google_artifact_registry_repository.models.location
  repository = google_artifact_registry_repository.models.name
  role       = "roles/artifactregistry.writer"
  member     = "serviceAccount:${google_service_account.push.email}"
}
```

`variables.tf`:

```hcl
variable "project_id" {
  type = string
}

variable "location" {
  type    = string
  default = "europe-west4"
}

variable "github_repository" {
  type    = string
  default = "Smana/ai-native-ref"
}

variable "labels" {
  type    = map(string)
  default = { project = "cloud-native-ref", owner = "smana" }
}
```

`versions.tf`:

```hcl
terraform {
  required_version = ">= 1.8"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.0"
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.location
}
```

`outputs.tf`:

```hcl
output "registry" {
  description = "Equals the cluster variable model_registry on gcp-0; ai-native-ref's repository variable GCP_MODEL_REGISTRY"
  value       = local.registry
}

output "workload_identity_provider" {
  description = "ai-native-ref's repository variable GCP_MODEL_WIF_PROVIDER"
  value       = google_iam_workload_identity_pool_provider.github.name
}

output "push_service_account" {
  description = "ai-native-ref's repository variable GCP_MODEL_PUSH_SA"
  value       = google_service_account.push.email
}
```

`variables.tfvars`: `project_id = "ogenki-435905"`

`backend.tf`:

```hcl
terraform {
  backend "gcs" {
    bucket = "ogenki-cloud-native-ref-tfstate"
    prefix = "cloud-native-ref/gcp/model-registry"
  }
}
```

- [ ] **Step 5: Register the stacks and keep them through a teardown**

`opentofu/aws/model-registry/stack.tm.hcl`:

```hcl
stack {
  name        = "Model registry"
  description = "ECR repositories for signed model weights, and the CI role that pushes them. Persistent -- never destroyed by the default destroy script"
  id          = "1ae7030e-9b3c-47c8-9821-3261fc84bdac"
  # The GitHub OIDC provider this stack reads is created there.
  after = ["/opentofu/aws/openbao/lineage"]
  tags  = ["aws", "model-registry", "persistent"]
}
```

`opentofu/gcp/model-registry/stack.tm.hcl`:

```hcl
stack {
  name        = "GCP model registry"
  description = "Artifact Registry repository for signed model weights, and the CI identity that writes it. Persistent -- never destroyed by the default destroy script"
  id          = "a9190e74-4f8a-48af-825f-8b3bb1cc68e8"
  tags        = ["gcp", "model-registry", "persistent", "opt-in"]
}
```

`workflows.tm.hcl`, identical in both:

```hcl
script "destroy" {
  name        = "Model registry destroy (never)"
  description = "Registries outlive clusters; their repositories also carry prevent_destroy"
  job {
    commands = [["bash", "-c", "echo '[skip] ${terramate.stack.path.relative}: model registries outlive clusters'"]]
  }
}
```

For GCP, also copy all six opt-in scripts (`deploy`, `preview`, `drift detect`, `drift reconcile`, `init`, and `opentofu render`) from `opentofu/gcp/openbao/lineage/workflows.tm.hcl`: they carry the `opt-in` cloud gate.

- [ ] **Step 6: Run the tests**

Run the Step 2 command. Expected: `Success! 1 passed, 0 failed.` twice.
Then: `trivy config --exit-code=1 opentofu/aws/model-registry && trivy config --exit-code=1 opentofu/gcp/model-registry && terramate list | grep model-registry`
Expected: exit 0 and two stacks. In `opentofu/aws/model-registry/.trivyignore.yaml`, suppress `AVD-AWS-0033` (customer-managed KMS key — the content is public model weights) and, if `image_scanning_configuration` is omitted, `AVD-AWS-0030` (scan on push — the image holds static weight tensors with no OS packages or executables).

- [ ] **Step 7: Run them in CI**, in `.github/workflows/ci.yaml`:

```yaml
      # Mocked providers: neither cloud is called.
      - name: Test the model registry stacks
        run: |
          for cloud in aws gcp; do
            tofu -chdir=opentofu/$cloud/model-registry init -backend=false -input=false
            tofu -chdir=opentofu/$cloud/model-registry test
          done
```

- [ ] **Step 8: Commit**

```bash
git add opentofu/aws/model-registry opentofu/gcp/model-registry .github/workflows/ci.yaml
git commit -m "feat(opentofu): own the model weights registries and their CI identities"
```

- [ ] **Step 9: OWNER. After the merge, apply and publish the outputs to ANR**

```bash
for c in aws gcp; do (cd opentofu/$c/model-registry && tofu init && tofu apply -var-file=variables.tfvars); done
out() { tofu -chdir=opentofu/$1/model-registry output -raw "$2"; }
gh variable set AWS_MODEL_REGISTRY      -R Smana/ai-native-ref -b "$(out aws registry)"
gh variable set AWS_MODEL_PUSH_ROLE_ARN -R Smana/ai-native-ref -b "$(out aws push_role_arn)"
gh variable set GCP_MODEL_REGISTRY      -R Smana/ai-native-ref -b "$(out gcp registry)"
gh variable set GCP_MODEL_WIF_PROVIDER  -R Smana/ai-native-ref -b "$(out gcp workload_identity_provider)"
gh variable set GCP_MODEL_PUSH_SA       -R Smana/ai-native-ref -b "$(out gcp push_service_account)"
```

---

### Task 4: Read access for nodes and Kyverno (CNREF)

EKS nodes need nothing: the Karpenter module attaches `AmazonEC2ContainerRegistryReadOnly` to the node role. GKE nodes have no Artifact Registry role today.

**Files:**
- Create: `opentofu/gcp/gke/init/registry.tf`, `security/base/epis/kyverno.yaml`
- Modify: `opentofu/gcp/gke/init/stack.tm.hcl` (`after`), `infrastructure/gcp-0/computeclass/gpu-l4.yaml`, `security/base/epis/kustomization.yaml`, `clusters/aws-0/security/eks-pod-identities.yaml`

- [ ] **Step 1: Write `opentofu/gcp/gke/init/registry.tf`**

```hcl
# Who reads the weights images (opentofu/gcp/model-registry, applied before this stack): the nodes,
# to pull, and Kyverno, to check signatures. On that repository, never on the project.
locals {
  model_registry_readers = {
    nodes = "serviceAccount:${module.gke.service_account}"
    # `projects/` takes the NUMBER, `workloadIdentityPools/` the ID (see iam.tf).
    kyverno = join("", [
      "principal://iam.googleapis.com/projects/${data.google_project.this.number}",
      "/locations/global/workloadIdentityPools/${var.project_id}.svc.id.goog",
      "/subject/ns/security/sa/kyverno-admission-controller",
    ])
  }
}

resource "google_artifact_registry_repository_iam_member" "model_registry_read" {
  for_each = local.model_registry_readers

  project    = var.project_id
  location   = "europe-west4"
  repository = "xplane-models"
  role       = "roles/artifactregistry.reader"
  member     = each.value

  depends_on = [module.gke]
}
```

- [ ] **Step 2: Order the stacks and size the GKE GPU boot disk.**
  - Add `"/opentofu/gcp/model-registry",` to `after` in `opentofu/gcp/gke/init/stack.tm.hcl`: the binding needs the repository to exist.
  - In `infrastructure/gcp-0/computeclass/gpu-l4.yaml`, add `spec.priorities[].storage.bootDiskSize: 120` under `spec.priorities[0].storage` (the default 50 GB boot disk risks hitting kubelet's 85% `DiskPressure` threshold once vLLM and a 16.4 GB weights image are unpacked).

- [ ] **Step 3: Write `security/base/epis/kyverno.yaml`**, add `- kyverno.yaml` after `harbor.yaml` in `security/base/epis/kustomization.yaml`, and add `xplane-kyverno` (`namespace: security`) to the explicit `healthChecks:` list in `clusters/aws-0/security/eks-pod-identities.yaml` to prevent fresh-cluster rebuild races.

```yaml
# Kyverno reads the signatures of model weights images (ai-native-ref's llm-signed-weights policy).
apiVersion: cloud.ogenki.io/v1alpha1
kind: EPI
metadata:
  name: xplane-kyverno
  namespace: security
spec:
  clusters:
    - name: "aws-0"
      region: "eu-west-3"
  serviceAccount:
    name: kyverno-admission-controller
    namespace: security
  policyDocument: |
    {
      "Version": "2012-10-17",
      "Statement": [
        {
          "Effect": "Allow",
          "Action": ["ecr:GetAuthorizationToken"],
          "Resource": "*"
        },
        {
          "Effect": "Allow",
          "Action": ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"],
          "Resource": "arn:aws:ecr:${region}:${aws_account_id}:repository/xplane-models/*"
        }
      ]
    }
```

`ecr:BatchGetImage` also covers the referrers API, where cosign 3 stores signatures.

- [ ] **Step 4: Validate**

Run: `tofu -chdir=opentofu/gcp/gke/init init -backend=false && tofu -chdir=opentofu/gcp/gke/init validate && ./scripts/ci/validate-manifests.sh`
Expected: `Success! The configuration is valid.`, then the script's normal success output.

- [ ] **Step 5: Commit**

```bash
git add opentofu/gcp/gke/init infrastructure/gcp-0/computeclass/gpu-l4.yaml security/base/epis clusters/aws-0/security/eks-pod-identities.yaml
git commit -m "feat(security): let nodes and Kyverno read the model registry"
```

On a running cluster, a Kyverno pod older than its Pod Identity association has no credentials. The owner restarts it once: `kubectl -n security rollout restart deploy/kyverno-admission-controller`.

---

### Task 5: The `model_registry` variable (CNREF, then ANR)

An undefined Flux variable becomes an empty string without an error, so the gates must know the key before a manifest uses it.

**Files:**
- Modify (CNREF): `opentofu/aws/eks/configure/kubernetes.tf`, `opentofu/gcp/gke/configure/kubernetes.tf`, `scripts/ci/flux-schema/ai-boundary.yaml`, `scripts/ci/flux-schema/render-bundle.py`
- Modify (ANR): `HOST_REF`, `HOST-CONTRACT.md`

**Interfaces:**
- Produces: `${model_registry}`, without a trailing slash. A claim writes `${model_registry}/<name>@sha256:<digest>`.

- [ ] **Step 1: Publish it on both clusters**, in the vars ConfigMap `data`

`opentofu/aws/eks/configure/kubernetes.tf`, after `gcp_vertex_wif_audience`:

```hcl
      # Signed model weights (opentofu/aws/model-registry's `registry` output; contract H3).
      model_registry = "${data.aws_caller_identity.this.account_id}.dkr.ecr.${var.region}.amazonaws.com/xplane-models"
```

`opentofu/gcp/gke/configure/kubernetes.tf`, after `gcp_vertex_predict_role`:

```hcl
      # Signed model weights (opentofu/gcp/model-registry's `registry` output; contract H3).
      model_registry = "europe-west4-docker.pkg.dev/${var.project_id}/xplane-models"
```

- [ ] **Step 2: Teach the gates.** In `ai-boundary.yaml`, append to `substitution_keys`:

```yaml
  # Contract version 11: the registry prefix of signed model weights.
  - model_registry
```

and add `llm-policies` to the `^security/` pattern of `ai_paths`:

```yaml
  - '^security/[^/]+/(agent-policies|agent-secrets|octo-sts|merge-gate-secrets|epis-llm|llm-models-preload|llm-policies)/'
```

In `render-bundle.py`, after `"gcp_vertex_wif_audience"`:

```python
    # Both clusters: signed model weights (ai-native-ref). AWS value.
    "model_registry": "123456789012.dkr.ecr.eu-west-3.amazonaws.com/xplane-models",
```

- [ ] **Step 3: Validate and commit (CNREF)**

Run: `./scripts/ci/validate-manifests.sh && tofu fmt -check -recursive opentofu`
Expected: success, no file listed.

```bash
git add opentofu scripts/ci/flux-schema
git commit -m "feat(flux): publish the model registry to the AI platform"
```

- [ ] **Step 4: After that merge, bump the contract (ANR)**

`git -C ~/Sources/cloud-native-ref fetch -q origin && git -C ~/Sources/cloud-native-ref rev-parse origin/main > HOST_REF`

In `HOST-CONTRACT.md`: bump line 3 to `**Contract version 11**` (or `12` if Plan 3 merges first), add this row at the top of the history table:

```markdown
| 11 | **Contract version 11** (signed model weights, 2026-12-25). H3 adds `model_registry` on both clouds; H5 Workload identity: Kyverno's admission controller and the nodes read that registry. |
```

and this row to the H3 table:

```markdown
| `model_registry` | Registry prefix of signed model weights images, for claims and the `llm` admission policy |
```

- [ ] **Step 5: Run `task check`, then commit**

```bash
git add HOST_REF HOST-CONTRACT.md
git commit -m "docs(contract): version 11, the model registry"
```

---

### Task 6: The publishing workflow (ANR)

**Files:**
- Create: `.github/workflows/model-weights.yaml`

**Interfaces:**
- Consumes: `weights_image.py tag|build` (Task 2); repository variables `AWS_MODEL_REGISTRY`, `AWS_MODEL_PUSH_ROLE_ARN`, `GCP_MODEL_REGISTRY`, `GCP_MODEL_WIF_PROVIDER`, `GCP_MODEL_PUSH_SA` (Task 3).
- Produces: `<registry>/<name>@sha256:…`, the same digest on both clouds, signed. The digest is in the job summary.

- [ ] **Step 1: Write the workflow**

```yaml
# The only place that talks to Hugging Face. Builds, signs and publishes each changed catalogue file.
name: Model weights

on:
  push:
    branches: [main]
    paths: ['models/*.yaml']
  workflow_dispatch:
    inputs:
      model:
        description: Catalogue name, without .yaml
        required: true

permissions: {}

jobs:
  changed:
    runs-on: ubuntu-latest
    timeout-minutes: 5
    permissions:
      contents: read
    outputs:
      models: ${{ steps.list.outputs.models }}
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7
        with:
          persist-credentials: false
          fetch-depth: 0
      - id: list
        env:
          MODEL: ${{ inputs.model }}
          BEFORE: ${{ github.event.before }}
        run: |
          if [ -n "$MODEL" ]; then
            printf '%s\n' "$MODEL"
          else
            git diff --name-only --diff-filter=AM "$BEFORE" HEAD -- 'models/*.yaml' | xargs -r -n1 basename -s .yaml
          fi | jq -Rnc '"models=" + ([inputs | select(length > 0)] | tojson)' -r >> "$GITHUB_OUTPUT"

  publish:
    needs: changed
    if: needs.changed.outputs.models != '[]'
    runs-on: ubuntu-latest
    timeout-minutes: 110
    strategy:
      fail-fast: false
      matrix:
        model: ${{ fromJSON(needs.changed.outputs.models) }}
    concurrency: model-weights-${{ matrix.model }}
    permissions:
      contents: read
      id-token: write # AWS, Google Cloud and the keyless signature
    env:
      MODEL: ${{ matrix.model }}
      AWS_REPO: ${{ vars.AWS_MODEL_REGISTRY }}/${{ matrix.model }}
      GCP_REPO: ${{ vars.GCP_MODEL_REGISTRY }}/${{ matrix.model }}
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7
        with:
          persist-credentials: false
      - uses: jdx/mise-action@08ae2a091c038e1e05ec6f5115dc5c69d5a2a6b8 # v5
        with:
          install_args: oras
      - uses: sigstore/cosign-installer@6f9f17788090df1f26f669e9d70d6ae9567deba6 # v4.1.2
      - run: python3 -m pip install --quiet --disable-pip-version-check pyyaml
      - uses: aws-actions/configure-aws-credentials@e1253824e5c10ff9df46874f81ed3ec929e19cfd # v6
        with:
          role-to-assume: ${{ vars.AWS_MODEL_PUSH_ROLE_ARN }}
          aws-region: eu-west-3
          role-duration-seconds: 7200
      - name: Log in to ECR
        run: aws ecr get-login-password | oras login --username AWS --password-stdin "${AWS_REPO%%/*}"

      - name: Build and push to ECR
        id: build
        env:
          HF_TOKEN: ${{ secrets.HF_TOKEN }} # empty unless a model is gated
        run: |
          file="models/$MODEL.yaml"
          tag=$(python3 scripts/models/weights_image.py tag "$file")
          # Tags are immutable: a rerun signs and copies what the first run pushed.
          digest=$(oras resolve "$AWS_REPO:$tag" 2>/dev/null) ||
            digest=$(python3 scripts/models/weights_image.py build "$file" "$AWS_REPO")
          printf 'tag=%s\ndigest=%s\n' "$tag" "$digest" >> "$GITHUB_OUTPUT"

      # After the build: SA impersonation mints an OAuth2 access token (avoids Direct WIF STS 403s
      # and short-TTL expiration during 16.4 GB copies).
      - id: gcp
        uses: google-github-actions/auth@7c6bc770dae815cd3e89ee6cdf493a5fab2cc093 # v3
        with:
          workload_identity_provider: ${{ vars.GCP_MODEL_WIF_PROVIDER }}
          service_account: ${{ vars.GCP_MODEL_PUSH_SA }}
          token_format: 'access_token'
      - name: Copy, sign and verify in both registries
        env:
          TAG: ${{ steps.build.outputs.tag }}
          DIGEST: ${{ steps.build.outputs.digest }}
          GCP_TOKEN: ${{ steps.gcp.outputs.access_token }}
        run: |
          oras login --username oauth2accesstoken --password-stdin "${GCP_REPO%%/*}" <<< "$GCP_TOKEN"
          [ "$(oras resolve "$GCP_REPO:$TAG" 2>/dev/null)" = "$DIGEST" ] ||
            oras cp "$AWS_REPO@$DIGEST" "$GCP_REPO:$TAG"
          [ "$(oras resolve "$GCP_REPO:$TAG")" = "$DIGEST" ]
          # Signed in each registry: cosign 2 and 3 store signatures differently, and a copy can lose them.
          for repo in "$AWS_REPO" "$GCP_REPO"; do
            cosign sign --yes "$repo@$DIGEST"
            cosign verify "$repo@$DIGEST" \
              --certificate-oidc-issuer https://token.actions.githubusercontent.com \
              --certificate-identity "https://github.com/$GITHUB_WORKFLOW_REF" > /dev/null
          done
          echo "$MODEL@$DIGEST" >> "$GITHUB_STEP_SUMMARY"
```

- [ ] **Step 2: Lint it**

Run: `docker run --rm -v "$PWD:/r:ro" -w /r rhysd/actionlint:latest -color=false .github/workflows/model-weights.yaml`
Expected: no output, exit 0.

- [ ] **Step 3: Commit**

```bash
git add .github/workflows/model-weights.yaml
git commit -m "ci(llm): publish signed model weights to both registries"
```

- [ ] **Step 4: Prove it on the first real model (SC1, SC3).** The model is spec 4's choice.

After its name is in `opentofu/aws/model-registry/variables.tfvars` and the owner has applied:

```bash
python3 scripts/models/weights_image.py lock <repository> <revision> <name>
git add models && git commit -m "feat(llm): add <name> to the model catalogue"
```

`<revision>` comes from `curl -s https://huggingface.co/api/models/<repository> | jq -r .sha`. Once merged, with read access to both registries:

```bash
gh run list -R Smana/ai-native-ref -w model-weights.yaml -L 1
AWS_REG=$(gh variable get AWS_MODEL_REGISTRY -R Smana/ai-native-ref)
GCP_REG=$(gh variable get GCP_MODEL_REGISTRY -R Smana/ai-native-ref)
tag=$(python3 scripts/models/weights_image.py tag models/<name>.yaml)
oras resolve "$AWS_REG/<name>:$tag"; oras resolve "$GCP_REG/<name>:$tag"
```

Expected: the run is `success` and both digests are equal. Also confirm that a dispatch from another branch fails at the AWS step: `gh workflow run model-weights.yaml --ref <branch> -f model=<name>`.

---

### Task 7: Admission (ANR)

**Blocked until CNREF runs Kyverno 1.20.1 or later.** On 2026-12-25 only `v1.20.1-rc.2` exists. The host PR moves two pins together: `flux/sources/gitrepo-kyverno.yaml` (`tag: v1.20.1`) and the chart version in `security/base/kyverno/helmrelease-controller.yaml` whose `appVersion` is `v1.20.1` (`helm show chart kyverno --repo https://kyverno.github.io/kyverno --version <v> | grep appVersion`). Then bump `HOST_REF` here.

**Files:**
- Create: `security/base/llm-policies/{kustomization,imagevalidatingpolicy}.yaml`, `clusters/aws-0-llm-platform/security-llm-policies.yaml`, `clusters/gcp-0-llm-platform/security-llm-policies.yaml`
- Modify: `clusters/{aws,gcp}-0-llm-platform/kustomization.yaml`, and `apps-llm.yaml` in both
- Test: `scripts/ci/tests/test-llm-image-policy.sh`

- [ ] **Step 1: Write the failing test.** It uses public images: this repository's own release is signed by another workflow, and `busybox` is unsigned.

```bash
#!/usr/bin/env bash
# requires: docker python3
# The admission policy on weights images, run by the Kyverno version the host pins (the composite's
# flux/sources/gitrepo-kyverno.yaml), against two public images: this repository's own release
# (signed by release.yaml) and busybox (not signed). 1.20.0 cannot read image volumes: it fails here.
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
docker info >/dev/null 2>&1 || { echo "no Docker daemon"; exit 77; }
version=$(python3 -c 'import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))["spec"]["ref"]["tag"])' \
  "$root/flux/sources/gitrepo-kyverno.yaml")
policy=$root/security/base/llm-policies/imagevalidatingpolicy.yaml
signed=ghcr.io/smana/ai-native-ref@sha256:a19609e960c938c1fd6a7b4b9b7870d72e27306f73b9925c896f8c9bf0878639
unsigned=docker.io/library/busybox@sha256:5b0da975d434fb4475a57a353c505122dffbe8b066b7414a3a4391e20bc41028
ours='model-weights.yaml@refs/heads/main'
work=$(mktemp -d); chmod 755 "$work"
fails=0

cat >"$work/values.yaml" <<'YAML'
apiVersion: cli.kyverno.io/v1alpha1
kind: Values
metadata: {name: values}
namespaceSelector:
  - name: llm
    labels: {kubernetes.io/metadata.name: llm}
YAML

# expect <what> <pass|fail> <registry> <signing workflow@ref> <image volume or "">
expect() {
  sed -e "s#\${model_registry}#$3#" -e "s#$ours#$4#" "$policy" >"$work/policy.yaml"
  {
    printf 'apiVersion: v1\nkind: Pod\nmetadata: {name: p, namespace: llm}\nspec:\n'
    printf '  containers: [{name: c, image: "vllm/vllm-openai:v0.35.0"}]\n'
    [ -z "$5" ] || printf '  volumes: [{name: w, image: {reference: "%s"}}]\n' "$5"
  } >"$work/pod.yaml"
  chmod 644 "$work"/*.yaml
  out=$(docker run --rm -v "$work:/w:ro" "ghcr.io/kyverno/kyverno-cli:$version" \
    apply /w/policy.yaml --resource /w/pod.yaml -f /w/values.yaml --registry 2>&1) || true
  if grep -q "^$2: 1\|[ ,]$2: 1," <<<"$out" && grep -q 'error: 0' <<<"$out"; then
    echo "ok    $1"
  else
    echo "FAIL  $1 (Kyverno $version): $(tail -1 <<<"$out")"; fails=$((fails + 1))
  fi
}

release=release.yaml@refs/tags/v4.1.53
expect "signed by the expected workflow: admitted" pass ghcr.io/smana "$release" "$signed"
expect "no image volume: admitted" pass ghcr.io/smana "$ours" ""
expect "signed by another workflow: refused" fail ghcr.io/smana "$ours" "$signed"
expect "unsigned: refused" fail docker.io/library "$ours" "$unsigned"
expect "another registry: refused" fail ghcr.io/smana "$release" "$unsigned"
expect "a tag instead of a digest: refused" fail ghcr.io/smana "$release" "${signed%@*}:v4.1.53"
[ "$fails" -eq 0 ] && echo PASS
exit $((fails > 0))
```

- [ ] **Step 2: Run it and see it fail**

Run: `task host-profile && (cd .composite && bash scripts/ci/tests/test-llm-image-policy.sh)`
Expected: `sed: can't read …/imagevalidatingpolicy.yaml` and exit 2.

- [ ] **Step 3: Write the policy**

`security/base/llm-policies/imagevalidatingpolicy.yaml`:

```yaml
apiVersion: policies.kyverno.io/v1
kind: ImageValidatingPolicy
metadata:
  name: llm-signed-weights
spec:
  validationActions: [Deny]
  failurePolicy: Fail
  evaluation:
    background:
      enabled: false
  webhookConfiguration:
    timeoutSeconds: 30
  matchConstraints:
    namespaceSelector:
      matchLabels:
        kubernetes.io/metadata.name: llm
    resourceRules:
      - apiGroups: [""]
        apiVersions: [v1]
        operations: [CREATE, UPDATE]
        resources: [pods]
  matchImageReferences:
    - glob: "*"
  credentials:
    providers: [amazon, google]
  validationConfigurations:
    required: false
    mutateDigest: false
    verifyDigest: false
  attestors:
    - name: weights
      cosign:
        keyless:
          identities:
            - issuer: https://token.actions.githubusercontent.com
              subject: https://github.com/Smana/ai-native-ref/.github/workflows/model-weights.yaml@refs/heads/main
        ctlog:
          url: https://rekor.sigstore.dev
  validations:
    # Single short-circuiting expression: pods with no image volumes pass via .orValue([]), and
    # untrusted registries or tag refs fail before verifyImageSignatures is called (prevents SSRF).
    - expression: >-
        images.?imageVolumes.orValue([]).all(i,
          i.startsWith('${model_registry}/')
          && i.contains('@sha256:')
          && verifyImageSignatures(i, [attestors.weights]) > 0)
      message: "image volumes in llm must come from the model registry by digest and be signed by ai-native-ref's model-weights workflow on main"
```

Verification notes for this policy:
- Test `credentials.providers: [amazon, google]` on each single-cloud cluster (if the absent cloud's metadata provider causes an error, split `providers` per cloud with a Kustomize patch).
- Confirm Kyverno 1.20.1 verifies cosign v3's bundle/referrer signature format end-to-end against both registries.
- Confirm `flux schema validate` (run by `task check`) recognizes `ImageValidatingPolicy` under `policies.kyverno.io/v1`.

`security/base/llm-policies/kustomization.yaml`:

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

resources:
  - imagevalidatingpolicy.yaml
```

- [ ] **Step 4: Wire it on both clusters.** `clusters/aws-0-llm-platform/security-llm-policies.yaml`; the GCP file differs only by `gke-gcp-0-vars`:

```yaml
---
# Before the claims: apps-llm depends on it, so no weights pod is admitted unchecked.
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: llm-platform-policies
  namespace: flux-system
spec:
  prune: true
  interval: 5m0s
  timeout: 2m0s
  path: ./security/base/llm-policies
  sourceRef:
    kind: OCIRepository
    name: ai-native-ref
  postBuild:
    substituteFrom:
      - kind: ConfigMap
        name: eks-aws-0-vars
  dependsOn:
    - name: security
```

Add `- security-llm-policies.yaml` to each `kustomization.yaml`, and `- name: llm-platform-policies` to `dependsOn` in each `apps-llm.yaml`.

- [ ] **Step 5: Run the test**

Run the Step 2 command. Expected: six `ok` lines, then `PASS`. With the host still on 1.20.0 all six print `FAIL … error: 1`: stop and wait for the host.

- [ ] **Step 6: Run `task check`, then commit**

```bash
git add security/base/llm-policies clusters scripts/ci/tests/test-llm-image-policy.sh
git commit -m "feat(security): admit only signed weights images in llm"
```

- [ ] **Step 7: Prove it on the cluster (SC4)**, in the demo session of spec 4

```bash
ref=$(kubectl -n flux-system get cm eks-aws-0-vars -o jsonpath='{.data.model_registry}')/<name>@sha256:$(printf '0%.0s' {1..64})
kubectl -n llm run unsigned --image=busybox:1.37 --dry-run=server --overrides='{"spec":{"volumes":[{"name":"w","image":{"reference":"'"$ref"'"}}]}}'
```

Expected: `denied the request` naming `llm-signed-weights`. A message about credentials instead of a missing image means that Task 4's identity is not in use. The signed model's own pod must start: that is the positive case.

---

### Task 8: Remove the old path from Git (ANR, then CNREF)

**Precondition:** the claims use `spec.model.image` (specs 1b and 4), and no pod mounts the old volume. Otherwise this breaks serving.

**Files (ANR):**
- Delete: `apps/aws-0/llm/{models-pvc,s3-bucket}.yaml`, `apps/gcp-0/llm/{models-pv,gcs-bucket}.yaml`, `apps/base/ai/llm/{hf-token-externalsecret,preload-serviceaccount}.yaml`, `security/base/epis-llm/`, `security/gcp-0/llm-models-preload/`, `clusters/aws-0-llm-platform/security-llm-epi.yaml`, `clusters/gcp-0-llm-platform/security-llm-workloadidentity.yaml`
- Modify: `apps/{aws-0/llm,gcp-0/llm,base/ai/llm}/kustomization.yaml`, `clusters/*-llm-platform/{kustomization,apps-llm}.yaml`, both `README.md`, `HOST-CONTRACT.md`
- Test: `scripts/ci/tests/test-no-weights-download.sh`

- [ ] **Step 1: Write the failing test (SC5)**

```bash
#!/usr/bin/env bash
# The cluster downloads no weights: no Hugging Face host or token, no writable weights volume.
set -euo pipefail
cd "$(dirname "$0")/../../.."
if git grep -nIiE 'huggingface|hf[-_]token|s3files|gcsfuse|llm-models' -- \
  apps/aws-0/llm apps/gcp-0/llm apps/base/ai apps/llm clusters/*-llm-platform security/base/epis-llm security/gcp-0; then
  echo "FAIL  the old weights path is still here"; exit 1
fi
echo PASS
```

- [ ] **Step 2: Run it.** `bash scripts/ci/tests/test-no-weights-download.sh`. Expected: the old lines, then `FAIL  the old weights path is still here`.

- [ ] **Step 3: Delete the files**

```bash
git rm -r apps/aws-0/llm/{models-pvc,s3-bucket}.yaml apps/gcp-0/llm/{models-pv,gcs-bucket}.yaml \
  apps/base/ai/llm/{hf-token-externalsecret,preload-serviceaccount}.yaml \
  security/base/epis-llm security/gcp-0/llm-models-preload \
  clusters/aws-0-llm-platform/security-llm-epi.yaml clusters/gcp-0-llm-platform/security-llm-workloadidentity.yaml
```

- [ ] **Step 4: Remove what named them**
  - `resources` entries for each deleted file, in the five kustomizations. `apps/aws-0/llm` keeps `../../base/ai/llm` only.
  - `dependsOn` entries `llm-platform-security-epi` (AWS) and `llm-platform-security-wi` (GCP). In both `apps-llm.yaml`, set `timeout: 5m0s` (the 30 minutes were for the download Job) and remove any `HuggingFace` comments so `test-no-weights-download.sh` passes.
  - The storage and preload sections of both `README.md` (including `HuggingFace` comments in `clusters/aws-0-llm-platform/README.md`): replace them with a link to `models/README.md`.
  - Docs path check: deleting `apps/aws-0/llm/models-pvc.yaml` and `security/base/epis-llm/` breaks `verify-doc-paths.sh` unless Spec 4's docs rewrite lands first (otherwise update the backticked paths in `autoscaling-and-gpu.md`, `serving/_index.md`, and ADR-0004 in this PR).
  - `HOST-CONTRACT.md`: delete the `llm_hf_token_secret` row, remove "The model bucket and its volume" from `project_id`, and end H7's first sentence after `KVStore`. Add to the version 11 row, or a new version if 11 has shipped: "H3 drops `llm_hf_token_secret`; H7 drops the S3 Files filesystem."

- [ ] **Step 5: Run the test, `task check`, and the rendered bundle check**

```bash
bash scripts/ci/tests/test-no-weights-download.sh && task check
grep -rniE 'huggingface|hf[-_]token|s3files|gcsfuse' .composite/.bundle | grep -v semantic-router
```

Expected: `PASS`, `task check` succeeds, and the last command prints nothing. Spec 3 removes the Semantic Router's own Hugging Face egress.

- [ ] **Step 6: Commit**

```bash
git add -A apps clusters security scripts/ci/tests/test-no-weights-download.sh HOST-CONTRACT.md
git commit -m "feat(llm)!: drop the weights download path"
```

Both buckets keep their data: their `managementPolicies` leave out `Delete`. Pruning does remove the S3 bucket's separate versioning and public-access-block objects, so do Task 9 soon after.

- [ ] **Step 7: Clean the host (CNREF)**, once ANR's release is pinned there and no PVC uses the driver
  - Delete `infrastructure/base/aws-efs-csi-driver/` and `flux/sources/helmrepo-aws-efs-csi-driver.yaml`, with its entry in `infrastructure/aws-0/kustomization.yaml`, its health check in `clusters/aws-0/infrastructure/infrastructure.yaml`, and its entry in `website/data/stack.yaml`.
  - Flip `gcs_fuse_csi_driver = false` in `opentofu/gcp/gke/init/main.tf`.
  - Remove `llm_hf_token_secret` from both `configure/kubernetes.tf`, `ai-boundary.yaml` and `render-bundle.py`, and drop the stale `epis-llm|llm-models-preload` alternatives from `ai-boundary.yaml`.
  - Keep `opentofu/aws/llm-platform/` until Task 9: its code is needed to destroy it.

Run: `./scripts/ci/validate-manifests.sh`. Commit: `feat(infrastructure)!: drop the EFS CSI driver and the Hugging Face token`.

---

### Task 9: OWNER ONLY. Delete the old storage

**An agent must not run any command in this task.** Run it by hand, per cloud, after the demo has passed there. It cannot be undone; the weights can be downloaded again.

- [ ] **AWS: check that nothing uses it, then delete**

```bash
kubectl get pv -o json | jq -r '.items[] | select(.spec.csi.driver == "efs.csi.aws.com") | .metadata.name'   # must print nothing
cd opentofu/aws/llm-platform && tofu init && tofu destroy   # S3 Files and its roles, before the bucket

B=eu-west-3-ogenki-llm-models   # versioned: every version must go
while v=$(aws s3api list-object-versions --bucket $B --max-items 500 --output json \
      | jq -c '{Quiet: true, Objects: [(.Versions // []) + (.DeleteMarkers // []) | .[] | {Key, VersionId}]}') \
      && [ "$(jq '.Objects | length' <<<"$v")" -gt 0 ]; do
  aws s3api delete-objects --bucket $B --delete "$v"
done
aws s3api delete-bucket --bucket $B
aws secretsmanager delete-secret --secret-id /platform/llm/hf_token --region eu-west-3   # 30-day recovery window
```

- [ ] **GCP**

```bash
gcloud storage rm --recursive gs://ogenki-435905-ogenki-llm-models
gcloud secrets delete llm-platform-hf-token --project ogenki-435905
```

- [ ] **Remove the stack's code (CNREF)**, once its state is empty: `tofu -chdir=opentofu/aws/llm-platform state list` prints nothing. Then `git rm -r opentofu/aws/llm-platform` and commit `chore(opentofu): remove the llm-platform stack`.

---

## Coverage

| Criterion | Proven by |
|---|---|
| SC1 same digest twice | Task 2, "two builds give one digest" |
| SC2 wrong hash or `.py` fails | Task 2, "a changed file fails the build" and "Python and a branch name are refused" |
| SC3 same digest on both clouds | Task 6, checked in the workflow and in Step 4 |
| SC4 unsigned volume refused | Task 7, offline in Step 5 and on the cluster in Step 7 |
| SC5 no Hugging Face, token or writable volume | Task 8, Steps 1 and 5 |

**Not proven until the live session:** pull time, SOCI on image volumes, an ECR layer of several GB, Kyverno's registry login on each cloud, and AWS accepting `job_workflow_ref` for a workflow that is not reusable. AWS documents that key for reusable workflows; GitHub sets the claim for every job, and cosign already takes this repository's signing identity from it. Task 6 Step 4 is the check.
