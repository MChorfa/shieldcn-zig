#!/bin/sh
# Install Zig on a Linux runner, for the one job that runs the README's commands
# as a reader would. The checksums are from https://ziglang.org/download/index.json
# and the same as in ci/tools.zig and the Dockerfile.
set -eu

version=0.16.0
case "$(uname -m)" in
  x86_64) sum=70e49664a74374b48b51e6f3fdfbf437f6395d42509050588bd49abe52ba3d00 ;;
  aarch64) sum=ea4b09bfb22ec6f6c6ceac57ab63efb6b46e17ab08d21f69f3a48b38e1534f17 ;;
  *) echo "no Zig checksum for $(uname -m)" >&2; exit 1 ;;
esac

dir="${RUNNER_TEMP:?}/zig"
mkdir -p "$dir"
curl -fsSL -o "$dir/zig.tar.xz" "https://ziglang.org/download/$version/zig-$(uname -m)-linux-$version.tar.xz"
echo "$sum  $dir/zig.tar.xz" | sha256sum -c -
tar -xJf "$dir/zig.tar.xz" -C "$dir" --strip-components=1
echo "$dir" >> "${GITHUB_PATH:?}"
"$dir/zig" version
