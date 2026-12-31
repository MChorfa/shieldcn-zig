#!/bin/sh
# Publish a release candidate and then a release to the throwaway registry, and
# ask it for both architectures. Only the release may move `latest`.
set -eu

die() {
  echo "$1" >&2
  exit 1
}

get() {
  wget -qO /tmp/index.json \
    --header 'Accept: application/vnd.oci.image.index.v1+json' \
    "http://registry.localhost:5000/v2/shieldcn/manifests/$1" 2>/dev/null
}

both() {
  get "$1" || die "$1: not in the registry"
  for arch in amd64 arm64; do
    grep -q "\"architecture\": *\"$arch\"" /tmp/index.json || die "$1: no $arch image"
  done
  echo "$1: amd64 and arm64" >> /out/publish-check.txt
}

version=$(basename /pkg/packages/x86_64/shieldcn-*.apk .apk)
version=${version#shieldcn-}
version=${version%-r*}

if TAG=v99.0.0 sh /scripts/publish.sh; then die "a tag that is not the package version was published"; fi
if get v99.0.0; then die "a refused tag reached the registry"; fi

TAG=v$version-rc.1 sh /scripts/publish.sh
ref=$(cat /out/image-ref.txt)
both "${ref#*@}"
both "v$version-rc.1"
if get latest; then die "a release candidate moved latest"; fi

TAG=v$version sh /scripts/publish.sh
both "v$version"
both latest
cat /out/publish-check.txt
