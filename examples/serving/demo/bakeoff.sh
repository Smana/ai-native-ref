#!/usr/bin/env bash
# Runs tasks 1 to 4 three times each with OpenCode against one model and prints the score.
#   MODEL_URL=http://127.0.0.1:8000/v1 bakeoff.sh <served model name>
# OpenCode runs commands without asking (--auto). Run it in a container or on a machine you can lose.
set -uo pipefail
model=${1:?served model name}; url=${MODEL_URL:?}; runs=${RUNS:-3}
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="$(mktemp -d)"; pass=0; total=0
for n in 1 2 3 4; do
  for r in $(seq "$runs"); do
    d="$out/task$n-run$r"; prompt=$("$here/tasks.sh" new "$n" "$d") || exit 2
    jq -n --arg u "$url" --arg m "$model" '{"$schema": "https://opencode.ai/config.json",
      provider: {lab: {npm: "@ai-sdk/openai-compatible", name: "lab",
        options: {baseURL: $u, apiKey: "{env:MODEL_KEY}"},
        models: {($m): {name: $m, limit: {context: 65536, output: 8192}}}}}}' > "$d/opencode.json"
    echo opencode.json >> "$d/.git/info/exclude"
    start=$(date +%s)
    (cd "$d" && MODEL_KEY="${MODEL_KEY:-none}" timeout 600 "${OPENCODE:-opencode}" run --standalone --auto \
      --format json -m "lab/$model" "$prompt" </dev/null >"$out/task$n-run$r.jsonl" 2>"$out/task$n-run$r.err")
    code=$?; took=$(($(date +%s) - start)); total=$((total + 1)); result=FAIL
    if [ $code = 0 ] && "$here/tasks.sh" check "$n" "$d" >/dev/null 2>&1; then result=pass; pass=$((pass + 1)); fi
    printf '%-6s task %s run %s %4ss exit %s\n' "$result" "$n" "$r" "$took" "$code"
  done
done
echo "$model: $pass/$total. Transcripts: $out"
