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
