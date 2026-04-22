#!/usr/bin/env bash
# Run an agent against a suite inside the ORO sandbox, parse results into scores.json.
#
# Usage:
#   scripts/run.sh <agent_name> <suite> [--skip-reasoning] [--model MODEL] [--smoke]
#
#   <suite>: mini | train | holdout | full
#   --model MODEL:   overrides SANDBOX_MODEL for this run
#   --skip-reasoning: skips LLM judge (cheaper; final_score will be null)
#   --smoke:         run only the first problem of the suite (setup verification)

set -euo pipefail

HARNESS_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

[ -f "$HARNESS_ROOT/.env" ] && set -a && . "$HARNESS_ROOT/.env" && set +a

usage() {
  echo "Usage: $0 <agent_name> <suite: mini|train|holdout|full> [--skip-reasoning] [--model MODEL] [--smoke]" >&2
  exit 2
}

[ $# -lt 2 ] && usage

AGENT_NAME="$1"; shift
SUITE_NAME="$1"; shift
SKIP_REASONING=0
SMOKE=0
MODEL="${SANDBOX_MODEL:-deepseek-ai/DeepSeek-V3.2-TEE}"

while [ $# -gt 0 ]; do
  case "$1" in
    --skip-reasoning) SKIP_REASONING=1; shift ;;
    --smoke)          SMOKE=1; shift ;;
    --model)          MODEL="$2"; shift 2 ;;
    -h|--help)        usage ;;
    *) echo "run: unknown arg: $1" >&2; usage ;;
  esac
done

AGENT_FILE="$HARNESS_ROOT/agents/$AGENT_NAME.py"
if [ ! -f "$AGENT_FILE" ]; then
  echo "run: agent not found: $AGENT_FILE" >&2
  exit 1
fi

case "$SUITE_NAME" in
  mini)    SUITE_FILE="$HARNESS_ROOT/suites/mini.json" ;;
  train)   SUITE_FILE="$HARNESS_ROOT/suites/train.json" ;;
  holdout) SUITE_FILE="$HARNESS_ROOT/suites/holdout.json" ;;
  full)    SUITE_FILE="$HARNESS_ROOT/suites/current.json" ;;
  *) echo "run: unknown suite '$SUITE_NAME' (mini|train|holdout|full)" >&2; exit 2 ;;
esac
if [ ! -f "$SUITE_FILE" ]; then
  echo "run: suite file missing: $SUITE_FILE" >&2
  echo "     run scripts/sync_suite.sh first." >&2
  exit 1
fi

ORO_DIR="$HARNESS_ROOT/oro"
if [ ! -d "$ORO_DIR" ]; then
  echo "run: $ORO_DIR not found. Run scripts/setup.sh first." >&2
  exit 1
fi

# ---- compute run_id and paths ------------------------------------------------

TS="$(date +%Y%m%d_%H%M)"
RUN_ID="${TS}_${AGENT_NAME}_${SUITE_NAME}"
[ "$SMOKE" -eq 1 ] && RUN_ID="${RUN_ID}_smoke"

RUN_DIR="$HARNESS_ROOT/results/$RUN_ID"
if [ -e "$RUN_DIR" ]; then
  # collision within the same minute — suffix with seconds
  RUN_ID="${RUN_ID}_$(date +%S)"
  RUN_DIR="$HARNESS_ROOT/results/$RUN_ID"
fi
mkdir -p "$RUN_DIR"

# Staging dir under oro/ so docker-compose's working-dir mount picks it up
STAGE_REL=".harness_tmp/$RUN_ID"
STAGE_ABS="$ORO_DIR/$STAGE_REL"
mkdir -p "$STAGE_ABS"

cleanup() { rm -rf "$STAGE_ABS" 2>/dev/null || true; }
trap cleanup EXIT

# Copy agent into stage
STAGE_AGENT="$STAGE_ABS/agent.py"
cp "$AGENT_FILE" "$STAGE_AGENT"

# Build the effective suite file (smoke = 1 problem)
STAGE_SUITE="$STAGE_ABS/suite.json"
if [ "$SMOKE" -eq 1 ]; then
  python3 - "$SUITE_FILE" "$STAGE_SUITE" <<'PYEOF'
import json, sys
src, dst = sys.argv[1], sys.argv[2]
with open(src, "r", encoding="utf-8") as f:
    data = json.load(f)
container = None
if isinstance(data, dict):
    for k in ("problems", "data", "items", "suite"):
        if k in data and isinstance(data[k], list):
            container = k
            items = data[k]
            break
    else:
        raise SystemExit("smoke: unrecognized suite dict shape")
else:
    items = data
if not items:
    raise SystemExit("smoke: suite is empty")
one = items[:1]
if container:
    payload = dict(data)
    payload[container] = one
else:
    payload = one
