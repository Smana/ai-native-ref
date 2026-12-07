#!/usr/bin/env python3
# requires: python3
"""Tests for scripts/ci/gen-capabilities.py, which renders mcp.yaml's MCP Allow lists (P1) and
policy-capabilities.yaml's model rules (P2) and MCP guardrails (P3, A2) from the profiles.

Each case copies the real infrastructure/base/agent-gateway/ into a temporary root, changes one
thing and runs the generator there: the profiles rebuild every list and the policy file byte for
byte, a profile edit moves its own expression only, and each malformed profile is refused, by name,
without a write.

Run: python3 scripts/ci/tests/test-gen-capabilities.py
"""
import contextlib
import importlib.util
import io
import json
import pathlib
import re
import shutil
import sys
import tempfile

try:
    import yaml
except ImportError:
    print("SKIP: pyyaml not installed")
    sys.exit(77)

ROOT = pathlib.Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location("gen_capabilities", ROOT / "scripts/ci/gen-capabilities.py")
gen = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gen)

FAILURES = []
GW = ROOT / gen.GATEWAY
LISTS = re.compile(r"^(?P<i> *)matchExpressions:\n(?:(?P=i)  - .*\n)+", re.M)


def check(name, condition, detail=""):
    print(f"  {'ok  ' if condition else 'FAIL'} {name}{'' if condition or not detail else ' -- ' + detail}")
    if not condition:
        FAILURES.append(name)


def run(root, *flags):
    out = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
        code = gen.main(["gen-capabilities.py", *flags, str(root)])
    return code, out.getvalue()


@contextlib.contextmanager
def tree():
    """A temporary root holding a copy of the real agent-gateway directory."""
    with tempfile.TemporaryDirectory() as d:
        shutil.copytree(GW, pathlib.Path(d) / gen.GATEWAY)
        yield pathlib.Path(d)


def mcp(root):
    return root / gen.MCP


def caps(root):
    return root / gen.CAPABILITIES


def rules(root):
    """{policy name: (its targetRefs' sectionNames, its expressions)} for the model rules (P2)."""
    return {d["metadata"]["name"]: ([t.get("sectionName") for t in d["spec"]["targetRefs"]],
                                    d["spec"]["traffic"]["authorization"]["policy"]["matchExpressions"])
            for d in yaml.safe_load_all(caps(root).read_text())
            if d and d["metadata"]["name"].startswith("capabilities-")}


def edit(root, name, change):
    path = root / gen.PROFILES / name
    doc = yaml.safe_load(path.read_text())
    change(doc)
    path.write_text(yaml.safe_dump(doc, sort_keys=False))


def refused(name, change, needle):
    """The changed tree fails the check, names the problem, and --write leaves both files alone."""
    with tree() as t:
        before = mcp(t).read_text(), caps(t).read_text()
        change(t)
        code, out = run(t, "--write")
        check(name, code == 1 and needle in out and (mcp(t).read_text(), caps(t).read_text()) == before, out)


def on(name, change):
    """A tree change that edits one profile."""
    return lambda t: edit(t, name, change)


def constrained(d):
    d["tools"]["flux-operator-mcp"][3] = {"name": "get_kubernetes_resources",
                                          "when": 'mcp.tool.arguments.kind not in ["secret", "secretlist", "secrets"]'}


def unconstrained(t):
    """Every profile with its tools' `when` dropped, as before P3."""
    for p in (t / gen.PROFILES).glob("*.yaml"):
        edit(t, p.name, lambda d: d.update(tools={k: [n["name"] if isinstance(n, dict) else n for n in v]
                                                  for k, v in d["tools"].items()}))


def when(form):
    return lambda d: d["tools"]["flux-operator-mcp"].__setitem__(3, {"name": "get_kubernetes_resources", "when": form})


def renamed_target(d):
    d["tools"]["mcp-victoria-logs"] = d["tools"].pop("mcp-victorialogs")


def restricted(t):
    shutil.copy(t / gen.PROFILES / "reviewer.internal.yaml", t / gen.PROFILES / "reviewer.restricted.yaml")
    edit(t, "reviewer.restricted.yaml", lambda d: d.update(dataClass="restricted"))


def stray_yml(t):
    shutil.copy(t / gen.PROFILES / "reviewer.public.yaml", t / gen.PROFILES / "reviewer.public.yml")


