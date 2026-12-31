#!/bin/sh
# Install Zig on a Linux runner, for the one job that runs the README's commands
# as a reader would. The checksums are from https://ziglang.org/download/index.json
# and the same as in ci/tools.zig and the Dockerfile.
set -eu

version=0.17.1
case "$(uname -m)" in
  x86_64) sum=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a ;;
  aarch64) sum=a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795 ;;
  *) echo "no Zig checksum for $(uname -m)" >&2; exit 1 ;;
esac

dir="${RUNNER_TEMP:?}/zig"
mkdir -p "$dir"
curl -fsSL -o "$dir/zig.tar.xz" "https://ziglang.org/download/$version/zig-$(uname -m)-linux-$version.tar.xz"
echo "$sum  $dir/zig.tar.xz" | sha256sum -c -
tar -xJf "$dir/zig.tar.xz" -C "$dir" --strip-components=1
echo "$dir" >> "${GITHUB_PATH:?}"
"$dir/zig" version
