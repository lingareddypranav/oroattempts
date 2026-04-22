#!/usr/bin/env bash
# Create a new agent variant from agents/baseline.py.
#
# Usage: scripts/new_agent.sh <name>
#   <name>: alphanumeric, underscore, hyphen. Non-empty.

set -euo pipefail

HARNESS_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AGENTS_DIR="$HARNESS_ROOT/agents"
BASELINE="$AGENTS_DIR/baseline.py"

if [ $# -ne 1 ]; then
  echo "Usage: $0 <name>" >&2
  exit 2
fi

NAME="$1"

if ! [[ "$NAME" =~ ^[A-Za-z0-9_-]+$ ]]; then
  echo "new_agent: invalid name '$NAME' (alphanumeric, underscore, hyphen only)" >&2
  exit 2
fi

if [ ! -f "$BASELINE" ]; then
  echo "new_agent: $BASELINE not found. Run scripts/setup.sh first." >&2
  exit 1
fi

TARGET="$AGENTS_DIR/$NAME.py"
if [ -e "$TARGET" ]; then
  echo "new_agent: $TARGET already exists; refusing to overwrite." >&2
  exit 1
fi

cp "$BASELINE" "$TARGET"

echo "new_agent: created $TARGET"
echo "  interface: def agent_main(problem_data: Dict) -> List[Dict]"
echo "  next:      edit it, then scripts/run.sh $NAME mini --skip-reasoning"
