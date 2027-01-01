# ── Stage 1: Builder ──────────────────────────────────────────────
# The builder runs on the build machine and cross-compiles for the target, so
# the other architecture needs no emulator.
FROM --platform=$BUILDPLATFORM alpine:3.20@sha256:d9e853e87e55526f6b2917df91a2115c36dd7c696a35be12163d44e6e2a4b6bc AS builder
# Alpine 3.20 packages Zig 0.12, and this project needs 0.17.
# Checksums are from https://ziglang.org/download/index.json
ARG ZIG_VERSION=0.17.1
ARG ZIG_SHA256_X86_64=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a
ARG ZIG_SHA256_AARCH64=a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795
RUN apk add --no-cache curl tar xz && \
    case "$(uname -m)" in \
      x86_64) sum="$ZIG_SHA256_X86_64" ;; \
      aarch64) sum="$ZIG_SHA256_AARCH64" ;; \
      *) echo "no Zig checksum for $(uname -m)" >&2; exit 1 ;; \
    esac && \
    curl -fsSL -o /tmp/zig.tar.xz "https://ziglang.org/download/${ZIG_VERSION}/zig-$(uname -m)-linux-${ZIG_VERSION}.tar.xz" && \
    echo "$sum  /tmp/zig.tar.xz" | sha256sum -c - && \
    tar -xJf /tmp/zig.tar.xz -C /opt && \
    rm /tmp/zig.tar.xz && \
    ln -s /opt/zig-*/zig /usr/local/bin/zig

WORKDIR /src
COPY . .
ARG TARGETARCH
RUN case "$TARGETARCH" in \
      amd64) target=x86_64-linux-musl ;; \
      arm64) target=aarch64-linux-musl ;; \
      *) echo "unsupported architecture: $TARGETARCH" >&2; exit 1 ;; \
    esac && \
    zig build --system zig-pkg -Doptimize=ReleaseSafe "-Dtarget=$target"

# ── Stage 2: Hardened runtime ───────────────────────────────────
FROM scratch
COPY --from=builder /src/zig-out/bin/shieldcn /shieldcn
# Live badges need it: every provider is reached over HTTPS.
COPY --from=builder /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
# License texts for the project and for each part built into the server.
COPY --from=builder /src/LICENSE /LICENSE
COPY --from=builder /src/fonts /fonts
COPY --from=builder /src/licenses /licenses

# No shell, no package manager, non-root
USER 65534:65534
EXPOSE 5335

# Health check endpoint
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD ["/shieldcn", "health"]

ENTRYPOINT ["/shieldcn"]
CMD ["serve", "--host", "0.0.0.0", "--port", "5335"]
