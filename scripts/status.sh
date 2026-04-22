#!/usr/bin/env bash
# Single command that answers "should I submit right now?"
#
# Fetches the public leaderboard/top/race endpoints (no auth), reads our local
# submission history, and prints a two-panel summary. Degrades gracefully
# when offline — never blocks.
#
# Usage: scripts/status.sh

set -euo pipefail

HARNESS_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
API_BASE="${ORO_API_URL:-https://api.oroagents.com}"
HISTORY="$HARNESS_ROOT/submission/history.jsonl"

# Portable ISO-8601 UTC timestamp for "now"
now_iso() {
  if date -u -Iseconds >/dev/null 2>&1; then
    date -u -Iseconds | sed 's/+00:00$/Z/'
  else
    date -u "+%Y-%m-%dT%H:%M:%SZ"
  fi
}

# GET with hard timeout. Echoes body on success, prints nothing on failure and returns non-zero.
fetch() {
  local url="$1"
  local body
  body="$(curl -fsS --max-time 8 "$url" 2>/dev/null)" || return 1
  printf '%s' "$body"
}

online=1
TOP_JSON=""
RACE_JSON=""
BOARD_JSON=""

if ! TOP_JSON="$(fetch "$API_BASE/v1/public/top")"; then online=0; fi
if ! RACE_JSON="$(fetch "$API_BASE/v1/public/races/current")"; then online=0; fi
if ! BOARD_JSON="$(fetch "$API_BASE/v1/public/leaderboard?score_type=qualifying&limit=5")"; then online=0; fi

echo "ORO race status"
if [ "$online" -eq 0 ]; then
  echo "  (network unavailable — $API_BASE unreachable)"
else
  # Defensive jq: use // empty so missing fields don't propagate literal "null"
  phase="$(printf '%s' "$RACE_JSON" | jq -r '.phase // .status // empty')"
  closes_at="$(printf '%s' "$RACE_JSON" | jq -r '.closes_at // .qualifying_closes_at // .ends_at // empty')"
  incumbent_score="$(printf '%s' "$TOP_JSON" | jq -r '.final_score // .score // .agent.final_score // empty')"
  incumbent_name="$(printf '%s' "$TOP_JSON" | jq -r '.agent_name // .name // .agent.agent_name // empty')"

  phase_line="${phase:-unknown}"
  if [ -n "$closes_at" ]; then
    phase_line="$phase_line (closes $closes_at)"
  fi
  echo "  phase:              $phase_line"

  if [ -n "$incumbent_score" ]; then
    # qualifying bar = 97.5% of incumbent
    bar="$(python3 -c "import sys; s=float(sys.argv[1]); print(f'{s*0.975:.4f}')" "$incumbent_score" 2>/dev/null || echo "")"
    echo "  incumbent:          ${incumbent_name:-?} (final_score=$incumbent_score)"
    if [ -n "$bar" ]; then
      echo "  qualifying bar:     $bar  (97.5% of incumbent)"
    fi
  else
    echo "  incumbent:          (no top agent reported)"
  fi

  top5="$(printf '%s' "$BOARD_JSON" | \
    jq -r '(.leaderboard // .items // .data // .) | .[0:5] | map("\(.agent_name // .name // "?") \(.final_score // .score // "?")") | join(", ")' 2>/dev/null || echo "")"
  if [ -n "$top5" ] && [ "$top5" != "null" ]; then
    echo "  top 5:              $top5"
  fi
fi

echo ""
echo "My status"

if [ ! -f "$HISTORY" ] || [ ! -s "$HISTORY" ]; then
  echo "  last submission:    (none yet)"
  echo "  cooldown:           -"
  echo "  last scores:        -"
  exit 0
fi

last="$(tail -n 1 "$HISTORY")"
ts="$(printf '%s' "$last" | jq -r '.timestamp // empty')"
name="$(printf '%s' "$last" | jq -r '.agent_name // empty')"
next_allowed="$(printf '%s' "$last" | jq -r '.next_allowed_at // empty')"
train="$(printf '%s' "$last" | jq -r '.train_final // empty')"
holdout="$(printf '%s' "$last" | jq -r '.holdout_final // empty')"

echo "  last submission:    ${name:-?}  (${ts:-?})"

if [ -n "$next_allowed" ]; then
  python3 - "$next_allowed" <<'PYEOF'
import sys
from datetime import datetime, timezone

raw = sys.argv[1].strip().rstrip("Z")
try:
    # Accept both "...Z" and "...+00:00"
    ts = datetime.fromisoformat(raw)
    if ts.tzinfo is None:
        ts = ts.replace(tzinfo=timezone.utc)
except ValueError:
    print("  cooldown remaining: ?")
    sys.exit(0)

delta = ts - datetime.now(timezone.utc)
secs = int(delta.total_seconds())
if secs <= 0:
    print("  cooldown remaining: 0 (ready to submit)")
else:
    h = secs // 3600
    m = (secs % 3600) // 60
    print(f"  cooldown remaining: {h}h {m}m")
PYEOF
else
  echo "  cooldown remaining: ?"
fi

if [ -n "$train" ] && [ -n "$holdout" ] && [ "$train" != "null" ] && [ "$holdout" != "null" ]; then
  ratio="$(python3 -c "import sys; t=float(sys.argv[1]); h=float(sys.argv[2]); print('-' if t==0 else f'{h/t:.2f}')" "$train" "$holdout" 2>/dev/null || echo "-")"
  echo "  last scores:        train $train  |  holdout $holdout  (holdout/train $ratio)"
else
  echo "  last scores:        (missing from last record)"
fi
