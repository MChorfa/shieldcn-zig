#!/bin/sh
# Keyless signature over one image digest. A tag can move after it is checked,
# so a reference without a digest is refused.
set -eu

case "$IMAGE_REF" in
  *@sha256:*) ;;
  *) echo "refusing to sign a reference without a digest: $IMAGE_REF" >&2; exit 1 ;;
esac

printf '%s' "$REGISTRY_TOKEN" |
  cosign login "${IMAGE_REF%%/*}" --username "$REGISTRY_USER" --password-stdin
cosign sign --yes "$IMAGE_REF"
echo "signed $IMAGE_REF"
