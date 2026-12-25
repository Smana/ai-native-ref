#!/usr/bin/env bash
# Starts a stopped model: sends one small request, then waits until the model answers.
#   MODEL_KEY=<your key> wake-model.sh <base URL ending in /v1> <model>
set -euo pipefail
url=${1:?base URL}; url=${url%/}; model=${2:?model}; : "${MODEL_KEY:?your personal key}"
limit=${WAKE_TIMEOUT_SECONDS:-1200}; start=$(date +%s)
body=$(printf '{"model":"%s","max_tokens":1,"messages":[{"role":"user","content":"ping"}]}' "$model")
while :; do
  # The key goes through stdin, so it is not in the process list.
  code=$(printf 'header = "Authorization: Bearer %s"\n' "$MODEL_KEY" |
    curl -s -o /dev/null -w '%{http_code}' --max-time 60 -K - -H 'content-type: application/json' -d "$body" "$url/chat/completions") || code=000
  took=$(($(date +%s) - start))
  case $code in
    200) echo "$model answered after ${took}s"; exit 0 ;;
    400 | 401 | 403 | 404 | 429) echo "HTTP $code: request rejected (check the URL, key, model name or rate limit)" >&2; exit 1 ;;
  esac
  [ "$took" -lt "$limit" ] || { echo "$model did not answer within ${limit}s (last HTTP $code)" >&2; exit 1; }
  echo "${took}s: HTTP $code, waiting"; sleep "${WAKE_INTERVAL_SECONDS:-10}"
done
