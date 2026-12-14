#!/bin/sh
# Runs inside the image: proves rustc loads the Forge plugin and that what it
# compiles runs, for the host's glibc target and the static musl target.
set -eu

# Fail instead of silently compiling with LLVM.
export FORGE_NO_LLVM_FALLBACK=1

forge --version
forge doctor

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
cargo new -q --vcs none smoke
cd smoke
cat >> Cargo.toml <<'TOML'
itoa = "1"
TOML
cat > src/main.rs <<'RS'
fn answer() -> u64 {
    std::hint::black_box(41) + 1
}

fn main() {
    std::panic::set_hook(Box::new(|_| {}));
    assert!(std::panic::catch_unwind(|| panic!("unwind")).is_err());
    let mut buf = itoa::Buffer::new();
    println!("forge-image-smoke-{}", buf.format(answer()));
}

#[test]
fn answer_is_42() {
    assert_eq!(answer(), 42);
}
RS

expect=forge-image-smoke-42
musl="$(uname -m)-unknown-linux-musl"

forge build --release
test "$(target/release/smoke)" = "$expect"

forge test --release

# A static musl binary: it only runs here if nothing is linked dynamically.
forge build --release --target "$musl"
test "$("target/$musl/release/smoke")" = "$expect"

# Same build from a clean target/: served from the store.
rm -rf target
forge build --release
test "$(target/release/smoke)" = "$expect"

echo "smoke OK ($(id -un), $musl)"
