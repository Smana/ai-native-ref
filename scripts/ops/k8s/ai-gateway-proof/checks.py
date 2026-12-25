"""The seven proofs, against one gateway pod. Stdlib only.

usage: checks.py main | wake LABEL_FILE | alive     (GW, STATS and FAKE are base URLs)
"""
import collections
import json
import os
import re
import sys
import urllib.error
import urllib.request

GW, STATS, FAKE = (os.environ[k] for k in ("GW", "STATS", "FAKE"))
TOOL = {"type": "object", "properties": {"path": {"type": "string"}}}
FAILS = []


def check(name, ok, detail=""):
    print(f"  {'ok  ' if ok else 'FAIL'} {name}{'' if ok else ' -- ' + str(detail)[:400]}")
    if not ok:
        FAILS.append(name)


def http(url, body=None, key=None, **headers):
    h = {k.replace("_", "-"): v for k, v in headers.items()}
    if body is not None:
        h.setdefault("content-type", "application/json")
    if key:
        h["authorization"] = f"Bearer {key}"
    req = urllib.request.Request(url, json.dumps(body).encode() if body is not None else None, h)
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, r.read().decode()
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()


def chat(model, key, **extra):
    return http(f"{GW}/v1/chat/completions",
                {"model": model, "messages": [{"role": "user", "content": "PROOFPROMPT"}], **extra}, key)


def seen():
    return json.loads(http(f"{FAKE}/seen")[1])


def series(name):
    out = []
    for line in http(f"{STATS}/metrics")[1].splitlines():
        m = re.match(rf"{name}{{(.*)}} (\S+)$", line)
        if m:
            out.append((dict(re.findall(r'(\w+)="([^"]*)"', m.group(1))), float(m.group(2))))
    return out


def main():
    # Empty-body GET: proves json(request.body).model in policy.yaml does not break GET.
    code, body = http(f"{GW}/v1/models", key="k-alice")
    ids = {m["id"] for m in json.loads(body).get("data", [])} if code == 200 else set()
    check("1 GET /v1/models lists public models only",
          code == 200 and {"qwen", "asleep", "tier-frontier"} <= ids and not ({"qwen-base", "qwen-lora"} & ids), (code, body))
    check("5 GET /v1/models without a key is 401", http(f"{GW}/v1/models")[0] == 401)

    openai_tool = {"type": "function", "function": {"name": "read_file", "parameters": TOOL}}
    code, body = chat("qwen", "k-alice", stream=True, stream_options={"include_usage": True}, tools=[openai_tool])
    check("1 streamed chat with a tool call", code == 200 and '"read_file"' in body and "[DONE]" in body, (code, body))

    code, body = http(f"{GW}/v1/completions", {"model": "qwen-base", "prompt": "def add(a, b):", "max_tokens": 8}, "k-alice")
    check("2 /v1/completions", code == 200 and "return a + b" in body, (code, body))
    check("2 its path is unchanged", seen()[-1]["path"] == "/v1/completions", seen()[-1])

    code, body = http(f"{GW}/v1/messages", {
        "model": "qwen", "max_tokens": 64, "stream": True, "messages": [{"role": "user", "content": "PROOFPROMPT"}],
        "tools": [{"name": "read_file", "input_schema": TOOL}]}, "k-alice", anthropic_version="2023-06-01")
    check("3 streamed /v1/messages with a tool call",
          code == 200 and all(s in body for s in ("message_start", '"tool_use"', "read_file", "message_stop")), (code, body))

    before = len(seen())
    codes = [http(f"{GW}{p}", {"model": m, "messages": [], "prompt": ""}, k)[0]
             for p, m in (("/v1/chat/completions", "qwen"), ("/v1/chat/completions", "asleep"),
                          ("/v1/messages", "qwen"), ("/v1/completions", "qwen-base"))
             for k in (None, "k-wrong")]
    check("5 no key and a wrong key are 401", set(codes) == {401}, codes)
    check("5 no refused call reached a model", len(seen()) == before, len(seen()) - before)
    asleep_reqs = [(lb, v) for lb, v in series("agentgateway_requests_total")
                   if "asleep" in lb.get("backend", "") and v > 0]
    check("5 refused calls left stopped model backend counter at 0", not asleep_reqs, asleep_reqs)

    for _ in range(200):
        chat("qwen", "k-bulk")
    split = collections.Counter(s["model"] for s in seen()[before:])
    check("4 90/10 split", 5 <= split["qwen-lora"] <= 40 and split["qwen-lora"] + split["qwen"] == 200, split)
    leaks = [s for s in seen() if "k-" in json.dumps(s["headers"])]
    check("5 no model ever saw a key", not leaks, leaks[:1])

    code, _ = chat("tier-frontier", "k-alice")
    check("6 tier-frontier answers within its limit", code == 200, code)
    check("6 it sends glm-5.4 and the platform's key",
          seen()[-1]["model"] == "glm-5.4" and "zai-fake" in json.dumps(seen()[-1]["headers"]), seen()[-1])
    # run.sh lowered the limits to 150 (tier-frontier) and 100000 tokens an hour.
    codes = [chat("tier-frontier", "k-alice")[0] for _ in range(2)]
    check("6 over its tier-frontier limit, alice gets 429", codes == [200, 429], codes)
    rl_429 = sum(v for lb, v in series("agentgateway_requests_total") if lb.get("status") == "429")
    print(f"  rate-limit 429 metric count: {rl_429} (if 0, adjust Task 7 panel 51 description)")
    check("6 bob does not", chat("tier-frontier", "k-bob")[0] == 200)
    check("6 alice's self-hosted limit is separate", chat("qwen", "k-alice")[0] == 200)

    cost = [(lb.get("client"), lb.get("requested_model"), v) for lb, v in series("agentgateway_gen_ai_client_cost_usd_total")]
    check("cost is counted per client", {("alice", "tier-frontier"), ("bob", "tier-frontier")} == {c[:2] for c in cost if c[2] > 0}, cost)


def wake(path):
    code, body = chat("asleep", "k-alice")
    check("7 a stopped model answers 503", code == 503, (code, body))
    labels = {lb["backend"] for lb, v in series("agentgateway_requests_total")
              if lb.get("requested_model") == "asleep" and lb.get("status") == "503" and v > 0}
    check("7 the wake-up counter has one backend", len(labels) == 1, series("agentgateway_requests_total"))
    print(f"  wake-up label: {labels}")
    now = "".join(labels)
    if os.path.exists(path):
        check("7 the label is stable", open(path).read() == now, (open(path).read(), now))
    open(path, "w").write(now)


def alive():
    check("traffic continues without the controller", chat("qwen", "k-bob")[0] == 200)


if __name__ == "__main__":
    {"main": main, "wake": lambda: wake(sys.argv[2]), "alive": alive}[sys.argv[1]]()
    sys.exit(1 if FAILS else 0)
