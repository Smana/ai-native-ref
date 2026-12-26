#!/usr/bin/env bash
# The cluster downloads no weights: no Hugging Face host or token, no writable weights volume.
set -euo pipefail
cd "$(dirname "$0")/../../.."
if git grep -nIiE 'huggingface|hf[-_]token|s3files|gcsfuse|llm-models' -- \
  apps/aws-0/llm apps/gcp-0/llm apps/base/ai apps/llm clusters/*-llm-platform security/base/epis-llm security/gcp-0; then
  echo "FAIL  the old weights path is still here"; exit 1
fi
echo PASS
