#!/usr/bin/env bash
# Proves the Flux handover on the k3d cluster run.sh made: a child Kustomization that owns a CRD
# moves from one umbrella to another, and the CRD and its objects survive.
# usage: handover.sh [--unprepared]   (the control: skips the preparation; the CRD must be lost)
set -euo pipefail
CLUSTER=aigw-proof; tmp="$(mktemp -d)"; export KUBECONFIG="$tmp/kubeconfig"
trap 'rm -rf "$tmp"' EXIT
k3d kubeconfig get "$CLUSTER" >"$KUBECONFIG"
flux install --components=source-controller,kustomize-controller >/dev/null

tree() {  # tree <umbrella that lists the child> <prepared: yes|no>
  rm -rf "$tmp/t"; mkdir -p "$tmp/t"/{agents,shared,ctrl}
  cat >"$tmp/t/ctrl/crd.yaml" <<'Y'
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata: {name: gws.proof.ogenki.io}
spec:
  group: proof.ogenki.io
  scope: Namespaced
  names: {kind: Gw, plural: gws, singular: gw}
  versions: [{name: v1, served: true, storage: true, schema: {openAPIV3Schema: {type: object, x-kubernetes-preserve-unknown-fields: true}}}]
Y
  local u; for u in agents shared; do
    printf 'apiVersion: v1\nkind: ConfigMap\nmetadata: {name: keep-%s, namespace: flux-system}\n' "$u" >"$tmp/t/$u/keep.yaml"
  done
  cat >"$tmp/t/$1/ctrl.yaml" <<Y
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: ctrl
  namespace: flux-system
$([ "$2" = yes ] && printf '  annotations: {kustomize.toolkit.fluxcd.io/prune: disabled}')
spec:
  prune: true
$([ "$2" = yes ] && printf '  deletionPolicy: Orphan')
  interval: 1h
  path: ./ctrl
  sourceRef: {kind: OCIRepository, name: tree}
Y
  flux push artifact oci://localhost:5111/tree:latest --path "$tmp/t" --source local --revision "$RANDOM" --insecure-registry >/dev/null
  flux suspend kustomization shared >/dev/null
  flux reconcile source oci tree >/dev/null
  # agents first: the order that would prune the child before its new parent adopts it.
  flux reconcile kustomization agents >/dev/null
  flux resume kustomization shared >/dev/null
}
# Start from a clean slate so running --unprepared and then the prepared proof back-to-back is repeatable.
kubectl -n flux-system delete kustomization agents shared ctrl --ignore-not-found --wait >/dev/null
kubectl delete crd gws.proof.ogenki.io --ignore-not-found --wait >/dev/null
kubectl apply -f - >/dev/null <<Y
apiVersion: source.toolkit.fluxcd.io/v1
kind: OCIRepository
metadata: {name: tree, namespace: flux-system}
spec: {interval: 1h, insecure: true, url: "oci://$CLUSTER-registry:5000/tree", ref: {tag: latest}}
---
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata: {name: agents, namespace: flux-system}
spec: {prune: true, interval: 1h, path: ./agents, sourceRef: {kind: OCIRepository, name: tree}}
---
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata: {name: shared, namespace: flux-system}
spec: {prune: true, interval: 1h, path: ./shared, sourceRef: {kind: OCIRepository, name: tree}}
Y
prepared=yes; [ "${1:-}" = --unprepared ] && prepared=no
tree agents no
kubectl wait --for=condition=Established crd/gws.proof.ogenki.io --timeout=60s
printf 'apiVersion: proof.ogenki.io/v1\nkind: Gw\nmetadata: {name: live, namespace: default}\n' | kubectl apply -f -
uid="$(kubectl get crd gws.proof.ogenki.io -o jsonpath='{.metadata.uid}')"
tree agents "$prepared"
tree shared "$prepared"; sleep 10
now="$(kubectl get crd gws.proof.ogenki.io -o jsonpath='{.metadata.uid}' 2>/dev/null || true)"
owner="$(kubectl -n flux-system get kustomization ctrl -o jsonpath='{.metadata.labels.kustomize\.toolkit\.fluxcd\.io/name}')"
live="$(kubectl get gws.proof.ogenki.io live -o name 2>/dev/null || true)"
echo "prepared=$prepared crd_kept=$([ "$uid" = "$now" ] && echo yes || echo no) object_kept=${live:-no} owner=$owner"
if [ "$prepared" = no ]; then [ "$uid" != "$now" ] || { echo "FAIL the control lost nothing: this test proves nothing"; exit 1; }
else [ "$uid" = "$now" ] && [ -n "$live" ] && [ "$owner" = shared ] || { echo FAIL; exit 1; }; fi
echo PASS
