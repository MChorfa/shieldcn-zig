#!/bin/sh
# Run every command in the README, and fail if the committed files are not what
# that run produces.
set -eu

# https://github.com/MChorfa/readme-contract
rev=45866e02cd6691830f2fd93b1051bfd1ddead70d

zig build --system zig-pkg -Doptimize=ReleaseSafe
cargo install --locked --git https://github.com/MChorfa/readme-contract --rev "$rev"
SHIELDCN="$PWD/zig-out/bin/shieldcn" readme run
git add -N .
git diff --exit-code
