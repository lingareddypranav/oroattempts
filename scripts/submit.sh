#!/usr/bin/env bash
# Submission gate. Validates the agent, surfaces train+holdout scores, runs
# status.sh, asks for confirmation, then calls `oro submit` (falls back to
# `python -m oro_sdk submit`). Appends to submission/history.jsonl on success.
#
# Usage: scripts/submit.sh <agent_name> [--yes]

set -euo pipefail

HARNESS_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

[ -f "$HARNESS_ROOT/.env" ] && set -a && . "$HARNESS_ROOT/.env" && set +a

usage() {
  echo "Usage: $0 <agent_name> [--yes]" >&2
  exit 2
}

[ $# -lt 1 ] && usage
AGENT_NAME="$1"; shift
AUTO_YES=0
while [ $# -gt 0 ]; do
  case "$1" in
    --yes) AUTO_YES=1; shift ;;
    -h|--help) usage ;;
    *) echo "submit: unknown arg: $1" >&2; usage ;;
  esac
done

AGENT_FILE="$HARNESS_ROOT/agents/$AGENT_NAME.py"
if [ ! -f "$AGENT_FILE" ]; then
  echo "submit: agent not found: $AGENT_FILE" >&2
  exit 1
fi

AGENT_SHA="$(python3 -c "import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())" "$AGENT_FILE")"

# ---- find most recent train + holdout runs matching agent_sha256 ------------
# Match by sha, not filename — so you can rename-and-rerun without staleness.
# Prefer scored runs (skip_reasoning=false) for both train and holdout; fall
# back to skip_reasoning=true if that's all that exists and tell the user.

find_run() {
  # args: <suite> <need_reasoning: 0|1>  →  echoes absolute path or empty
  local suite="$1"
  local need_reasoning="$2"
  python3 - "$HARNESS_ROOT" "$AGENT_SHA" "$suite" "$need_reasoning" <<'PYEOF'
import json, os, sys
from pathlib import Path
root, sha, suite, need = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "1"
results = Path(root) / "results"
if not results.is_dir():
    sys.exit(0)
candidates = []
for d in results.iterdir():
    if not d.is_dir():
        continue
    sf = d / "scores.json"
    if not sf.is_file():
        continue
    try:
        data = json.loads(sf.read_text(encoding="utf-8"))
    except Exception:
        continue
    if data.get("agent_sha256") != sha:
        continue
    if data.get("suite") != suite:
        continue
    if need and data.get("skip_reasoning"):
        continue
    mtime = sf.stat().st_mtime
    candidates.append((mtime, str(d)))
candidates.sort(reverse=True)
if candidates:
    print(candidates[0][1])
PYEOF
}

TRAIN_RUN="$(find_run train 1 || true)"
HOLDOUT_RUN="$(find_run holdout 1 || true)"

if [ -z "${TRAIN_RUN:-}" ]; then
  # allow skip_reasoning fallback only with a warning
  TRAIN_RUN="$(find_run train 0 || true)"
fi
if [ -z "${HOLDOUT_RUN:-}" ]; then
  HOLDOUT_RUN="$(find_run holdout 0 || true)"
fi

if [ -z "${TRAIN_RUN:-}" ]; then
  echo "submit.sh: no train run found for $AGENT_NAME (sha ${AGENT_SHA:0:12}). Run: scripts/run.sh $AGENT_NAME train" >&2
  exit 1
fi
if [ -z "${HOLDOUT_RUN:-}" ]; then
  echo "submit.sh: no holdout run found for $AGENT_NAME (sha ${AGENT_SHA:0:12}). Run: scripts/run.sh $AGENT_NAME holdout" >&2
  exit 1
fi

# ---- static validation ------------------------------------------------------

echo "submit: validating $AGENT_FILE"
if ! bash "$HARNESS_ROOT/scripts/validate.sh" "$AGENT_FILE" "$AGENT_NAME"; then
  echo "submit: validation failed. Do not submit." >&2
  exit 1
