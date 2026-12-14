# forge-image

Container images for [Forge](https://github.com/0xtlt/forge), the Rust compiler backend and build cache, built from source.

Each image holds `forge`, its codegen plugin for the stable Rust the Forge release ships a plugin for (`RUST_VERSION` in the [`Dockerfile`](Dockerfile)), the Rust toolchain (`rustc`, `cargo`, `clippy`, `rustfmt`, the static musl target for the image's architecture) and a C linker. Images are published for `linux/amd64` and `linux/arm64` on Docker Hub (`glubus0/forge`) and GHCR (`ghcr.io/glubus/forge`).

## Tags

| Tag | Base |
|---|---|
| `0.2.0-wolfi`, `0.2-wolfi`, `wolfi`, `0.2.0`, `0.2`, `latest` | [Wolfi](https://github.com/wolfi-dev): no known CVEs at build time |
| `0.2.0-trixie`, `0.2-trixie`, `trixie` | Debian 13 slim, for builds that need Debian packages |
| `0.2.0-<variant>-YYYYMMDD-<commit>` | Snapshot of one build, never overwritten |

The Debian image carries Debian's unfixed CVEs (about 1,350 on 2026-12-14, nearly all in kernel headers and binutils, none with a fix available); prefer Wolfi unless you need `apt`.

There is no Alpine image: the Forge plugin only loads in a glibc `rustc` (`NATIVE_HOSTS` in Forge's `crates/forge-tool/src/wrapper.rs`). On a musl host Forge compiles everything with LLVM. Wolfi is the apk-based, minimal alternative that has glibc. To produce Alpine-compatible binaries, build for the musl target below.

## Usage

```sh
docker run --rm -v "$PWD:/work" -u "$(id -u):$(id -g)" -e HOME=/tmp glubus0/forge forge build --release
```

As a build stage, shipping a static binary:

```dockerfile
FROM glubus0/forge:0.2.0 AS build
COPY --chown=1000:1000 . .
RUN forge build --release --locked --target x86_64-unknown-linux-musl

FROM scratch
COPY --from=build /work/target/x86_64-unknown-linux-musl/release/app /app
USER 65534:65534
ENTRYPOINT ["/app"]
```

Use `aarch64-unknown-linux-musl` on arm64. Set `FORGE_NO_LLVM_FALLBACK=1` to make a build fail instead of falling back to LLVM.

The images run as user `forge` (`1000:1000`) in `/work`. The toolchain and `/opt/forge` belong to root and are read-only for that user; Cargo's registry and Forge's store live in `$HOME`. To add a target or component, switch to root in your own image:

```dockerfile
USER root
RUN rustup target add wasm32-unknown-unknown
USER 1000:1000
```

## Verification

Images are signed with [cosign](https://github.com/sigstore/cosign) (keyless, from this repository's workflow on `main`) and carry an SBOM and SLSA provenance attestation.

```sh
cosign verify glubus0/forge:latest \
  --certificate-identity https://github.com/Glubus/forge-image/.github/workflows/image.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
docker buildx imagetools inspect glubus0/forge:latest --format '{{json .SBOM}}'
```

## How it is built

- Forge is fetched at a pinned commit, and the build stops unless the release tag still points at it. `rustup-init` is checked against its SHA-256 and base images are pinned by digest.
- Each image is pushed untagged, then the exact digest is pulled back and tested before it gets a tag ([`test/smoke.sh`](test/smoke.sh)): `forge doctor`, then a crate with a dependency is built, tested and run, for glibc and static musl, as `forge`, as root and as an arbitrary user, with the LLVM fallback turned off.
- OS packages are upgraded at build time, and an OS package vulnerability with a fix available, whatever its severity, blocks publishing. Forge is built with `cargo auditable`, so Trivy also reports its Rust dependencies; those are not gated, since only a Forge release can change them. Exceptions go in [`.trivyignore.yaml`](.trivyignore.yaml), each with an expiry date. Hadolint, ShellCheck and Trivy (misconfigurations, vulnerabilities, secrets) run on every change, and results go to GitHub code scanning.
- Images are rebuilt every week to pick up base image and package fixes. Dependabot keeps base image digests and actions up to date.
- A daily workflow opens a pull request when Forge publishes a release. [`scripts/update-forge.sh`](scripts/update-forge.sh) takes the release's commit and Rust version from its `manifest.json`, after checking its signature against the key pinned in [`keys/forge_allowed_signers`](keys/forge_allowed_signers).

Build locally:

```sh
docker build --target wolfi -t forge:wolfi .
docker run --rm -v "$PWD/test:/test:ro" forge:wolfi sh /test/smoke.sh
```

To move to a given Forge release by hand: `scripts/update-forge.sh v0.2.0`.

## Publishing setup

The workflow needs the repository secrets `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN` (a Docker Hub access token with read and write access). GHCR uses the workflow's `GITHUB_TOKEN`. For the release pull requests, allow GitHub Actions to create pull requests (Settings → Actions → General → Workflow permissions).

## License

This repository is MIT-licensed. Forge is MIT or Apache-2.0.
