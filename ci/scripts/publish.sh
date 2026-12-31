#!/bin/sh
# Push the multi-arch image under TAG, and lay out the release files. `latest`
# follows too, except for a pre-release such as v1.2.3-rc.1.
# REPO and TAG are set by the pipeline. The registry login is optional, and what
# it writes stays on the tmpfs at DOCKER_CONFIG.
set -eu

case "$TAG" in
  v[0-9]*) ;;
  *) echo "tag must look like v1.2.3, got: $TAG" >&2; exit 1 ;;
esac
# The packages carry their own version. v1.2.3 and v1.2.3-rc.1 both need 1.2.3.
version=${TAG#v}
version=${version%%-*}
for arch in x86_64 aarch64; do
  set -- "/pkg/packages/$arch/shieldcn-$version-r"[0-9]*.apk
  [ -f "$1" ] || { echo "$TAG: the $arch package is not version $version, see melange.yaml" >&2; exit 1; }
done
# Registries want lower-case repository names.
REPO=$(printf '%s' "$REPO" | tr '[:upper:]' '[:lower:]')

if [ -n "${REGISTRY_USER:-}" ]; then
  printf '%s' "$REGISTRY_TOKEN" |
    apko login "${REPO%%/*}" --username "$REGISTRY_USER" --password-stdin
fi

set -- "$REPO:$TAG"
case "$TAG" in
  *-*) ;;
  *) set -- "$@" "$REPO:latest" ;;
esac
apko publish /cfg/apko.yaml "$@" --arch amd64,arm64 \
  --repository-append /pkg/packages --keyring-append /pkg/melange.rsa.pub --sbom=false \
  > /out/image-ref.txt
grep -q '@sha256:' /out/image-ref.txt

mkdir -p /out/release-assets
for apk in /pkg/packages/*/*.apk; do
  # Both architectures produce the same file name, and release assets are flat.
  arch=$(basename "$(dirname "$apk")")
  cp "$apk" "/out/release-assets/$(basename "$apk" .apk)-$arch.apk"
done
cp /pkg/melange.rsa.pub /out/release-assets/
cp -R /pkg/packages /pkg/melange.rsa.pub /pkg/package-check.txt /out/
