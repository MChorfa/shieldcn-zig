#!/bin/sh
# Install the one Dagger CLI version the workflows use, on a Linux runner.
# The tarball must match the SHA-256 GitHub reports for the release asset, and
# the engine image is pinned by digest. Change all four together with
# engineVersion in dagger.json.
set -eu

version=0.21.12
engine=sha256:b4a1a7b7b663e0da98d7f4c675762d40d78d7e507a5756c4f1015a0e1dd6380a
case "$(uname -m)" in
  x86_64) arch=amd64 sum=1c8a2949b461c488506e5e668d6e3a0ff3b90ad588fb151f9a8fe77845bc9d7f ;;
  aarch64) arch=arm64 sum=922a6644d91f1e0db6d86bd3ffd6d4ffe9624c1b776d780198dbd5f4fcb2cf9f ;;
  *) echo "no Dagger checksum for $(uname -m)" >&2; exit 1 ;;
esac

dir="${RUNNER_TEMP:?}/dagger"
mkdir -p "$dir"
curl -fsSL -o "$dir/dagger.tar.gz" \
  "https://github.com/dagger/dagger/releases/download/v$version/dagger_v${version}_linux_$arch.tar.gz"
echo "$sum  $dir/dagger.tar.gz" | sha256sum -c -
tar -xzf "$dir/dagger.tar.gz" -C "$dir" dagger

echo "$dir" >> "${GITHUB_PATH:?}"
echo "_EXPERIMENTAL_DAGGER_RUNNER_HOST=docker-image://registry.dagger.io/engine:v$version@$engine" \
  >> "${GITHUB_ENV:?}"
"$dir/dagger" version