def stray_dir(t):
    (t / gen.PROFILES / "extra").mkdir()
    shutil.copy(t / gen.PROFILES / "reviewer.public.yaml", t / gen.PROFILES / "extra" / "reviewer.public.yaml")


def valueless_target(d):
    d["tools"]["runlore-kb"] = None


def no_public(t):
    for p in (t / gen.PROFILES).glob("*.public.yaml"):
        p.unlink()


def no_listener_require(t):
    path = t / gen.IDENTITY
    path.write_text(path.read_text().replace("    authorization:\n      action: Require\n", "    x-authorization:\n      action: Require\n", 1))


print("parity")
with tree() as t:
    code, out = run(t)
    check("today's profiles render today's mcp.yaml and policy-capabilities.yaml",
          code == 0 and out.count("is its profiles' rendering") == 2, out)
with tree() as t:
    caps(t).unlink()
    code, out = run(t, "--write")
    check("--write rebuilds policy-capabilities.yaml from the profiles alone, byte for byte",
          code == 0 and caps(t).read_bytes() == (GW / "policy-capabilities.yaml").read_bytes(), out)
with tree() as t:
    blank = LISTS.sub(lambda m: f"{m['i']}matchExpressions:\n{m['i']}  - 'placeholder'\n", mcp(t).read_text())
    mcp(t).write_text(blank)
    code, out = run(t, "--write")
    check("--write rebuilds both lists from the profiles alone, byte for byte",
          code == 0 and mcp(t).read_bytes() == (GW / "mcp.yaml").read_bytes(), out)
check("an expression is one N7 alternative",
      gen.expression("triager", "internal", "runlore-kb", ["kb_search", "kb_get"]) ==
      '"agent-router.triager.internal" in jwt.aud && mcp.tool.target == "runlore-kb"'
      ' && mcp.tool.name in ["kb_search", "kb_get"]')
with tree() as t:
    edit(t, "reviewer.internal.yaml", lambda d: d.update(tools=dict(reversed(list(d["tools"].items())))))
    code, out = run(t)
    check("targets render in the backend's order, not the profile's", code == 0, out)

print("the knowledge base (RK12)")
exprs = [e for p_ in (GW / "mcp.yaml").read_text().split("\n---\n") if "AgentgatewayPolicy" in p_
         for e in yaml.safe_load(p_)["spec"]["backend"]["mcp"]["authorization"]["policy"]["matchExpressions"]]
kb = [e for e in exprs if '"runlore-kb"' in e]
check("the internal triager reaches runlore-kb's two tools",
      any("kb_search" in e and "kb_get" in e and "agent-router.triager.internal" in e for e in kb))
check("no other audience names runlore-kb", all("agent-router.triager.internal" in e for e in kb))
check("no public listener names runlore-kb", not any(".public" in e for e in kb))

print("model rules (P2)")
P = gen.Profile
pair = [P("x", "reviewer", "internal", ["tier-frontier"], {}), P("x", "implementer", "internal", ["agent-default", "tier-light"], {}),
        P("x", "tester", "public", ["agent-default"], {})]
check("a model rule binds the effective model once, one alternative per role of the class, roles in name order",
      gen.model_rule("internal", pair) ==
      '("x-ar-model" in request.headers ? request.headers["x-ar-model"] : llm.requestModel).with(m, '
      '("agent-router.implementer.internal" in jwt.aud && m in ["agent-default", "tier-light"]) || '
      '("agent-router.reviewer.internal" in jwt.aud && m in ["tier-frontier"]))')
with tree() as t:
    got = rules(t)
    check("one policy per listener with LLM routes, public first", list(got) == ["capabilities-public", "capabilities-internal"],
          str(list(got)))
    check("each targets its LLM rules but never the /v1/models one: public also the provider rules (feature 15)",
          got["capabilities-public"][0] == ["moonshot", "mistral", "openai", "anthropic"]
          and got["capabilities-internal"][0] == ["openai", "anthropic"], str(got))
    check("each repeats its listener's Require first",
          all(exprs[0] == 'jwt.sub.startsWith("system:serviceaccount:agents:")' and len(exprs) == 2
              for _, exprs in got.values()), str(got))
