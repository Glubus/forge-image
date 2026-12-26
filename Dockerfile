# syntax=docker/dockerfile:1

# Forge release and the Rust toolchain its plugin is built against. A plugin
# matches one exact rustc build: bump RUST_VERSION only to a version the Forge
# release ships a backend for.
ARG FORGE_VERSION=v0.2.4
ARG FORGE_COMMIT=8df6d5b6ec4eaeced5cf2ca24384caf62c3503e9
ARG RUST_VERSION=1.101.0
ARG TARGETARCH

# rustup-init 1.29.3, checked against static.rust-lang.org's SHA-256.
FROM scratch AS rustup-amd64
ADD --checksum=sha256:b1c8cb14e30889e7e2999e6b69e62d9e9b9ffc0f4df8180564d306d9680e6c55 --chmod=755 \
    https://static.rust-lang.org/rustup/archive/1.29.3/x86_64-unknown-linux-gnu/rustup-init /rustup-init

FROM scratch AS rustup-arm64
ADD --checksum=sha256:9f608c142e0e38a78957d0661ba1dfaf0b6fb37184cfaa4b9a0aa57af6184282 --chmod=755 \
    https://static.rust-lang.org/rustup/archive/1.29.3/aarch64-unknown-linux-gnu/rustup-init /rustup-init

FROM rustup-${TARGETARCH} AS rustup

FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS debian

