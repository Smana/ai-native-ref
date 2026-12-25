#!/usr/bin/env bash
# Runs one candidate model for at most two hours, outside the platform: no gateway, no claim, no key.
# For comparisons and one-off demos on AWS. The Job's deadline stops the model; Karpenter then removes the node.
#   lab.sh render <gemma|muse|devstral|nano>    print the manifests
#   lab.sh start  <model>                       apply them and wait for the model
#   lab.sh stop   <model>                       stop it now
# Then: kubectl -n model-lab port-forward job/<model> 8000:8000
set -euo pipefail
cmd=${1:?render, start or stop}; m=${2:?model}
stable=vllm/vllm-openai:v0.35.0@sha256:626d4b152473e627bf5e90e91e4e37a654e9e3701c27926e89acec55a6cc3c56
pool=gpu-l4; mem=10Gi; memlimit=13Gi
case $m in
  gemma) image=$stable; repo=RedHatAI/gemma-4-26B-A4B-it-NVFP4
    rev=3915921bd348e2f4007df67d52eda3fc942f4bc9 # pragma: allowlist secret
    args=(--language-model-only --max-model-len=65536 --max-num-seqs=4 --enable-auto-tool-choice
      --tool-call-parser=gemma4 --reasoning-parser=gemma4
      --chat-template=/vllm-workspace/examples/tool_chat_template_gemma4.jinja
      '--default-chat-template-kwargs={"enable_thinking": true}') ;;
  muse) image=vllm/vllm-openai@sha256:7c2f42c2f79cecbca77046bd57f0c61c43295b1d7d48cf63148d7b190f49940f # tag muse-glimmer-15
    repo=meta-models/Muse-Glimmer-1.5-30B-NVFP4
    rev=10be8b0abc62ea899ac715f7d9ad29517b203604 # pragma: allowlist secret
    # Before running, pin meta-models/Muse-Glimmer-1.5-30B-NVFP4-assistant's commit SHA in draft_revision.
    args=(--generation-config=auto --language-model-only --max-model-len=65536 --max-num-seqs=4
      --enable-auto-tool-choice --tool-call-parser=muse --reasoning-parser=muse
      '--speculative-config={"method":"dflash","model":"meta-models/Muse-Glimmer-1.5-30B-NVFP4-assistant","num_speculative_tokens":15}') ;;
  devstral) image=$stable; repo=cyankiwi/Devstral-Small-2-24B-Instruct-2512-AWQ-4bit
    rev=bc5b177f48aca71d8600baf69aafc03f1822ec66 # pragma: allowlist secret
    args=(--language-model-only --tokenizer-mode=mistral --kv-cache-dtype=fp8 --max-model-len=40960
      --max-num-seqs=2 --enable-auto-tool-choice --tool-call-parser=mistral) ;;
  nano) image=vllm/vllm-openai@sha256:fe864df2ede66f8e2e750754a997e610721c567ca73dfc682524ee0fc660eca9 # nightly of 2026-12-25
    repo=mistralai/NemoChonk-Nano-95B-A7B-Preview
    rev=001e8a39c5a0559a4da5683056bcc5547f0a2a18 # pragma: allowlist secret
    pool=gpu-h100; mem=64Gi; memlimit=128Gi
    args=(--tokenizer-mode=mistral --config-format=mistral --load-format=mistral --max-model-len=131072
      --max-num-seqs=4 --enable-auto-tool-choice --tool-call-parser=mistral --reasoning-parser=mistral
      '--speculative-config={"method":"mtp","num_speculative_tokens":3}') ;;
  *) echo "unknown model $m" >&2; exit 2 ;;
esac

render() {
  cat <<Y
apiVersion: v1
kind: Namespace
metadata:
  name: model-lab
  labels: {pod-security.kubernetes.io/enforce: restricted}
---
# Out: DNS, and HTTPS to download the weights. In: kubelet readiness probe (and port-forward) from the node.
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata: {name: model-lab, namespace: model-lab}
spec:
  endpointSelector: {}
  ingress:
    - fromEntities: [host]
      toPorts: [{ports: [{port: "8000", protocol: TCP}]}]
  egress:
    - toEndpoints: [{matchLabels: {io.kubernetes.pod.namespace: kube-system, k8s-app: kube-dns}}]
      toPorts: [{ports: [{port: "53", protocol: UDP}, {port: "53", protocol: TCP}]}]
    - toEntities: [world]
      toPorts: [{ports: [{port: "443", protocol: TCP}]}]
---
apiVersion: batch/v1
kind: Job
metadata: {name: $m, namespace: model-lab}
spec:
  activeDeadlineSeconds: 7200
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      automountServiceAccountToken: false
      runtimeClassName: nvidia
      nodeSelector: {karpenter.sh/nodepool: $pool}
      tolerations: [{key: nvidia.com/gpu, operator: Exists, effect: NoSchedule}]
      securityContext: {runAsNonRoot: true, runAsUser: 1001, fsGroup: 1001, seccompProfile: {type: RuntimeDefault}}
      containers:
        - name: vllm
          image: $image
          args:
            - --model=$repo
            - --revision=$rev
            - --served-model-name=$m
            - --gpu-memory-utilization=0.92
$(printf "            - '%s'\n" "${args[@]}")
          env: [{name: HOME, value: /cache}, {name: HF_HOME, value: /cache/hf}, {name: USER, value: vllm}]
          ports: [{containerPort: 8000, name: http}]
          readinessProbe: {httpGet: {path: /health, port: http}, periodSeconds: 5}
          resources:
            requests: {cpu: "2", memory: $mem, nvidia.com/gpu: "1"}
            limits: {memory: $memlimit, nvidia.com/gpu: "1"}
          securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: [ALL]}}
          volumeMounts: [{name: cache, mountPath: /cache}, {name: tmp, mountPath: /tmp}, {name: shm, mountPath: /dev/shm}]
      volumes:
        - {name: cache, emptyDir: {}}
        - {name: tmp, emptyDir: {}}
        - {name: shm, emptyDir: {medium: Memory, sizeLimit: 2Gi}}
Y
}

case $cmd in
  render) render ;;
  start)
    kubectl -n model-lab delete "job/$m" --ignore-not-found --wait=true
    render | kubectl apply -f -
    deadline=$(($(date +%s) + 2700))
    while :; do
      ready=$(kubectl -n model-lab get "job/$m" -o jsonpath='{.status.ready}' 2>/dev/null || true)
      failed=$(kubectl -n model-lab get "job/$m" -o jsonpath='{.status.failed}' 2>/dev/null || true)
      [ "${ready:-0}" -ge 1 ] && break
      if [ "${failed:-0}" -ge 1 ]; then
        echo "job/$m failed; see: kubectl -n model-lab logs job/$m" >&2; exit 1
      fi
      [ "$(date +%s)" -lt "$deadline" ] || { echo "job/$m not ready after 45m" >&2; exit 1; }
      sleep 5
    done ;;
  stop) kubectl -n model-lab delete "job/$m" --ignore-not-found ;;
  *) echo "render, start or stop" >&2; exit 2 ;;
esac
