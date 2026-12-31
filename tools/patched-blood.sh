#!/usr/bin/env bash
# Build or invoke the patched Blood compiler (lseinc/blood@shareable-closures, commit 8604877)
# that makes capture-free fn(...) values Portable + Shareable + Scoped.
#
# Usage:
#   ./tools/patched-blood.sh --build          # build /workspace/blood-patched from /workspace/blood
#   ./tools/patched-blood.sh check            # run blood check with the patched compiler
#   ./tools/patched-blood.sh test             # run blood test with the patched compiler
set -euo pipefail

PATCHED_DIR="${BLOOD_PATCHED_DIR:-/workspace/blood-patched}"
BLOOD_SRC="${BLOOD_SRC_DIR:-/workspace/blood}"
STOCK_TOOLCHAIN="${BLOOD_TOOLCHAIN_DIR:-/workspace/blood-toolchain}"

if [[ "${1:-}" == "--build" ]]; then
  mkdir -p "$PATCHED_DIR/bin" "$PATCHED_DIR/std-store"
  (
    cd "$BLOOD_SRC"
    git fetch origin shareable-closures || true
    git checkout shareable-closures
    blood build --dev blood.drive.main -o "$PATCHED_DIR/bin/blood"
  )
  ln -sfn "$BLOOD_SRC/std" "$PATCHED_DIR/bin/std"
  for x in "$STOCK_TOOLCHAIN"/*; do
    base="$(basename "$x")"
    case "$base" in
      blood|std|std-store) ;;
      *) ln -sfn "$x" "$PATCHED_DIR/bin/$base" ;;
    esac
  done
  rm -rf "$PATCHED_DIR/std-store" && mkdir -p "$PATCHED_DIR/std-store"
  (cd "$BLOOD_SRC" && "$PATCHED_DIR/bin/blood" build --std-store "$PATCHED_DIR/std-store")
  ln -sfn "$PATCHED_DIR/std-store" "$PATCHED_DIR/bin/std-store"
  echo "Built patched Blood compiler at $PATCHED_DIR/bin/blood"
  exit 0
fi

if [[ ! -x "$PATCHED_DIR/bin/blood" ]]; then
  echo "Patched compiler not found at $PATCHED_DIR/bin/blood." >&2
  echo "Run: ./tools/patched-blood.sh --build" >&2
  exit 1
fi

exec "$PATCHED_DIR/bin/blood" "$@"
