# ── Stage 1: Builder ──────────────────────────────────────────────
FROM alpine:3.20 AS builder
# Alpine 3.20 packages Zig 0.12, and this project needs 0.16.
ARG ZIG_VERSION=0.16.0
RUN apk add --no-cache curl tar xz && \
    curl -fsSL "https://ziglang.org/download/${ZIG_VERSION}/zig-$(uname -m)-linux-${ZIG_VERSION}.tar.xz" | tar -xJ -C /opt && \
    ln -s /opt/zig-*/zig /usr/local/bin/zig

WORKDIR /src
COPY . .
RUN zig build --system zig-pkg -Doptimize=ReleaseFast "-Dtarget=$(uname -m)-linux-musl"

# ── Stage 2: Hardened runtime ───────────────────────────────────
FROM scratch
COPY --from=builder /src/zig-out/bin/shieldcn /shieldcn
# License texts for the embedded fonts.
COPY --from=builder /src/fonts /fonts

# No shell, no package manager, non-root
USER 65534:65534
EXPOSE 5335

# Health check endpoint
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD ["/shieldcn", "health"]

ENTRYPOINT ["/shieldcn"]
CMD ["serve", "--host", "0.0.0.0", "--port", "5335"]