fi
echo ""

# ---- read scores ------------------------------------------------------------

read_field() {
  python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(d.get('aggregate',{}).get(sys.argv[2], '') or '')" "$1" "$2"
}
read_skip() {
  python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print('true' if d.get('skip_reasoning') else 'false')" "$1"
}

TRAIN_FINAL="$(read_field "$TRAIN_RUN/scores.json" final_score)"
HOLDOUT_FINAL="$(read_field "$HOLDOUT_RUN/scores.json" final_score)"
TRAIN_OUTCOME="$(read_field "$TRAIN_RUN/scores.json" outcome_score)"
HOLDOUT_OUTCOME="$(read_field "$HOLDOUT_RUN/scores.json" outcome_score)"
TRAIN_SKIP="$(read_skip "$TRAIN_RUN/scores.json")"
HOLDOUT_SKIP="$(read_skip "$HOLDOUT_RUN/scores.json")"

RATIO="-"
if [ -n "$TRAIN_FINAL" ] && [ -n "$HOLDOUT_FINAL" ] && [ "$TRAIN_FINAL" != "0" ]; then
  RATIO="$(python3 -c "t=$TRAIN_FINAL; h=$HOLDOUT_FINAL; print(f'{h/t:.2f}' if t else '-')" 2>/dev/null || echo "-")"
fi

echo "Ready to submit: $AGENT_NAME"
echo "  agent sha:           $AGENT_SHA"
if [ "$TRAIN_SKIP" = "true" ]; then
  echo "  train outcome:       $TRAIN_OUTCOME   (run $(basename "$TRAIN_RUN"))  [skip_reasoning: no final_score]"
else
  echo "  train final_score:   ${TRAIN_FINAL:-?}   (run $(basename "$TRAIN_RUN"))"
fi
if [ "$HOLDOUT_SKIP" = "true" ]; then
  echo "  holdout outcome:     $HOLDOUT_OUTCOME   (run $(basename "$HOLDOUT_RUN"))  [skip_reasoning: no final_score]"
else
  echo "  holdout final_score: ${HOLDOUT_FINAL:-?}   (run $(basename "$HOLDOUT_RUN"))"
fi
echo "  holdout/train:       $RATIO"
echo ""

# nested status panel
bash "$HARNESS_ROOT/scripts/status.sh" || true
echo ""

# ---- confirmation -----------------------------------------------------------

if [ "$AUTO_YES" -ne 1 ]; then
  printf "Submit? [y/N] "
  read -r reply
  case "$reply" in
    y|Y|yes|YES) ;;
    *) echo "submit: aborted."; exit 0 ;;
  esac
fi

# ---- env sanity -------------------------------------------------------------

: "${CHUTES_API_KEY:?submit: CHUTES_API_KEY not set in .env}"
: "${WALLET_NAME:?submit: WALLET_NAME not set in .env}"
: "${WALLET_HOTKEY:?submit: WALLET_HOTKEY not set in .env}"

if [ "$CHUTES_API_KEY" = "your_chutes_api_key_here" ]; then
  echo "submit: CHUTES_API_KEY is still the placeholder. Edit .env." >&2
  exit 1
fi

# ---- stage promoted agent ---------------------------------------------------

mkdir -p "$HARNESS_ROOT/submission"
SUBMITTED="$HARNESS_ROOT/submission/agent.py"
cp "$AGENT_FILE" "$SUBMITTED.tmp"
mv "$SUBMITTED.tmp" "$SUBMITTED"

# ---- invoke submission ------------------------------------------------------

SUBMIT_LOG="$(mktemp)"
trap 'rm -f "$SUBMIT_LOG"' EXIT

