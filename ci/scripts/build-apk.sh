#!/bin/sh
# Build and sign the apk for both architectures with a key that exists only
# here: /keys is a tmpfs, and the private half is removed before the step ends.
set -eu

melange keygen /keys/melange.rsa
for arch in x86_64 aarch64; do
  melange build "/in/$arch/melange.yaml" --arch "$arch" --source-dir "/in/$arch" \
    --signing-key /keys/melange.rsa --out-dir /out/packages --runner bubblewrap
done
cp /keys/melange.rsa.pub /out/melange.rsa.pub
rm /keys/melange.rsa

sh /scripts/check-apk.sh /out/packages/*/shieldcn-*.apk > /out/package-check.txt
