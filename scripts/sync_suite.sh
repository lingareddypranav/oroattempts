#!/usr/bin/env bash
# Pull the latest upstream suite, copy to suites/current.json, regenerate splits.
#
# Idempotent. Warn-and-continue on git pull failures (so this works offline).
#
# Usage: scripts/sync_suite.sh [--mini-size N]

set -euo pipefail

HARNESS_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ORO_DIR="$HARNESS_ROOT/oro"
SUITES_DIR="$HARNESS_ROOT/suites"
SOURCE_REL="data/suites/problem_suite_v3.json"
SOURCE_ABS="$ORO_DIR/$SOURCE_REL"
CURRENT="$SUITES_DIR/current.json"

MINI_ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --mini-size)
      MINI_ARGS+=("--mini-size" "$2")
      shift 2
      ;;
    -h|--help)
      echo "Usage: $0 [--mini-size N]"
      exit 0
      ;;
    *)
      echo "sync_suite: unknown arg: $1" >&2
      exit 2
      ;;
  esac
done

if [ ! -d "$ORO_DIR" ]; then
  echo "sync_suite: $ORO_DIR not found. Run scripts/setup.sh first." >&2
  exit 1
fi

mkdir -p "$SUITES_DIR"

# Try to refresh upstream; warn-and-continue on failure (offline ok).
if [ -d "$ORO_DIR/.git" ]; then
  if (cd "$ORO_DIR" && git pull --ff-only 2>&1); then
    :
  else
    echo "sync_suite: WARNING git pull in $ORO_DIR failed; using cached checkout" >&2
  fi
else
  echo "sync_suite: WARNING $ORO_DIR is not a git checkout; skipping pull" >&2
fi

if [ ! -f "$SOURCE_ABS" ]; then
  echo "sync_suite: upstream suite not found: $SOURCE_ABS" >&2
  echo "  the ORO repo layout may have shifted. Update \$SOURCE_REL in this script." >&2
  exit 1
fi

# Atomic copy
TMP="$CURRENT.tmp"
cp "$SOURCE_ABS" "$TMP"
mv "$TMP" "$CURRENT"

echo "sync_suite: copied $SOURCE_REL -> suites/current.json"

python3 "$HARNESS_ROOT/scripts/split_suite.py" "$CURRENT" "${MINI_ARGS[@]}"
