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
        try:
            push.stdin.close()
        except BrokenPipeError:
            pass
        push.terminate()
        push.wait()
        raise
    try:
        push.stdin.close()
    except BrokenPipeError:
        pass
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
