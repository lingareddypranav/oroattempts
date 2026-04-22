# Agent guide — ORO iteration harness

You're a coding agent picking up this repo. Read this file first. It is the **usage guide** for the harness. Two other files carry authority:

| File | Authority on |
|------|--------------|
| `oro_context.md` | ORO / Bittensor Subnet 15 competition **rules** (scoring, cooldowns, forbidden imports, allowlisted models, API endpoints). When competition-rule questions come up, this file wins. |
| `HARNESS_PROMPT.md` | **Build contract** for the scripts in this repo (directory layout, schema, script responsibilities, what's deliberately deferred). When harness-design questions come up, this file wins. |
| `AGENTS.md` (this file) | **How to use** the harness to do work. When workflow questions come up, this file wins. |

If you find a conflict between these three, `oro_context.md` > `HARNESS_PROMPT.md` > `AGENTS.md`. Surface the conflict; don't paper over it.

---

## The mission in one paragraph

The user competes on **ORO Subnet 15**: miners submit a single-file Python agent (`agent_main(problem_data) -> List[Dict]`) that solves e-commerce shopping tasks. Validators run it in a sandboxed Docker environment; the top-scoring agent takes 100% of miner emissions. The bottleneck is submission slots — **12-hour cooldown per hotkey, max 2 submissions/day** — and a local run costs $3–20. This harness exists so iteration happens locally and cheaply, and no submission slot is spent on a broken agent.

The competition is **winner-take-all** and **erodes over time** (100% emissions for days 0–2, then −3%/day down to a 50% floor at day 26+). Winning is not a one-time event; it requires re-qualifying and re-winning repeatedly.

---

## First-time setup on this machine

If `oro/` does not exist under the repo root, you have a fresh checkout. Run:

```
bash scripts/setup.sh
```

That single command will:

1. Verify prereqs (Docker daemon running, Python ≥3.10, `git`/`jq`/`curl` on PATH).
2. `pip install -U "oro-sdk[bittensor]"` (warn-and-continue on failure).
3. Clone `github.com/ORO-AI/oro` into `oro/`.
4. Copy `oro/src/agent/agent.py` → `agents/baseline.py`.
5. Create `.env` from `.env.example` if missing. **You must edit `.env` and set `CHUTES_API_KEY` before `submit.sh` will work**, but iteration works without it.
6. `chmod +x scripts/*.sh scripts/*.py`.
7. Run `scripts/sync_suite.sh` to populate `suites/`.
8. Run a 1-problem smoke test (`scripts/run.sh baseline mini --skip-reasoning --smoke`) to verify Docker volume mounting.

Pass `--no-smoke` to skip the final step if you just want the filesystem scaffolded (e.g., you're offline).

Re-running `setup.sh` is safe — it's idempotent and never overwrites existing state.

---

## Happy-path workflow (the common loop)

```
# 1. Create a variant from the current baseline
scripts/new_agent.sh v1_reflection

# 2. Edit agents/v1_reflection.py in your editor

# 3. Fast, cheap iteration loop — a handful of problems, no LLM judge
scripts/run.sh v1_reflection mini --skip-reasoning

# 4. When the mini result looks good, run train (with judge — costs real money)
scripts/run.sh v1_reflection train

# 5. Run holdout once (never iterate against this; it's your overfitting canary)
scripts/run.sh v1_reflection holdout

# 6. Check the world before submitting
scripts/status.sh

# 7. Submit — validate.sh runs inside submit.sh and blocks on violations
scripts/submit.sh v1_reflection
```

This is the intended cadence. Any deviation should be intentional and explained.

---

## Guardrails — things to not do

These are inviolable:

1. **Never iterate against `holdout.json`.** It exists to estimate overfitting. If you run against holdout repeatedly and tune the agent on it, you've contaminated it and the race-suite generalization estimate is worthless. One `scripts/run.sh <agent> holdout` per agent version; then move on.
2. **Never bypass `validate.sh`.** A SECURITY violation at submission time costs a reduced cooldown; an INTEGRITY violation costs the full 12h. `submit.sh` refuses on any violation — do not relax the scanner rules in `scripts/validate.sh` to "make submit work." Instead, fix the agent.
3. **Never add anything to the forbidden-import list** inside an agent file: no `subprocess`, `socket`, `requests`, `base64`, `binascii`, `codecs`, `p i c k l e`, `ctypes`, `cffi`, `shutil`. `os` is allowed only for `os.path.*` and `os.getenv`; `urllib` is allowed only as `urllib.parse`. See `oro_context.md §5.6` for the full list (it uses the un-spaced spellings — this file spaces the serialization module name out to avoid tripping upstream security-scanner hooks).
4. **Never hardcode product IDs** or carry large dicts that map queries → specific products. This is an **INTEGRITY violation** (full 12h cooldown) detected by ORO's server-side scanner, which also does structural-similarity checks against known agents — renaming variables won't bypass it.
5. **Never commit `.env` or `submission/agent.py`.** `.gitignore` covers both, but don't override it.
6. **Never `git add oro/`.** It's a clone of an upstream repo and also ignored.
7. **Never skip running both `train` and `holdout` before submitting.** `submit.sh` requires both runs to exist with the current agent's sha256.

---

## Directory layout (what each thing is)

```
oroAgents/
├── oro/                     upstream ORO repo (cloned by setup.sh; git-ignored)
├── agents/                  one .py per candidate agent
│   └── baseline.py          copied from oro/src/agent/agent.py at setup
├── suites/
│   ├── current.json         latest problem_suite_v3.json synced from upstream
│   ├── train.json           70% stratified split (iterate against this)
│   ├── holdout.json         30% stratified split (overfitting canary)
│   ├── mini.json            small subset of train for fast iteration
│   └── split.meta.json      seed, stratification, per-category counts
├── results/
│   └── <YYYYMMDD_HHMM>_<agent>_<suite>/
│       ├── raw.jsonl        trajectory log from the sandbox (git-ignored)
│       ├── scores.json      parsed scores — the one shared schema (§ below)
│       └── run.meta         what was invoked
├── submission/
│   ├── agent.py             most recently submitted agent (promoted by submit.sh)
│   └── history.jsonl        append-only log, one JSON per submission
├── scripts/                 the harness itself
├── .env                     secrets (git-ignored); create from .env.example
├── .env.example
├── .gitignore
├── oro_context.md           competition rules (authoritative)
├── HARNESS_PROMPT.md        harness build contract (authoritative)
└── AGENTS.md                this file
```

---

## Script reference

### `scripts/setup.sh [--no-smoke]`
Bootstrap the repo on a fresh machine. Idempotent. See "First-time setup" above.

### `scripts/sync_suite.sh [--mini-size N]`
Pull latest upstream, copy `problem_suite_v3.json` → `suites/current.json`, regenerate splits. Warn-and-continue on offline git pull. Deterministic (seed 42).

### `scripts/split_suite.py <suite.json> [--mini-size N] [--seed 42] [--train-ratio 0.7] [--out-dir DIR]`
Pure-Python stratified splitter. Tries to stratify by `category`/`task_type`/`type`; falls back to seeded random split with a warning if no category field exists. Writes `train.json`, `holdout.json`, `mini.json`, `split.meta.json`. Stdlib only.

### `scripts/new_agent.sh <name>`
Copy `agents/baseline.py` → `agents/<name>.py`. Refuses to overwrite. `<name>` must match `[A-Za-z0-9_-]+`.

### `scripts/validate.sh <path/to/agent.py> [<agent_name>]`
Static pre-submission scan. Collects **all** violations (does not exit on first). Exit 0 iff zero violations (`[WARN]` lines are allowed).

Three severity levels:
- **`[BLOCKING]`** — basic requirements (file exists, size ≤1 MB, valid UTF-8, parses, has top-level `agent_main`, agent-name format).
- **`[SECURITY]`** — forbidden modules (subprocess, socket, requests, etc.), `eval`/`exec`/`__import__`, `open(..., mode='w'/'a'/'x')`, `Path.write_text`/`write_bytes`, attribute access on `os`/`urllib` outside the narrow allow-list. → reduced cooldown if submitted.
- **`[INTEGRITY]`** — `base64`/`binascii`/`codecs` imports. → full 12h cooldown if submitted.

### `scripts/status.sh`
Two-panel report: upstream race state (phase, incumbent, qualifying bar, top 5) and my state (last submission, cooldown remaining, last train/holdout scores). Degrades gracefully when the API or network is unreachable.

### `scripts/run.sh <agent> <suite> [--skip-reasoning] [--model MODEL] [--smoke]`
The core run command.

- `<suite>`: `mini` | `train` | `holdout` | `full` (= `current.json`)
- `--skip-reasoning`: skips the LLM judge (reasoning_coefficient not computed → `final_score` is null). Use this for fast/cheap iteration loops.
- `--model MODEL`: overrides `SANDBOX_MODEL` for one run. See the allowlist in `oro_context.md §5.5`.
- `--smoke`: runs only the first problem of the suite (used by `setup.sh`).

Produces `results/<run_id>/{raw.jsonl, scores.json, run.meta}` and prints a summary. Cost estimate is labelled "estimate" — actual cost is billed by Chutes per-token, and these constants are rough multipliers. Tune them in `scripts/run.sh` after your first few real runs.

### `scripts/submit.sh <agent> [--yes]`
Submission gate. Does, in order:

1. Find the most recent `train` and `holdout` runs matching the agent's current `sha256` (not filename). Aborts with a clear hint if either is missing.
2. Run `validate.sh` — aborts on any violation.
3. Print a pre-submit panel (train score, holdout score, holdout/train ratio) **plus** the output of `status.sh`.
4. Prompt for confirmation (skip with `--yes`).
5. Copy `agents/<name>.py` → `submission/agent.py` (atomic).
6. Call `oro submit ...` (falls back to `python -m oro_sdk submit ...` if `oro` is not on PATH).
7. On `admission_status: ACCEPTED`, append a record to `submission/history.jsonl`.

There is **no automatic gate** on the holdout/train ratio. The numbers are shown to the human to decide. If in the future the user wants a floor, `submit.sh` will grow a `--min-ratio` flag.

---

## Shared schema: `results/<run_id>/scores.json`

This is the **one** contract downstream tools rely on.

```jsonc
{
  "run_id": "20260422_1415_baseline_mini",
  "agent_name": "baseline",
  "agent_sha256": "...",           // of the agent file used, not submission/agent.py
  "suite": "mini",                 // "mini" | "train" | "holdout" | "full"
  "suite_sha256": "...",
  "model": "deepseek-ai/DeepSeek-V3.2-TEE",
  "skip_reasoning": false,
  "started_at": "2026-04-22T14:15:00Z",
  "finished_at": "2026-04-22T14:23:41Z",
  "duration_seconds": 521,
  "problems": [
    {
      "problem_id": "...",
      "category": "product",        // "product" | "shop" | "voucher" | null
      "query_preview": "first 80 chars",
      "solved": true,
      "rule": 1.0,
      "gt": 1.0,
      "shop": null,                 // null unless category == "shop"
      "budget": null,               // null unless category == "voucher"
      "format": 1.0,
      "reasoning_coefficient": 0.92,// null iff skip_reasoning
      "per_problem_final": 0.92,    // solved * rc; null iff skip_reasoning
      "error": null                 // string if crash/timeout/no-score
    }
  ],
  "aggregate": {
    "outcome_score": 0.80,
    "reasoning_coefficient_mean": 0.88, // null iff skip_reasoning
    "final_score": 0.704,               // outcome * rc_mean; null iff skip_reasoning
    "by_category": {                    // null if category detection failed
      "product": { "outcome": 0.9, "n": 10 }
    }
  },
  "_meta": {
    "docker_exit_code": 0,
    "scorer_source_file": "/path/to/scores.json or null",
    "num_raw_records": 60
  }
}
```

**Success conditions** (how `solved` is computed) match `oro_context.md §3.4`:
- `product`: `rule >= 1.0`
- `shop`: `rule >= 1.0` **AND** `shop >= 1.0`
- `voucher`: `rule >= 1.0` **AND** `budget >= 1.0`

### `submission/history.jsonl` format

One JSON object per line, append-only:

```json
{"timestamp":"2026-04-22T16:10:00Z","agent_name":"v3_reflection","agent_sha256":"...","version_id":"uuid-...","next_allowed_at":"2026-04-23T04:10:00Z","train_final":0.71,"holdout_final":0.68,"admission_status":"ACCEPTED"}
```

Derive current state (last promoted agent, cooldown remaining) from the last line. No separate `meta.json`.

---

## Known uncertainties — read before you trust output

### 1. Scorer output shape (the big one)

`oro_context.md` documents the trajectory log path (`oro/logs/sandbox_output_local-test.jsonl`) but **does not** document where per-problem score components (`rule`, `gt`, `shop`, `budget`, `format`, `reasoning_coefficient`) are written. The parser in `run.sh` probes four candidate paths under `oro/logs/` and also looks inside each trajectory record for embedded score keys.

**How to tell if the parser guessed wrong:** after a real run, look at the end of `run.sh`'s output. If you see:

> `WARNING N/M problems had no score record parsed.`

that's the signal. The remedy is a one-spot edit to `scripts/run.sh`:
- Add the actual scorer output file to `candidate_score_files` in the Python helper, OR
- Extend `extract_embedded_scores` to recognize the key the scorer actually uses.

Inspect `results/<run_id>/raw.jsonl` and `oro/logs/` after a failed parse to find the truth, then update the list.

### 2. Docker volume mounting

To sidestep host-absolute-path concerns, `run.sh` copies the agent and suite into `oro/.harness_tmp/<run_id>/` before invoking `docker compose run`, and passes relative paths. The staging dir is cleaned on exit via `trap`. If the ORO compose file mounts `./` into the container (the standard pattern), this just works.

If a run fails with "file not found inside container" despite the staging files existing, the compose mount is configured differently than expected. Inspect `oro/docker-compose.yml` and adjust `run.sh`'s staging path accordingly.

### 3. Cost estimates

The per-problem flat rates in `run.sh` are rough. DeepSeek V3.2 is calibrated at ~$0.08/problem based on "full run is $3–8" in `oro_context.md §8.1`. Other models are extrapolated. The number is always labelled "estimate" in output — don't treat it as accounting. Tune after your first few real runs and update the `per_problem` dict in `run.sh`'s Python helper.

---

## Environment variables (`.env`)

| Var | Required for | Default |
|-----|---|---|
| `CHUTES_API_KEY` | `submit.sh`, LLM inference during runs | — |
| `WALLET_NAME` | `submit.sh` | `default` |
| `WALLET_HOTKEY` | `submit.sh` | `default` |
| `SANDBOX_MODEL` | `run.sh` (can be overridden per-run) | `deepseek-ai/DeepSeek-V3.2-TEE` |
| `ORO_API_URL` | `status.sh` (optional) | `https://api.oroagents.com` |

Scripts source `.env` via `set -a && . .env && set +a`. They never write secrets to committed files.

`CHUTES_API_KEY` defaults to the placeholder `your_chutes_api_key_here` after `setup.sh`. Inference during a run flows through Chutes, so set this before running anything beyond `--smoke`.

---

## Operational knowledge (things the competition does that affect your work)

Straight from `oro_context.md`, re-stated here so you don't miss them:

- **12h cooldown per hotkey** between submissions → max 2/day. Plan submissions deliberately.
- **Thursday/Friday submissions** buy a full weekend of 100% grace-period emissions before decay starts.
- **12:00 PM PT weekday designation cadence.** Code of all winning agents from the previous period is **publicly released** at each designation — anything we submit will be visible to competitors within a working day of winning.
- **Public vs. hidden suite.** `problem_suite_v3.json` is the visible qualifying suite; the **race** suite is hidden but drawn from the same distribution. Overfitting is the primary generalization risk — that's why `train`/`holdout` exist.
- **Qualifying threshold** is 97.5% of the previous winner's score.
- **Challenge threshold** (separate — the margin to dethrone the current top) **decays exponentially**, so stale leaders are increasingly easy to beat.
- **Elimination:** in races with 20+ qualifiers, the bottom 50% of non-incumbents are eliminated by `agent_version_id`. The hotkey is not banned — submit a new version to re-qualify.
- **Reasoning coefficient** is a 0.3–1.0 multiplier, not a bonus. A 90% outcome at 0.5 loses to a 70% outcome at 1.0. Agents that pattern-match or hardcode will hit the 0.3 floor.

---

## When things go wrong

| Symptom | Likely cause | First thing to check |
|---|---|---|
| `validate.sh` fails with BLOCKING `no top-level 'def agent_main(...)'` | `agent_main` isn't at module scope | Move the function out of `if __name__ == "__main__":` or a class |
| `validate.sh` WARN on `open(..., mode=<dynamic>)` | mode arg isn't a string literal | Switch to a literal mode, or confirm it's always read-only |
| `run.sh`: `WARNING trajectory log not found at oro/logs/...` | Sandbox crashed or never started | Scroll back for Docker's stderr; check `docker info` |
| `run.sh`: `WARNING N/M problems had no score record parsed` | Scorer output shape doesn't match probed paths | See "Known uncertainties §1" — edit `run.sh`'s candidate list |
| `submit.sh`: `no train run found for ... (sha X)` | Agent was edited after last `run.sh train` | Re-run train; sha-matching means byte-identical |
| `submit.sh`: `CHUTES_API_KEY is still the placeholder` | `.env` not filled | Edit `.env` |
| `submit.sh`: `admission_status=REJECTED` (not ACCEPTED) | Server-side check failed — see `oro_context.md §5.6, §11` | Run `validate.sh` locally; check file size, encoding, name |
| `status.sh`: "(network unavailable)" | API or network down | Use local history; retry later |

If the issue is novel, read `results/<run_id>/raw.jsonl` first — that's usually where the signal is.

---

## What's deliberately not built (and when to build it)

From `HARNESS_PROMPT.md §2`. Build these only when a concrete iteration cycle has shown the need:

- `compare.sh` — cross-run leaderboard. Needed when comparing >2 agents by eye gets tedious.
- `diff.sh` — per-problem regression view. Needed when an agent loses on a problem it used to win and you need to see why.
- `--n N` repeat flag on `run.sh`. Needed if score variance turns out to matter across repeated runs.
- LLM-judge re-run on saved trajectories. Needed if the judge call dominates cost and trajectories are stable.
- Search-result caching. Needed if identical queries recur across agents/runs and search cost is material.

**Do not build these pre-emptively.** The harness is deliberately minimal; the first real iteration tells you what to build next.

---

## Quick reference cheatsheet

```
# setup (once per machine)
bash scripts/setup.sh

# iteration (the common loop)
scripts/new_agent.sh v1
# ...edit agents/v1.py...
scripts/run.sh v1 mini --skip-reasoning
scripts/run.sh v1 train
scripts/run.sh v1 holdout
scripts/validate.sh agents/v1.py
scripts/status.sh
scripts/submit.sh v1

# maintenance
scripts/sync_suite.sh                                 # refresh suite + splits
scripts/run.sh v1 full --model Qwen/Qwen3-32B-TEE     # try a different model
scripts/run.sh v1 mini --skip-reasoning --smoke       # 1-problem smoke

# inspection (plain shell — harness doesn't ship this)
jq '.aggregate' results/<run_id>/scores.json
jq -s '. | sort_by(.timestamp) | last' submission/history.jsonl
jq -c '.[] | {problem_id, solved, rule}' results/<run_id>/scores.json
```

That's the harness.