with open(dst, "w", encoding="utf-8") as f:
    json.dump(payload, f, ensure_ascii=False, indent=2)
PYEOF
else
  cp "$SUITE_FILE" "$STAGE_SUITE"
fi

# ---- count problems (for cost estimate) --------------------------------------

N_PROBLEMS="$(python3 - "$STAGE_SUITE" <<'PYEOF'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    data = json.load(f)
if isinstance(data, dict):
    for k in ("problems", "data", "items", "suite"):
        if k in data and isinstance(data[k], list):
            print(len(data[k])); break
    else:
        print(0)
else:
    print(len(data))
PYEOF
)"

# ---- sha256s -----------------------------------------------------------------

AGENT_SHA="$(python3 -c "import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())" "$AGENT_FILE")"
SUITE_SHA="$(python3 -c "import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())" "$SUITE_FILE")"

# ---- write run.meta ----------------------------------------------------------

STARTED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
STARTED_EPOCH="$(date +%s)"

cat > "$RUN_DIR/run.meta.tmp" <<EOF
run_id: $RUN_ID
agent_name: $AGENT_NAME
agent_path: $AGENT_FILE
agent_sha256: $AGENT_SHA
suite: $SUITE_NAME
suite_path: $SUITE_FILE
suite_sha256: $SUITE_SHA
model: $MODEL
skip_reasoning: $([ $SKIP_REASONING -eq 1 ] && echo true || echo false)
smoke: $([ $SMOKE -eq 1 ] && echo true || echo false)
started_at: $STARTED_AT
num_problems: $N_PROBLEMS
EOF
mv "$RUN_DIR/run.meta.tmp" "$RUN_DIR/run.meta"

# ---- invoke sandbox ----------------------------------------------------------

DOCKER_ARGS=(
  --agent-file "$STAGE_REL/agent.py"
  --problem-file "$STAGE_REL/suite.json"
)
[ "$SKIP_REASONING" -eq 1 ] && DOCKER_ARGS+=(--skip-reasoning)

echo "run: starting $RUN_ID"
echo "  agent:        $AGENT_NAME  (sha ${AGENT_SHA:0:12})"
echo "  suite:        $SUITE_NAME  ($N_PROBLEMS problems, sha ${SUITE_SHA:0:12})"
echo "  model:        $MODEL"
echo "  skip_reasoning: $([ $SKIP_REASONING -eq 1 ] && echo true || echo false)"
echo ""

DOCKER_RC=0
(
  cd "$ORO_DIR"
  SANDBOX_MODEL="$MODEL" docker compose run --rm test "${DOCKER_ARGS[@]}"
) || DOCKER_RC=$?

FINISHED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
FINISHED_EPOCH="$(date +%s)"
DURATION=$((FINISHED_EPOCH - STARTED_EPOCH))

# ---- collect trajectory log --------------------------------------------------

RAW_SRC="$ORO_DIR/logs/sandbox_output_local-test.jsonl"
RAW_DST="$RUN_DIR/raw.jsonl"
if [ -f "$RAW_SRC" ]; then
  cp "$RAW_SRC" "$RAW_DST.tmp"
  mv "$RAW_DST.tmp" "$RAW_DST"
else
  echo "run: WARNING trajectory log not found at $RAW_SRC"
  : > "$RAW_DST"  # empty placeholder
fi

# ---- parse scores.json -------------------------------------------------------

# The exact shape the ORO scorer writes is UNCERTAIN. The Python helper below
# probes multiple locations and shapes; if none match, scores.json is still
# written with per-problem errors so the human can eyeball what happened.

python3 - \
  "$RUN_DIR" "$RUN_ID" "$AGENT_NAME" "$AGENT_SHA" \
  "$SUITE_NAME" "$SUITE_SHA" "$MODEL" \
  "$SKIP_REASONING" "$STARTED_AT" "$FINISHED_AT" "$DURATION" \
  "$RAW_DST" "$ORO_DIR" "$STAGE_SUITE" "$N_PROBLEMS" "$DOCKER_RC" \
  "$HARNESS_ROOT" "$MODEL" \
  <<'PYEOF'
import hashlib
import json
import os
import sys
from pathlib import Path

(_prog,
 run_dir, run_id, agent_name, agent_sha,
 suite_name, suite_sha, model,
 skip_reasoning_str, started_at, finished_at, duration_s,
 raw_path, oro_dir, stage_suite, n_problems_str, docker_rc_str,
 harness_root, _model_dup) = sys.argv

skip_reasoning = skip_reasoning_str == "1"
n_problems = int(n_problems_str)
docker_rc = int(docker_rc_str)
run_dir = Path(run_dir)
raw_path = Path(raw_path)
oro_dir = Path(oro_dir)

# ---- load the suite problems in order (source of problem_id + category) ----
with open(stage_suite, "r", encoding="utf-8") as f:
    suite_data = json.load(f)
