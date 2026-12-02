#!/usr/bin/env bash
# The factory's config, checked by the factory's own Maku (Maku factory resources): for each cloud, the values
# file's `config:` (base's ConfigMap, then the cloud's valuesFrom ConfigMaps) and the Factory, Repository and
# MergePolicy objects its Flux child applies (kustomize build), the Flux variables replaced with placeholders,
# through `maku config validate`: it lays the objects over the file and refuses what the factory would refuse,
# one line each. Then a bite: a mode written on a MergePolicy is refused (B4).
#
# The binary is the release the HelmRelease's image pins, checked against the sha256 below: a version bump
# without its digest fails here, so bump both. It is cached under $XDG_CACHE_HOME (default ~/.cache).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

# maku-linux-amd64 of the release, from its maku.sha256 asset.
MAKU_PIN="v0.59.0-rc.3"
MAKU_SHA256="c10128d4e3532a21bf14ede813543f11a21690a7fda24ac2f6717724860d89aa"  # pragma: allowlist secret

python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML is not installed" >&2; exit 1; }
values="tooling/base/agent-factory/helm-values-configmap.yaml"
version="$(python3 -c '
import sys, yaml
cm = yaml.safe_load(open(sys.argv[1]))
print(yaml.safe_load(cm["data"]["values.yaml"])["maku-factory"]["image"]["tag"].partition("@")[0])' "$values")"

cache="${XDG_CACHE_HOME:-$HOME/.cache}/ai-native-ref/maku/$version"
maku="$cache/maku-linux-amd64"
if [[ "$version" == *-pr* ]]; then
  # A prerelease has no GitHub release asset. Its final version component is the
  # immutable Maku source commit, which the Go module checksum database verifies.
  maku="$cache/maku"
  if [ ! -x "$maku" ]; then
    mkdir -p "$cache"
    GOBIN="$cache" go install "github.com/Smana/maku/cmd/maku@${version##*.}"
  fi
else
  if [ "$version" != "$MAKU_PIN" ]; then
    echo "FAIL: the HelmRelease's image is $version, this script's maku is $MAKU_PIN: bump MAKU_PIN and MAKU_SHA256 with it" >&2
    exit 1
  fi
  if ! echo "$MAKU_SHA256  $maku" | sha256sum -c --status - 2>/dev/null; then
    mkdir -p "$cache"
    curl -fsSL --retry 3 --retry-delay 2 -o "$maku.part" \
      "https://github.com/Smana/maku/releases/download/$MAKU_PIN/maku-linux-amd64"
    echo "$MAKU_SHA256  $maku.part" | sha256sum -c --quiet - || { rm -f "$maku.part"; echo "FAIL: maku $MAKU_PIN does not match MAKU_SHA256" >&2; exit 1; }
    chmod +x "$maku.part"
    mv "$maku.part" "$maku"
  fi
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fails=0
for cloud in aws-0 gcp-0; do
  kustomize build "tooling/$cloud/agent-factory/resources" > "$tmp/$cloud-objects.yaml"
  python3 scripts/ci/factory_config.py render "$cloud" "$tmp/$cloud-objects.yaml" "$tmp/$cloud"
  if out="$("$maku" config validate --config "$tmp/$cloud/config.yaml" "$tmp/$cloud/manifests.yaml" 2>&1)"; then
    echo "ok    $cloud: $out"
  else
    echo "FAIL  $cloud: maku $MAKU_PIN refuses the config:"; sed 's/^/      /' <<<"$out"; fails=$((fails + 1))
  fi
done

# It bites: a mode written on a MergePolicy, docs-links made shadow there, is refused: the mode is the
# binding's (Maku reusable merge policies, B4). A binding that does not resolve drops its class without
# refusing anything, so scripts/ci/tests/test-agent-resolved-classes.sh, which compares the resolved
# classes with their snapshot, is what catches that.
python3 - "$tmp/aws-0/manifests.yaml" "$tmp/bite.yaml" <<'PY'
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
policy = next(d for d in docs if d["kind"] == "MergePolicy" and d["metadata"]["name"] == "docs-links")
assert "repositoryRef" not in policy["spec"], "the bite needs docs-links as a class policy"
policy["spec"]["shadow"] = True
yaml.safe_dump_all(docs, open(sys.argv[2], "w"), allow_unicode=True)
PY
if out="$("$maku" config validate --config "$tmp/aws-0/config.yaml" "$tmp/bite.yaml" 2>&1)" \
   || ! grep -Eq 'MergePolicy/docs-links: Invalid: class docs-links: mode is the binding'\''s|MergePolicy "docs-links":.*unknown field "shadow"' <<<"$out"; then
  echo "FAIL  a mode on a MergePolicy was not refused (B4):"; sed 's/^/      /' <<<"$out"; fails=$((fails + 1))
else
  echo "ok    a mode on a MergePolicy is refused: MergePolicy/docs-links, B4"
fi
[ "$fails" -eq 0 ] || { echo "$fails failure(s)"; exit 1; }
echo PASS