with tree() as t:
    before = caps(t).read_text().splitlines()
    edit(t, "reviewer.internal.yaml", lambda d: d.update(models=["tier-frontier", "agent-default"]))
    code, out = run(t)
    check("a profile narrowed without --write fails", code == 1 and "policy-capabilities.yaml differs" in out, out)
    code, out = run(t, "--write")
    after = caps(t).read_text().splitlines()
    changed = [(a, b) for a, b in zip(before, after) if a != b]
    check("--write moves exactly the internal model rule", code == 0 and len(before) == len(after)
          and len(changed) == 1 and '"agent-router.reviewer.internal" in jwt.aud && m in ["tier-frontier", "agent-default"]'
          in changed[0][1] and "public" not in changed[0][1], str(changed))
    check("mcp.yaml is untouched by a model change", mcp(t).read_bytes() == (GW / "mcp.yaml").read_bytes())

print("guardrails (P3, A2)")


def guard(root):
    return next((d for d in yaml.safe_load_all(caps(root).read_text()) if d and d["metadata"]["name"] == "guardrails-mcp"), None)


def processors(root):
    return guard(root)["spec"]["backend"]["mcp"]["guardrails"]["processors"]


with tree() as t:
    unconstrained(t)
    code, out = run(t, "--write")
    check("no route-level argument policy is rendered any more", code == 0 and "name: capabilities-mcp-" not in caps(t).read_text(), out)
    check("profiles without a when still render the output mask, alone",
          [p["methods"] for p in processors(t)] == [{"tools/call": "Response"}], str(processors(t)))
    edit(t, "reviewer.internal.yaml", constrained)
    edit(t, "triager.internal.yaml", constrained)
    code, out = run(t, "--write")
    ps = processors(t)
    check("the guardrail targets the agent-mcp backend", guard(t)["spec"]["targetRefs"] ==
          [{"group": "agentgateway.dev", "kind": "AgentgatewayBackend", "name": "agent-mcp"}], str(guard(t)["spec"]["targetRefs"]))
    check("one request refusal per role and constrained tool, roles in name order, then the response mask last",
          [p["methods"] for p in ps] == [{"tools/call": "Request"}] * 2 + [{"tools/call": "Response"}]
          and [p["expression"]["condition"].split('"')[1] for p in ps[:2]] == ["agent-router.reviewer.internal", "agent-router.triager.internal"],
          str(ps))
    check("a refusal rejects and never transforms; the mask transforms and never rejects",
          all(set(p["expression"]) == {"condition", "reject"} for p in ps[:2]) and set(ps[2]["expression"]) == {"condition", "transform"})
    check("the tool's name stays in the Allow list: mcp.yaml's lists are untouched",
          [d for d in yaml.safe_load_all(mcp(t).read_text()) if d and d["kind"] == "AgentgatewayPolicy"] ==
          [d for d in yaml.safe_load_all((GW / "mcp.yaml").read_text()) if d and d["kind"] == "AgentgatewayPolicy"])
    check("the model rules are untouched", rules(t) == rules(ROOT))
cond, msg = gen.refusal("reviewer", "internal", "flux-operator-mcp", "get_kubernetes_resources", "kind", ("secret", "secretlist", "secrets"))
check("a refusal binds one audience and one tool under both spellings, and folds the value", cond ==
      '"agent-router.reviewer.internal" in jwt.aud'
      ' && mcp.params.name in ["get_kubernetes_resources", "flux-operator-mcp_get_kubernetes_resources"]'
      ' && has(mcp.params.arguments) && has(mcp.params.arguments.kind)'
      ' && (type(mcp.params.arguments.kind) != string'
      ' || mcp.params.arguments.kind.lowerAscii() in ["secret", "secretlist", "secrets"])', cond)
check("its message names the tool, the argument and the values, with no quote",
      msg == "get_kubernetes_resources: kind may not be secret, secretlist or secrets" and "'" not in msg and '"' not in msg, msg)
check("the mask chains every pattern over text blocks only", gen.mask_transform().startswith(
      'mcp.result.with(r, r.merge({"content": r.content.map(i, i.type == "text" ? i.merge({"text": i.text.regexReplaceAll("')
      and gen.mask_transform().count(".regexReplaceAll(") == len(gen.GUARDRAIL_MASKS) == 7
      and gen.mask_transform().endswith('}) : i)}))'), gen.mask_transform())