# Toolchain under /usr/local, owned by root. Built once and copied into every
# variant, so a base image refresh does not rebuild Forge.
FROM debian AS toolchain
ARG RUST_VERSION
ENV RUSTUP_HOME=/usr/local/rustup \
    PATH=/usr/local/cargo/bin:$PATH
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates gcc git libc6-dev \
 && rm -rf /var/lib/apt/lists/*
RUN --mount=type=bind,from=rustup,source=/rustup-init,target=/tmp/rustup-init \
    CARGO_HOME=/usr/local/cargo /tmp/rustup-init -y --no-modify-path --profile minimal \
        --default-toolchain "$RUST_VERSION" --component clippy,rustfmt \
        --target "$(uname -m)-unknown-linux-musl" \
 && rustc --version

FROM toolchain AS forge-build
SHELL ["/bin/bash", "-o", "pipefail", "-c"]
ARG FORGE_VERSION
ARG FORGE_COMMIT
ARG RUST_VERSION
# rustc-dev: the compiler crates; llvm-tools: the libLLVM the plugin links to.
# cargo-auditable embeds the dependency list in the binaries, so Trivy and the
# SBOM see Forge's Rust dependencies.
RUN rustup component add --toolchain "$RUST_VERSION" rustc-dev llvm-tools \
 && cargo install --locked --version 0.7.8 --root /usr/local/cargo-auditable cargo-auditable
WORKDIR /src
# Fetch the pinned commit and refuse it unless the release tag still points at it.
RUN git init -q . \
 && git remote add origin https://github.com/0xtlt/forge.git \
 && git fetch -q --depth 1 origin "$FORGE_COMMIT" \
 && git checkout -q FETCH_HEAD \
 && tag_commit="$(git ls-remote origin "refs/tags/$FORGE_VERSION^{}" | cut -f1)" \
 && test "$tag_commit" = "$FORGE_COMMIT" \
 && test "$(git rev-parse HEAD)" = "$FORGE_COMMIT"
# The plugin uses rustc internals, hence RUSTC_BOOTSTRAP on a stable toolchain,
# as upstream's release workflow does.
RUN --mount=type=cache,target=/src/target,sharing=locked \
    --mount=type=cache,target=/root/.cargo/registry,sharing=locked \
    RUSTUP_TOOLCHAIN="$RUST_VERSION" RUSTC_BOOTSTRAP=1 CARGO_INCREMENTAL=0 \
    FORGE_BUILD_TAG="$FORGE_VERSION" FORGE_BUILD_CHANNEL=stable FORGE_BUILD_SHA="$FORGE_COMMIT" \
    PATH="/usr/local/cargo-auditable/bin:$PATH" \
    cargo auditable build --release --locked -p forge-tool -p rustc_codegen_forge \
 && install -D -m 755 target/release/forge /out/forge \
 && install -D -m 644 target/release/librustc_codegen_forge.so /out/librustc_codegen_forge.so \
 && strip --strip-debug /out/forge /out/librustc_codegen_forge.so

# `forge setup` lays out /opt/forge (bin/, backend/ and the plugin's toolchain
# marker) with private permissions; it is then opened read-only to every user.
# Users get their own ~/.forge for the store; forge finds the plugin through
# /opt/forge/bin/../backend. The plugin is mounted outside /tmp because setup
# refuses a plugin under a world-writable directory.
FROM toolchain AS forge-install
RUN --mount=type=bind,from=forge-build,source=/out,target=/mnt/forge \
    FORGE_HOME=/opt/forge FORGE_OFFLINE=1 \
    /mnt/forge/forge setup --backend /mnt/forge/librustc_codegen_forge.so \
 && rm -rf /opt/forge/cache \
 && chmod -R a+rX,go-w /opt/forge

FROM debian AS trixie
ARG FORGE_VERSION
ARG RUST_VERSION
LABEL org.opencontainers.image.title="forge" \
      org.opencontainers.image.description="Forge (Rust compiler backend and build cache) with Rust ${RUST_VERSION}" \
      org.opencontainers.image.version="${FORGE_VERSION}" \
      org.opencontainers.image.licenses="MIT AND (MIT OR Apache-2.0)" \
      org.opencontainers.image.source="https://github.com/Glubus/forge-image"
ENV RUSTUP_HOME=/usr/local/rustup \
    PATH=/opt/forge/bin:/usr/local/cargo/bin:$PATH
# Upgrade first: security fixes published since the base image digest.
RUN apt-get update \
 && apt-get upgrade -y \
 && apt-get install -y --no-install-recommends ca-certificates gcc libc6-dev \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --create-home --uid 1000 --user-group --shell /bin/bash forge \
 && install -d -o forge -g forge /work
COPY --from=forge-install /usr/local/rustup /usr/local/rustup
COPY --from=forge-install /usr/local/cargo /usr/local/cargo
COPY --from=forge-install /opt/forge /opt/forge
USER 1000:1000
WORKDIR /work

FROM cgr.dev/chainguard/wolfi-base@sha256:bfabb3bc945076de490603cd5bd0592c5cc1ae32b5f98450816754a08bd0ab3b AS wolfi
ARG FORGE_VERSION
ARG RUST_VERSION
LABEL org.opencontainers.image.title="forge" \
      org.opencontainers.image.description="Forge (Rust compiler backend and build cache) with Rust ${RUST_VERSION}" \
      org.opencontainers.image.version="${FORGE_VERSION}" \
      org.opencontainers.image.licenses="MIT AND (MIT OR Apache-2.0)" \
      org.opencontainers.image.source="https://github.com/Glubus/forge-image"
ENV RUSTUP_HOME=/usr/local/rustup \
    PATH=/opt/forge/bin:/usr/local/cargo/bin:$PATH
# The base image pins its packages to exact versions in /etc/apk/world, which
# turns `apk upgrade` into a no-op: drop the pins first.
RUN sed -i 's/[<>=~].*//' /etc/apk/world \
 && apk upgrade --no-cache \
 && apk add --no-cache gcc glibc-dev \
 && adduser -D -u 1000 -s /bin/sh forge \
 && install -d -o forge -g forge /work
COPY --from=forge-install /usr/local/rustup /usr/local/rustup
COPY --from=forge-install /usr/local/cargo /usr/local/cargo
COPY --from=forge-install /opt/forge /opt/forge
USER 1000:1000
WORKDIR /work
