#!/bin/sh
# Run every command in the README, and fail if the committed files are not what
# that run produces.
set -eu

# https://github.com/MChorfa/readme-contract
rev=1bb09d38471de9cef8e9dbeec07b7a7dec024b2e

zig build --system zig-pkg -Doptimize=ReleaseSafe
cargo install --locked --git https://github.com/MChorfa/readme-contract --rev "$rev"
SHIELDCN="$PWD/zig-out/bin/shieldcn" readme run
git add -N .
git diff --exit-code