if isinstance(suite_data, dict):
    for k in ("problems", "data", "items", "suite"):
        if k in suite_data and isinstance(suite_data[k], list):
            suite_problems = suite_data[k]
            break
    else:
        suite_problems = []
else:
    suite_problems = suite_data

def problem_id_of(p, idx):
    for k in ("problem_id", "id", "uid"):
        if isinstance(p, dict) and k in p and p[k] is not None:
            return str(p[k])
    return f"idx_{idx}"

def category_of(p):
    for k in ("category", "task_type", "type", "problem_type"):
        if isinstance(p, dict) and k in p and isinstance(p[k], str) and p[k]:
            return p[k]
    return None

def query_preview(p):
    if isinstance(p, dict):
        q = p.get("query") or ""
        return q[:80] if isinstance(q, str) else ""
    return ""

# ---- probe for scorer output ------------------------------------------------
# 1) Any explicit score file under oro/logs/
#    (keys are guesses — harmless when absent)
# 2) Embedded score keys inside each raw.jsonl record
candidate_score_files = [
    oro_dir / "logs" / "scores.json",
    oro_dir / "logs" / "evaluation_results.json",
    oro_dir / "logs" / "scores_local-test.json",
    oro_dir / "logs" / "local-test_scores.json",
]
scorer_blob = None
scorer_source = None
for p in candidate_score_files:
    if p.is_file():
        try:
            scorer_blob = json.loads(p.read_text(encoding="utf-8"))
            scorer_source = str(p)
            break
        except Exception:
            continue