import re as _re
SAMPLES = {"private-key": "-----BEGIN RSA " + "PRIVATE KEY-----\n" + "M" * 64 + "\n-----END RSA PRIVATE KEY-----",
           "github-app-token": "ghs_" + "a" * 36,
           "github-pat": "ghp_" + "b" * 36,
           "jwt": "eyJhbGciOiJSUzI1NiIsImtpZCI6.eyJpc3MiOiJodHRwczovL2lzcw.c2lnbmF0dXJlLXZhbHVl",
           "aws-access-token": "AKIA" + "IOSFODNN7EXAMPLE", "bearer": "Bearer abcdefghijklmnopqrstuvwxyz012345",
           "pair": "password=hunter2hunter2"}
for rule, rx, rep in gen.GUARDRAIL_MASKS:
    py = rx.replace("[[:space:]]", r"\s").replace("[^[:space:],;&]", r"[^\s,;&]")
    out = _re.sub(py, rep.replace("$1", r"\1"), SAMPLES[rule])
    check(f"{rule}: the pattern masks its sample and leaves clean text alone",
          "[MASKED:" in out and SAMPLES[rule].split()[-1].split("=")[-1][-12:] not in out
          and _re.sub(py, "X", "kind: Pod, name: flux-system, replicas: 2") == "kind: Pod, name: flux-system, replicas: 2", out)
    check(f"{rule}: neither the pattern nor its replacement holds a quote or a backslash",
          not set("'\"\\") & set(rx + rep), rx)

print("drift (design gate 5)")
with tree() as t:
    text = caps(t).read_text()
    caps(t).write_text(text.replace(', "mistral-light"]) || ("agent-router.reviewer.public"', ']) || ("agent-router.reviewer.public"', 1))
    code, out = run(t)
    check("policy-capabilities.yaml edited by hand fails, with the diff and the fix",
          caps(t).read_text() != text and code == 1 and "policy-capabilities.yaml (rendered from" in out and "--write" in out, out)
with tree() as t:
    text = mcp(t).read_text()
    mcp(t).write_text(text.replace(', "get_kubernetes_logs"]', "]", 1))
    code, out = run(t)
    check("a list edited by hand fails, with the diff and the fix", mcp(t).read_text() != text and code == 1
          and '+            - \'"agent-router.reviewer.internal"' in out and "--write" in out, out)
with tree() as t:
    before = mcp(t).read_text().splitlines()
    edit(t, "implementer.internal.yaml", lambda d: d["tools"]["mcp-victorialogs"].append("query"))
    code, out = run(t)
    check("a profile edited without --write fails", code == 1 and "differs" in out, out)
    code, out = run(t, "--write")
    after = mcp(t).read_text().splitlines()
    changed = [(a, b) for a, b in zip(before, after) if a != b]
    expr = gen.expression("implementer", "internal", "mcp-victorialogs", ["documentation", "query"])
    want = f"            - '{expr}'"
    check("--write moves exactly that expression", code == 0 and len(before) == len(after)
          and changed == [(changed[0][0], want)] and "implementer.internal" in changed[0][0], str(changed))
    check("the result is in sync", run(t)[0] == 0)
    policies = [d for d in yaml.safe_load_all(mcp(t).read_text()) if d and d["kind"] == "AgentgatewayPolicy"]
    exprs = [e for p in policies for e in p["spec"]["backend"]["mcp"]["authorization"]["policy"]["matchExpressions"]]
    check("the written YAML parses back to the expressions", expr in exprs and len(exprs) == 25, str(len(exprs)))

print("lists the generator does not fully own")
STRAY = "items the generator does not own (a comment or a multi-line item inside the list?)"
with tree() as t:
    text = mcp(t).read_text()
    first = LISTS.search(text)
    lines = first.group(0).splitlines(True)
    commented = text[:first.start()] + "".join(lines[:3]) + f"{first['i']}  # note\n" + "".join(lines[3:]) + text[first.end():]
    mcp(t).write_text(commented)
    code, out = run(t)
    check("a comment inside a list fails the check", code == 1 and STRAY in out, out)
    code, out = run(t, "--write")
    check("--write refuses it and leaves the file untouched", code == 1 and STRAY in out
          and mcp(t).read_text() == commented, out)
