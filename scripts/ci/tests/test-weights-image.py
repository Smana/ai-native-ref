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

    (tmp / "models/lora.yaml").write_text(
        text.replace("name: fake", "name: lora").replace("config.json", "adapter_config.json"))
    r = run("check", "models/lora.yaml")
    check("LoRA adapter_config.json is accepted", r.returncode == 0, r.stderr)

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
