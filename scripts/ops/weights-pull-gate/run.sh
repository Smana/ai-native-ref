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

image=$1 bucket=$2
k=(kubectl -n weights-gate)
out=$(mktemp)
for _ in 1 2 3; do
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
    "${k[@]}" apply -f - >/dev/null <<YAML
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
    "${k[@]}" wait pod/gate --for=jsonpath='{.status.phase}'=Succeeded --timeout=30m >/dev/null
    log=$("${k[@]}" logs gate | tail -1)
    if [ "$mode" = stream ]; then
      s=${log#seconds }
      echo "$mode $s # pull=0s read=${s}s" | tee -a "$out"
    else
      at=$(date -d "$("${k[@]}" get pod gate -o jsonpath='{.status.conditions[?(@.type=="PodScheduled")].lastTransitionTime}')" +%s)
      read -r _ start end <<<"$log"
      s=$((end - at))
      echo "$mode $s # pull=$((start - at))s read=$((end - start))s" | tee -a "$out"
    fi
    # A new node for every run, or the second pull finds the first one's layers.
    "${k[@]}" delete pod gate --wait >/dev/null
    kubectl delete nodeclaim -l "karpenter.sh/nodepool=$pool" --wait >/dev/null
  done
done
decide <"$out"