with tree() as t:
    text = mcp(t).read_text()
    mcp(t).write_text(text.rstrip("\n"))
    code, out = run(t, "--write")
    check("no final newline: refused, never written with a surviving duplicate",
          code == 1 and STRAY in out and mcp(t).read_text() == text.rstrip("\n"), out)

print("refused profiles")
for name, change, needle in [
    ("egress waits for the ConfigMap", on("reviewer.internal.yaml", lambda d: d.update(egress=[])),
     "egress arrives with the agent-capability-profiles ConfigMap"),
    ("readOnly waits for the ConfigMap", on("reviewer.internal.yaml", lambda d: d.update(readOnly=["runlore-kb/*"])),
     "readOnly arrives with the agent-capability-profiles ConfigMap"),
    ("an unknown key", on("reviewer.internal.yaml", lambda d: d.update(namespaces=["x"])), "unknown key namespaces"),
    ("a when of another form", on("reviewer.internal.yaml", when('mcp.tool.arguments.kind != "Pod"')), "when takes one form"),
    ("the single-value form, which cannot hold SecretList", on("reviewer.internal.yaml", when('mcp.tool.arguments.kind != "secret"')),
     "when takes one form"),
    ("a when with an upper-case value, which the folded argument never equals",
     on("reviewer.internal.yaml", when('mcp.tool.arguments.kind not in ["Secret"]')), "when takes one form"),
    ("a when with an empty set", on("reviewer.internal.yaml", when('mcp.tool.arguments.kind not in []')), "when takes one form"),
    ("a when on a tool with a bad name", on("reviewer.internal.yaml", lambda d: d["tools"]["flux-operator-mcp"].__setitem__(
        3, {"name": "Get-Resources", "when": 'mcp.tool.arguments.kind not in ["secret"]'})), "not a tool name"),
    ("a when with an appended || true", on("reviewer.internal.yaml", when('mcp.tool.arguments.kind not in ["secret", "secretlist", "secrets"] || true')),
     "when takes one form"),
    ("a when with a quote in its value", on("reviewer.internal.yaml", when('mcp.tool.arguments.kind not in ["se"cret"]')),
     "when takes one form"),
    ("a constrained tool with another key", on("reviewer.internal.yaml", lambda d: d["tools"]["flux-operator-mcp"]
     .__setitem__(3, {"name": "get_kubernetes_resources", "when": 'mcp.tool.arguments.kind not in ["secret", "secretlist", "secrets"]', "unless": "x"})),
     "a constrained tool is {name, when}"),
    ("a when with no name", on("reviewer.internal.yaml", lambda d: d["tools"]["flux-operator-mcp"]
     .__setitem__(3, {"when": 'mcp.tool.arguments.kind not in ["secret", "secretlist", "secrets"]'})), "a constrained tool is {name, when}"),
    ("a constrained tool listed twice", on("reviewer.internal.yaml", lambda d: d["tools"]["flux-operator-mcp"]
     .append({"name": "get_kubernetes_resources", "when": 'mcp.tool.arguments.kind not in ["secret", "secretlist", "secrets"]'})),
     "get_kubernetes_resources twice"),
    ("an alias no backend serves", on("tester.public.yaml", lambda d: d["models"].append("tier-huge")),
     "models names tier-huge, which no LLM backend serves"),
    ("no model at all", on("tester.public.yaml", lambda d: d.update(models=[])), "at least one"),
    ("a model listed twice", on("tester.public.yaml", lambda d: d["models"].append("agent-default")),
     "models lists agent-default twice"),
    ("a listener with LLM routes and no Require to repeat", no_listener_require,
     "no Require authorization on the public listener to repeat"),
    ("an unknown target", on("triager.internal.yaml", renamed_target), "mcp-victoria-logs is not a target"),
    ("a target with no tool", on("triager.internal.yaml", lambda d: d["tools"].update({"runlore-kb": []})),
     "runlore-kb lists no tool"),
    ("a tool listed twice", on("triager.internal.yaml", lambda d: d["tools"]["runlore-kb"].append("kb_get")),
     "kb_get twice"),
    ("not a tool name", on("triager.internal.yaml", lambda d: d["tools"]["runlore-kb"].append("kb get")),
     "'kb get', which is not a tool name"),
    ("a role that disagrees with its file name", on("reviewer.public.yaml", lambda d: d.update(role="tester")),
     "reviewer.public.yaml: a profile is named <role>.<dataClass>.yaml"),
    ("an internal profile naming a provider alias (feature 15)",
     on("reviewer.internal.yaml", lambda d: d["models"].append("kimi-frontier")),
     "reviewer.internal.yaml: models names kimi-frontier, a selectable provider alias"),
    ("an internal profile naming a Mistral alias", on("tester.internal.yaml", lambda d: d["models"].append("mistral-light")),
     "models names mistral-light, a selectable provider alias"),
    ("a profile without tools", on("reviewer.public.yaml", lambda d: d.pop("tools")), "missing tools"),
    ("a .yml file reads like a rule but grants nothing", stray_yml,
     "profiles/reviewer.public.yml: only <role>.<dataClass>.yaml files are profiles"),
    ("a subdirectory reads like a rule but grants nothing", stray_dir,
     "profiles/extra: only <role>.<dataClass>.yaml files are profiles"),
    ("a target with no value ends in the refusal, not a traceback",
     on("triager.internal.yaml", valueless_target), "runlore-kb lists no tool"),
    ("a class no listener serves", restricted, "reviewer.restricted.yaml: no MCP Allow policy"),
    ("a listener with no profile", no_public, "no profile of class public"),
    ("no profiles at all", lambda t: shutil.rmtree(t / gen.PROFILES), "profiles: no profile"),
]:
    refused(name, change, needle)

