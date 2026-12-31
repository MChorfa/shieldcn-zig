#!/bin/sh
# Fail unless each apk holds a static shieldcn binary and the licence texts.
set -eu

die() {
  echo "$apk: $1" >&2
  exit 1
}

[ "$#" -eq 2 ] || { echo "expected one apk per architecture, got $#" >&2; exit 1; }
for apk in "$@"; do
  dir=$(mktemp -d)
  tar -xzf "$apk" -C "$dir"
  bin=$dir/usr/bin/shieldcn
  [ -x "$bin" ] || die "usr/bin/shieldcn is missing"
  for f in LICENSE Geist-OFL.txt Inter-OFL.txt developer-icons.txt musl.txt zig.txt zigimg.txt; do
    [ -s "$dir/usr/share/licenses/shieldcn/$f" ] || die "licence $f is missing"
  done
  echo "== $apk"
  (cd "$dir" && find usr -type f | sort)
  readelf -h "$bin" | grep 'Machine:'
  readelf -d "$bin" | grep 'There is no dynamic section' || die "binary has a dynamic section"
  if readelf -l "$bin" | grep -q INTERP; then die "binary asks for a program interpreter"; fi
done