# Load raw trajectory records (may contain embedded scores)
raw_records = []
if raw_path.is_file():
    with raw_path.open("r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                raw_records.append(json.loads(line))
            except Exception:
                raw_records.append({"_parse_error": line[:200]})

def pick_problem_id(record, fallback):
    if isinstance(record, dict):
        for k in ("problem_id", "id"):
            if k in record and record[k]:
                return str(record[k])
    return fallback

def extract_embedded_scores(record):
    """Pull a per-problem score dict out of one raw record. Returns {} if none."""
    if not isinstance(record, dict):
        return {}
    for key in ("score_components", "scores", "score", "evaluation"):
        v = record.get(key)
        if isinstance(v, dict):
            return v
    return {}

# If scorer_blob is a list keyed by problem_id, index it
scorer_by_pid = {}
if isinstance(scorer_blob, list):
    for item in scorer_blob:
        if isinstance(item, dict):
            pid = pick_problem_id(item, None)
            if pid:
                scorer_by_pid[pid] = item
elif isinstance(scorer_blob, dict):
    # dict-of-problem-id or {"results": [...]}
    for k in ("results", "problems", "scores"):
        v = scorer_blob.get(k)
        if isinstance(v, list):
            for item in v:
                if isinstance(item, dict):
                    pid = pick_problem_id(item, None)
                    if pid:
                        scorer_by_pid[pid] = item
            break
    else:
        # flat dict
        for k, v in scorer_blob.items():
            if isinstance(v, dict):
                scorer_by_pid[k] = v

def success_for(category, rule, shop, budget):
    if rule is None:
        return False
    if category == "product":
        return rule >= 1.0
    if category == "shop":
        return rule >= 1.0 and (shop is not None and shop >= 1.0)
    if category == "voucher":
        return rule >= 1.0 and (budget is not None and budget >= 1.0)
    # unknown category: fall back to rule-only
    return rule >= 1.0

def fnum(x):
    try:
        return float(x)
    except (TypeError, ValueError):
        return None

# ---- align per-problem records ----------------------------------------------
problems_out = []
by_cat_agg = {}
outcomes = []
rc_values = []

for i, p in enumerate(suite_problems):
    pid = problem_id_of(p, i)
    cat = category_of(p)
    qprev = query_preview(p)

    embedded = {}
    if i < len(raw_records):
        embedded = extract_embedded_scores(raw_records[i])
    scored = scorer_by_pid.get(pid) or embedded or {}

    rule = fnum(scored.get("rule"))
    gt = fnum(scored.get("gt") or scored.get("ground_truth"))
    shop_ = fnum(scored.get("shop"))
    budget = fnum(scored.get("budget"))
    format_ = fnum(scored.get("format"))
    rc = fnum(scored.get("reasoning_coefficient") or scored.get("reasoning_coef"))

    error = None
    if not scored:
        error = "no score record found for this problem"
    elif i < len(raw_records) and isinstance(raw_records[i], dict) and raw_records[i].get("_parse_error"):
        error = "raw trajectory line was not valid JSON"

    solved = success_for(cat, rule, shop_, budget) if rule is not None else False

    per_final = None
    if not skip_reasoning and rc is not None:
        per_final = (1.0 if solved else 0.0) * rc

    problems_out.append({
        "problem_id": pid,
        "category": cat,
        "query_preview": qprev,
        "solved": solved,
        "rule": rule,
        "gt": gt,
        "shop": shop_ if cat == "shop" else None,
        "budget": budget if cat == "voucher" else None,
        "format": format_,
        "reasoning_coefficient": None if skip_reasoning else rc,
        "per_problem_final": None if skip_reasoning else per_final,
        "error": error,
    })
    outcomes.append(1 if solved else 0)
    if rc is not None:
        rc_values.append(rc)
    if cat:
        d = by_cat_agg.setdefault(cat, {"solved": 0, "n": 0})
        d["n"] += 1
        if solved:
            d["solved"] += 1

n = len(problems_out)
outcome_score = (sum(outcomes) / n) if n else 0.0
if skip_reasoning:
    rc_mean = None
    final_score = None
else:
    rc_mean = (sum(rc_values) / len(rc_values)) if rc_values else None
    final_score = (outcome_score * rc_mean) if rc_mean is not None else None

by_category = None
if by_cat_agg:
    by_category = {
        cat: {"outcome": round(d["solved"] / d["n"], 4) if d["n"] else None, "n": d["n"]}
        for cat, d in by_cat_agg.items()
    }

scores = {
    "run_id": run_id,
    "agent_name": agent_name,
    "agent_sha256": agent_sha,
    "suite": suite_name,
    "suite_sha256": suite_sha,
    "model": model,
    "skip_reasoning": skip_reasoning,
    "started_at": started_at,
    "finished_at": finished_at,
    "duration_seconds": int(duration_s),
    "problems": problems_out,
    "aggregate": {
        "outcome_score": round(outcome_score, 4),
        "reasoning_coefficient_mean": (round(rc_mean, 4) if rc_mean is not None else None),
        "final_score": (round(final_score, 4) if final_score is not None else None),
        "by_category": by_category,
    },
    "_meta": {
        "docker_exit_code": docker_rc,
        "scorer_source_file": scorer_source,
        "num_raw_records": len(raw_records),
    },
}

out = run_dir / "scores.json"
tmp = run_dir / "scores.json.tmp"
tmp.write_text(json.dumps(scores, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
tmp.replace(out)

# --- pretty summary ---
print()
print(f"Run: {run_id}  (skip_reasoning={str(skip_reasoning).lower()}, model={model})")
print(f"  outcome_score:          {outcome_score:.2f}")
if rc_mean is not None:
    print(f"  reasoning_coefficient:  {rc_mean:.2f}")
else:
    print(f"  reasoning_coefficient:  -")
if final_score is not None:
    print(f"  final_score:            {final_score:.2f}")
else:
    print(f"  final_score:            - (skip_reasoning)")
if by_category:
    print("  by category:")
    for cat in sorted(by_category.keys()):
        b = by_category[cat]
        solved = by_cat_agg[cat]["solved"]
        print(f"    {cat:<10} {b['outcome']:.2f} ({solved}/{b['n']})")

m, s = divmod(int(duration_s), 60)
print(f"  duration:               {m}m{s:02d}s")

# cost estimate (always labelled estimate; tune after real runs)
per_problem = {
    "deepseek-ai/DeepSeek-V3.2-TEE": 0.08,
    "deepseek-ai/DeepSeek-V3.1-TEE": 0.08,
    "deepseek-ai/DeepSeek-V3-0324-TEE": 0.08,
    "deepseek-ai/DeepSeek-R1-0528-TEE": 0.12,
    "Qwen/Qwen3-32B-TEE": 0.10,
    "Qwen/Qwen3-235B-A22B-Instruct-2507-TEE": 0.20,
    "openai/gpt-oss-120b-TEE": 0.25,
    "MiniMaxAI/MiniMax-M2.5-TEE": 0.15,
    "moonshotai/Kimi-K2.5-TEE": 0.15,
    "zai-org/GLM-5-TEE": 0.15,
    "XiaomiMiMo/MiMo-V2-Flash-TEE": 0.08,
}
rate = per_problem.get(model, 0.10)
est = n_problems * rate
print(f"  estimated cost:         ~${est:.2f}  (estimate — {n_problems} problems x ~${rate:.2f} each, flat rate)")
print(f"  raw trajectories:       {raw_path}")
print(f"  scores.json:            {out}")

if docker_rc != 0:
    print()
    print(f"  WARNING sandbox exited non-zero (rc={docker_rc}); see messages above")

unscored = sum(1 for p in problems_out if p.get("error"))
if unscored:
    print()
    print(f"  WARNING {unscored}/{n} problems had no score record parsed.")
    print(f"    This usually means the scorer wrote to a path the parser doesn't probe yet.")
    print(f"    Inspect {raw_path} and {oro_dir}/logs/ then update the parser in scripts/run.sh.")

PYEOF