print("conditional targets (A3)")


def conditions(root):
    backend = next(d for d in yaml.safe_load_all(mcp(root).read_text()) if d and d["kind"] == "AgentgatewayBackend")
    return {t["name"]: t.get("condition") for t in backend["spec"]["mcp"]["targets"]}


got = conditions(ROOT)
check("every target of the committed backend carries a condition", all(got.values()), str(got))
check("runlore-kb is conditional on the one audience whose profile names it",
      got["runlore-kb"] == '["agent-router.triager.internal"].exists(a, a in jwt.aud)', str(got["runlore-kb"]))
check("a target every profile names lists all eight audiences, internal first then public, roles in name order",
      got["flux-operator-mcp"] == json.dumps([f"agent-router.{r}.{c}" for c in ("internal", "public")
                                              for r in ("implementer", "reviewer", "tester", "triager")])
      + ".exists(a, a in jwt.aud)", str(got["flux-operator-mcp"]))
with tree() as t:
    edit(t, "triager.internal.yaml", lambda d: d["tools"].pop("runlore-kb"))
    code, out = run(t, "--write")
    check("a target no profile names is refused: it would be contacted for no one", code == 1 and "no profile names runlore-kb" in out, out)
with tree() as t:
    text = mcp(t).read_text().replace("        condition: '[\"agent-router.triager.internal\"].exists(a, a in jwt.aud)'\n", "")
    mcp(t).write_text(text)
    code, out = run(t)
    check("a condition removed by hand is drift", code == 1 and "differs from its profiles' rendering" in out, out)
    code, out = run(t, "--write")
    check("--write puts it back", code == 0 and conditions(t) == got, out)

print("the tools/call rate limit (A4)")
limits = [d for d in yaml.safe_load_all(caps(ROOT).read_text()) if d and d["metadata"]["name"].startswith("ratelimit-mcp-")]
check("one rate-limit policy per listener with an MCP route, public first",
      [d["metadata"]["name"] for d in limits] == ["ratelimit-mcp-public", "ratelimit-mcp-internal"], str([d["metadata"]["name"] for d in limits]))
check("each targets its listener's MCP route and nothing else",
      [[t["name"] for t in d["spec"]["targetRefs"]] for d in limits] == [["agentgateway-mcp-public"], ["agentgateway-mcp-internal"]])
check("60 tools/call a minute, burst 20, per run; no other method is counted",
      all(d["spec"]["traffic"] == {"rateLimit": {"conditional": [{"condition": 'mcp.methodName == "tools/call"', "policy": {
          "local": [{"requests": 60, "unit": "Minutes", "burst": 20, "key": "jwt.sub"}]}}]}} for d in limits), str(limits))
check("the constants are the spec's", gen.TOOL_CALL_LIMIT == {"requests": 60, "unit": "Minutes", "burst": 20, "key": "jwt.sub"})

if FAILURES:
    print(f"\n{len(FAILURES)} failure(s)")
    sys.exit(1)
print("\nall passed")