run_submit() {
  if command -v oro >/dev/null 2>&1; then
    oro submit \
      --agent-name "$AGENT_NAME" \
      --agent-file "$SUBMITTED" \
      --wallet-name "$WALLET_NAME" \
      --wallet-hotkey "$WALLET_HOTKEY" \
      2>&1 | tee "$SUBMIT_LOG"
    return "${PIPESTATUS[0]}"
  else
    echo "submit: 'oro' not on PATH; falling back to 'python -m oro_sdk'"
    python3 -m oro_sdk submit \
      --agent-name "$AGENT_NAME" \
      --agent-file "$SUBMITTED" \
      --wallet-name "$WALLET_NAME" \
      --wallet-hotkey "$WALLET_HOTKEY" \
      2>&1 | tee "$SUBMIT_LOG"
    return "${PIPESTATUS[0]}"
  fi
}

if ! run_submit; then
  echo ""
  echo "submit: oro CLI exited non-zero. Inspect the output above — agent was NOT recorded in history." >&2
  exit 1
fi

# ---- parse response + append history ----------------------------------------

python3 - \
  "$HARNESS_ROOT" "$AGENT_NAME" "$AGENT_SHA" \
  "$TRAIN_FINAL" "$HOLDOUT_FINAL" \
  "$SUBMIT_LOG" \
  <<'PYEOF'
import json
import re
import sys
from datetime import datetime, timezone
from pathlib import Path

root, name, sha, train_final, holdout_final, log_path = sys.argv[1:7]
log = Path(log_path).read_text(encoding="utf-8", errors="replace")

def pick(patterns):
    for pat in patterns:
        m = re.search(pat, log, re.IGNORECASE)
        if m:
            return m.group(1).strip()
    return None

version_id = pick([
    r"version[_\s-]*id[^A-Za-z0-9]*([A-Za-z0-9_-]{8,})",
    r"\"version_id\"\s*:\s*\"([^\"]+)\"",
])
next_allowed = pick([
    r"next[_\s-]*allowed[_\s-]*at[^A-Za-z0-9]*([0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9:]+[Z+0-9:]*)",
    r"\"next_allowed_at\"\s*:\s*\"([^\"]+)\"",
])
admission = pick([
    r"admission[_\s-]*status[^A-Za-z]*([A-Z_]+)",
    r"\"admission_status\"\s*:\s*\"([^\"]+)\"",
])

if admission and admission.upper() != "ACCEPTED":
    print(f"submit: admission_status={admission}; not appending to history.", file=sys.stderr)
    sys.exit(2)

def f_or_none(s):
    try:
        return float(s) if s not in ("", "None", "null") else None
    except ValueError:
        return None

record = {
    "timestamp": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "agent_name": name,
    "agent_sha256": sha,
    "version_id": version_id,
    "next_allowed_at": next_allowed,
    "train_final": f_or_none(train_final),
    "holdout_final": f_or_none(holdout_final),
    "admission_status": admission or "UNKNOWN",
}

history = Path(root) / "submission" / "history.jsonl"
history.parent.mkdir(parents=True, exist_ok=True)

line = json.dumps(record, ensure_ascii=False) + "\n"
tmp = history.with_suffix(".jsonl.tmp")
existing = history.read_text(encoding="utf-8") if history.exists() else ""
tmp.write_text(existing + line, encoding="utf-8")
tmp.replace(history)

print()
print(f"Submitted: {name}")
print(f"  version_id:        {version_id or '(not captured — inspect logs)'}")
print(f"  admission_status:  {admission or '(not captured)'}")
if next_allowed:
    print(f"  next_allowed_at:   {next_allowed}")
    try:
        ts = datetime.fromisoformat(next_allowed.rstrip("Z"))
        if ts.tzinfo is None:
            ts = ts.replace(tzinfo=timezone.utc)
        delta = ts - datetime.now(timezone.utc)
        secs = int(delta.total_seconds())
        if secs > 0:
            h, m = secs // 3600, (secs % 3600) // 60
            print(f"  (cooldown:         {h}h {m}m)")
    except ValueError:
        pass
print(f"  (saved to submission/history.jsonl)")
PYEOF
