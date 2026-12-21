#!/usr/bin/env bash
# Pack the cidi release archives (`cidr release build`): source archives of the
# workspace crates and the cfrg-review script bundle, made deterministically
# from HEAD so downstream deployers consume published releases by version and
# checksum. Promotion adds SHA256SUMS.
set -euo pipefail
: "${CIDR_RELEASE_DIR:?run by cidr release build}"
: "${CIDR_RELEASE_VERSION:?run by cidr release build}"
: "${CIDR_RELEASE_PROGRAM:?run by cidr release build}"
if [ "$CIDR_RELEASE_PROGRAM" != "cidi" ]; then
  echo "CIDR_RELEASE_PROGRAM=$CIDR_RELEASE_PROGRAM names no released program (expected: cidi)" >&2
  exit 1
fi
# No compiler wrapper of the job's environment may touch the release.
export RUSTC_WRAPPER='' RUSTC_WORKSPACE_WRAPPER='' CARGO_BUILD_RUSTC_WRAPPER='' CARGO_BUILD_RUSTC_WORKSPACE_WRAPPER=''
root=$(git rev-parse --show-toplevel)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git -C "$root" archive HEAD | tar -x -C "$work"
export CARGO_TARGET_DIR="$work/target"
for crate in cfrgi cfrg-relay cfrgbridge; do
  crate_version=$(cd "$work" && cargo pkgid -p "$crate" | sed 's/.*#//')
  [ "$crate_version" = "$CIDR_RELEASE_VERSION" ] || { echo "$crate does not say version $CIDR_RELEASE_VERSION (says $crate_version)" >&2; exit 1; }
done
if [ ! -x "$work/contrib/cfrg-review/cfrg-review" ]; then
  echo "contrib/cfrg-review/cfrg-review is missing or not executable" >&2
  exit 1
fi
# The toolchain is part of what the checksum means: say which one made this file.
rustc -vV >&2
commit_ts=$(git -C "$root" log -1 --format=%ct HEAD)
for spec in "cfrgi cfrgi-${CIDR_RELEASE_VERSION}-src.tar.gz" "cfrg-relay cfrg-relay-${CIDR_RELEASE_VERSION}-src.tar.gz" "cfrgbridge cfrgbridge-${CIDR_RELEASE_VERSION}-src.tar.gz"; do
  set -- $spec
  dir_name="$1"
  out_name="$2"
  out="$CIDR_RELEASE_DIR/$out_name"
  git -C "$root" archive --format=tar --mtime="@$commit_ts" --prefix="${dir_name}-${CIDR_RELEASE_VERSION}/" "HEAD:$dir_name" | gzip -n > "$out"
done
out="$CIDR_RELEASE_DIR/cfrg-review-${CIDR_RELEASE_VERSION}.tar.gz"
git -C "$root" archive --format=tar --mtime="@$commit_ts" --prefix="cfrg-review-${CIDR_RELEASE_VERSION}/" "HEAD:contrib/cfrg-review" | gzip -n > "$out"
