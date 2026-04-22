#!/usr/bin/env python3
"""Split suites/current.json into train/holdout/mini with a deterministic seed.

Stdlib only. Tries to stratify by a category field; falls back to seeded random
if no category field is detected (warns, continues).

Usage:
    python3 split_suite.py suites/current.json [--mini-size N] [--seed 42] \
        [--train-ratio 0.7] [--out-dir suites]
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import random
import sys
from pathlib import Path
from typing import Any

CANDIDATE_CATEGORY_KEYS = ("category", "task_type", "type", "problem_type")


def load_suite(path: Path) -> tuple[list[dict[str, Any]], str]:
    """Load suite JSON. Accepts either a top-level list or {problems: [...]}.

    Returns (problems, container_key) where container_key is "" for a raw list
    or the key name if wrapped.
    """
    with path.open("r", encoding="utf-8") as f:
        data = json.load(f)
    if isinstance(data, list):
        return data, ""
    if isinstance(data, dict):
        for key in ("problems", "data", "items", "suite"):
            if key in data and isinstance(data[key], list):
                return data[key], key
    raise ValueError(
        f"unrecognized suite shape at {path}: expected list or dict with "
        f"'problems'/'data'/'items'/'suite' key"
    )


def detect_category_key(problems: list[dict[str, Any]]) -> str | None:
    if not problems:
        return None
    first = problems[0]
    if not isinstance(first, dict):
        return None
    for key in CANDIDATE_CATEGORY_KEYS:
        if key in first and isinstance(first[key], str) and first[key]:
            return key
    return None


def sha256_of_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def stratified_split(
    problems: list[dict[str, Any]],
    category_key: str,
    train_ratio: float,
    seed: int,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]], dict[str, dict[str, int]]]:
    """Stratified split by category. Per-category, allocate at least 1 to holdout
    when possible. Returns (train, holdout, per_category_counts)."""
    buckets: dict[str, list[dict[str, Any]]] = {}
    for p in problems:
        cat = p.get(category_key, "_unknown") or "_unknown"
        buckets.setdefault(cat, []).append(p)

    rng = random.Random(seed)
    train: list[dict[str, Any]] = []
    holdout: list[dict[str, Any]] = []
    counts: dict[str, dict[str, int]] = {}

    for cat in sorted(buckets.keys()):
        items = buckets[cat][:]
        rng.shuffle(items)
        n = len(items)
        n_train = int(round(n * train_ratio))
        # guarantee at least one holdout when category has ≥2 items
        if n >= 2 and n_train >= n:
            n_train = n - 1
        # guarantee at least one train when category has ≥1 item
        if n_train < 1 and n >= 1:
            n_train = 1
        t, h = items[:n_train], items[n_train:]
        train.extend(t)
        holdout.extend(h)
        counts[cat] = {"total": n, "train": len(t), "holdout": len(h)}

    return train, holdout, counts


def random_split(
    problems: list[dict[str, Any]],
    train_ratio: float,
    seed: int,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    rng = random.Random(seed)
    items = problems[:]
    rng.shuffle(items)
    n = len(items)
    n_train = int(round(n * train_ratio))
    if n >= 2 and n_train >= n:
        n_train = n - 1
    if n_train < 1 and n >= 1:
        n_train = 1
    return items[:n_train], items[n_train:]


def sample_mini(
    train: list[dict[str, Any]],
    size: int,
    category_key: str | None,
    seed: int,
) -> list[dict[str, Any]]:
    """Sample `size` problems from train. Stratified if category_key known."""
    if size <= 0 or not train:
        return []
    size = min(size, len(train))
    rng = random.Random(seed + 1)  # decouple from train/holdout shuffle

    if category_key is None:
        pool = train[:]
        rng.shuffle(pool)
        return pool[:size]

    # stratified: proportional allocation with at-least-one per category when room
    buckets: dict[str, list[dict[str, Any]]] = {}
    for p in train:
        cat = p.get(category_key, "_unknown") or "_unknown"
        buckets.setdefault(cat, []).append(p)

    cats = sorted(buckets.keys())
    if len(cats) > size:
        # too many categories for stratified sampling: pick `size` categories
        picked_cats = rng.sample(cats, size)
        out = []
        for c in picked_cats:
            out.append(rng.choice(buckets[c]))
        return out

    allocations: dict[str, int] = {c: 1 for c in cats}
    remaining = size - len(cats)
    if remaining > 0:
        total = len(train)
        weights = [(c, len(buckets[c]) / total) for c in cats]
        # distribute remaining by largest-remainder
        raw = [(c, w * remaining) for c, w in weights]
        for c, r in raw:
            allocations[c] += int(r)
        leftover = size - sum(allocations.values())
        residuals = sorted(
            [(c, (w * remaining) - int(w * remaining)) for c, w in weights],
            key=lambda x: x[1],
            reverse=True,
        )
        i = 0
        while leftover > 0 and i < len(residuals):
            allocations[residuals[i][0]] += 1
            leftover -= 1
            i += 1

    out = []
    for c in cats:
        pool = buckets[c][:]
        rng.shuffle(pool)
        out.extend(pool[: allocations[c]])
    rng.shuffle(out)
    return out[:size]


def write_suite(path: Path, problems: list[dict[str, Any]], container_key: str) -> None:
    tmp = path.with_suffix(path.suffix + ".tmp")
    if container_key:
        payload: Any = {container_key: problems}
    else:
        payload = problems
    with tmp.open("w", encoding="utf-8") as f:
        json.dump(payload, f, ensure_ascii=False, indent=2)
        f.write("\n")
    tmp.replace(path)


def main() -> int:
    ap = argparse.ArgumentParser(description="Split an ORO suite into train/holdout/mini.")
    ap.add_argument("suite", type=Path, help="Path to suites/current.json")
    ap.add_argument("--mini-size", type=int, default=None, help="N problems in mini.json")
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--train-ratio", type=float, default=0.7)
    ap.add_argument("--out-dir", type=Path, default=None, help="Defaults to suite's parent dir")
    args = ap.parse_args()

    suite_path: Path = args.suite
    if not suite_path.is_file():
        print(f"split_suite: suite not found: {suite_path}", file=sys.stderr)
        return 1

    out_dir: Path = args.out_dir if args.out_dir is not None else suite_path.parent
    out_dir.mkdir(parents=True, exist_ok=True)

    problems, container_key = load_suite(suite_path)
    n = len(problems)
    if n == 0:
        print("split_suite: suite is empty", file=sys.stderr)
        return 1

    category_key = detect_category_key(problems)
    stratified = category_key is not None

    if stratified:
        train, holdout, per_cat = stratified_split(
            problems, category_key, args.train_ratio, args.seed
        )
    else:
        print(
            "split_suite: WARNING no category field detected "
            f"(tried {CANDIDATE_CATEGORY_KEYS}); using seeded random split",
            file=sys.stderr,
        )
        train, holdout = random_split(problems, args.train_ratio, args.seed)
        per_cat = {"_all": {"total": n, "train": len(train), "holdout": len(holdout)}}

    mini_size = args.mini_size
    if mini_size is None:
        mini_size = min(6, max(1, math.ceil(0.1 * len(train))))
    mini = sample_mini(train, mini_size, category_key if stratified else None, args.seed)

    train_path = out_dir / "train.json"
    holdout_path = out_dir / "holdout.json"
    mini_path = out_dir / "mini.json"
    meta_path = out_dir / "split.meta.json"

    write_suite(train_path, train, container_key)
    write_suite(holdout_path, holdout, container_key)
    write_suite(mini_path, mini, container_key)

    meta = {
        "source_suite": str(suite_path),
        "source_sha256": sha256_of_file(suite_path),
        "seed": args.seed,
        "train_ratio": args.train_ratio,
        "stratified": stratified,
        "category_key": category_key,
        "total": n,
        "train_count": len(train),
        "holdout_count": len(holdout),
        "mini_count": len(mini),
        "per_category": per_cat,
    }
    tmp = meta_path.with_suffix(".json.tmp")
    with tmp.open("w", encoding="utf-8") as f:
        json.dump(meta, f, ensure_ascii=False, indent=2)
        f.write("\n")
    tmp.replace(meta_path)

    print(f"{'split':<10} {'total':>6} {'train':>6} {'holdout':>8} {'mini':>6}")
    print(f"{'all':<10} {n:>6} {len(train):>6} {len(holdout):>8} {len(mini):>6}")
    if stratified:
        for cat in sorted(per_cat.keys()):
            c = per_cat[cat]
            print(f"  {cat:<8} {c['total']:>6} {c['train']:>6} {c['holdout']:>8}")
    print(
        f"\nstratified={stratified} seed={args.seed} "
        f"wrote {train_path.name}, {holdout_path.name}, {mini_path.name}, {meta_path.name}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
