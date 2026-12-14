#!/bin/sh
# Points the Dockerfile at a Forge release (default: the latest), taking its
# commit and Rust version from the release's signed manifest.json.
# Prints the release tag if the Dockerfile changed, nothing if it was current.
set -eu
cd "$(dirname "$0")/.."

repo=0xtlt/forge
fail() { echo "update-forge: $*" >&2; exit 1; }

if [ $# -gt 0 ]; then
    tag=$1
else
    tag=$(curl -fsSL ${GH_TOKEN:+-H "Authorization: Bearer $GH_TOKEN"} \
        "https://api.github.com/repos/$repo/releases/latest" | jq -r .tag_name)
fi
case $tag in
    v[0-9]*.[0-9]*.[0-9]*) ;;
    *) fail "unexpected release tag '$tag'" ;;
esac
case $tag in *[!0-9A-Za-z.-]*) fail "unexpected release tag '$tag'" ;; esac
[ "$tag" != "$(sed -n 's/^ARG FORGE_VERSION=//p' Dockerfile)" ] || exit 0

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
for file in manifest.json manifest.json.sig; do
    curl -fsSL -o "$work/$file" "https://github.com/$repo/releases/download/$tag/$file"
done
ssh-keygen -Y verify -f keys/forge_allowed_signers -I releases@forge.prismsdk.dev -n file \
    -s "$work/manifest.json.sig" < "$work/manifest.json" >&2

# The signed version must be the tag asked for, or an older signed manifest
# could be served under a new tag.
[ "$(jq -r .version "$work/manifest.json")" = "$tag" ] || fail "manifest.json is not $tag's"
commit=$(jq -r .git_sha "$work/manifest.json")
rust=$(jq -r .rustc_toolchain "$work/manifest.json")
case $commit in *[!0-9a-f]*) fail "unexpected commit '$commit'" ;; esac
[ ${#commit} -eq 40 ] || fail "unexpected commit '$commit'"
case $rust in
    [0-9]*.[0-9]*.[0-9]*) ;;
    *) fail "unexpected Rust version '$rust'" ;;
esac
case $rust in *[!0-9.]*) fail "unexpected Rust version '$rust'" ;; esac

sed -i \
    -e "s/^ARG FORGE_VERSION=.*/ARG FORGE_VERSION=$tag/" \
    -e "s/^ARG FORGE_COMMIT=.*/ARG FORGE_COMMIT=$commit/" \
    -e "s/^ARG RUST_VERSION=.*/ARG RUST_VERSION=$rust/" \
    Dockerfile
echo "$tag"
