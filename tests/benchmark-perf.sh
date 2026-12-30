#!/bin/bash
# benchmark-perf.sh — perstate 性能基准测试（save/search/info/view 延迟）
# 用法: benchmark-perf.sh [scale1 scale2 ...] [--worktree <path>]
# 默认测试 scale: 100 1000 5000
# 输出: JSON 格式延迟报告

set -euo pipefail

SCALES=()
WORKTREE=""
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PERSTATE_SCRIPTS="$(cd "$SCRIPT_DIR/.." && pwd)/scripts"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --worktree) WORKTREE="$2"; shift 2 ;;
    --) shift; break ;;
    [0-9]*) SCALES+=("$1"); shift ;;
    *) echo "未知参数: $1" >&2; exit 1 ;;
  esac
done

if [ "${#SCALES[@]}" -eq 0 ]; then
  SCALES=(100 1000 5000)
fi

BENCH_ROOT=$(mktemp -d)
trap 'rm -rf "$BENCH_ROOT"' EXIT
# search/info 会写入 ~/.perstate/.index，基准不得读写真实用户的索引。
export HOME="$BENCH_ROOT/home" PERSTATE_OFFLINE_ROOT="$BENCH_ROOT" GIT_ALLOW_PROTOCOL=file
mkdir -p "$HOME"
RESULTS_FILE="$BENCH_ROOT/results.json"
printf '{"benchmarks":[' > "$RESULTS_FILE"
FIRST=1

# macOS Python < 3.10 的 perf_counter 起点是进程私有的，必须在同一进程内计时。
bench_time() {
  python3 -c '
import subprocess, sys, time
with open(sys.argv[1], "wb") as output:
    start = time.perf_counter()
    subprocess.run(sys.argv[2:], stdout=output, check=True)
    print(f"{time.perf_counter() - start:.6f}")
' "$@"
}

decode_view_nodes() {
  python3 - "$1" <<'PY'
import base64
import json
import re
import sys

html = open(sys.argv[1], encoding="utf-8").read()
match = re.search(
    r'<script\s+type="text/plain"\s+id="graph-data">(.*?)</script>',
    html,
    flags=re.DOTALL,
)
if not match:
    raise SystemExit("graph-data payload not found")
encoded = re.sub(r"\s+", "", match.group(1))
payload = json.loads(base64.b64decode(encoded, validate=True).decode("utf-8", errors="strict"))
node_count = len(payload["nodes"])
if payload["meta"]["nodes"]["rendered"] != node_count:
    raise SystemExit("payload node count disagrees with metadata")
if set(payload["contents"]["nodes"]) != {node["id"] for node in payload["nodes"]}:
    raise SystemExit("payload node contents are incomplete")
print(node_count)
PY
}

run_scale() {
  local scale="$1"
  local tmp_dir graph_dir entity_count relation_count
  local search_time beacon_search_time beacon_found beacon_expected
  local info_time view_time view_nodes save_time recall

  tmp_dir=$(mktemp -d "$BENCH_ROOT/scale.XXXXXXXX")
  graph_dir="$tmp_dir/graph-$scale"

  echo "  生成 $scale 实体的合成图谱..." >&2
  bash "$SCRIPT_DIR/gen-synthetic-graph.sh" "$graph_dir" "$scale" 3 >&2

  (
    cd "$graph_dir"
    git init -b benchmark >/dev/null 2>&1
    git config user.name "perstate benchmark"
    git config user.email "perstate-benchmark@example.invalid"
    git add .
    git commit -m "init benchmark graph $scale" >/dev/null
  )

  entity_count=$(find "$graph_dir/entities" -maxdepth 1 -mindepth 1 -type d | wc -l | tr -d ' ')
  relation_count=$(find "$graph_dir/entities" -name "*.md" -not -name "entity.md" | wc -l | tr -d ' ')
  echo "  实体=$entity_count 关系=$relation_count" >&2

  echo "  [bench] search..." >&2
  search_time=$(bench_time /dev/null bash "$PERSTATE_SCRIPTS/perstate-search.sh" \
    --worktree "$graph_dir" --session-id bench "benchmark" --limit 20)

  echo "  [bench] search beacon..." >&2
  beacon_expected=$((scale / 10))
  beacon_search_time=$(bench_time "$tmp_dir/beacons.txt" bash "$PERSTATE_SCRIPTS/perstate-search.sh" \
    --worktree "$graph_dir" --session-id bench "SEARCHBEACON" --limit "$scale")
  beacon_found=$(awk '/^[[:space:]]*SEARCHBEACON-[0-9]+ / { seen[$1]=1 } END { for (id in seen) count++; print count + 0 }' "$tmp_dir/beacons.txt")

  echo "  [bench] info..." >&2
  info_time=$(bench_time /dev/null bash "$PERSTATE_SCRIPTS/perstate-info.sh" \
    --worktree "$graph_dir" --session-id bench)

  echo "  [bench] view..." >&2
  view_time=$(bench_time /dev/null bash "$PERSTATE_SCRIPTS/perstate-view.sh" \
    --worktree "$graph_dir" --session-id bench \
    --output "$tmp_dir/view-$scale.html" --no-open)
  view_nodes=$(decode_view_nodes "$tmp_dir/view-$scale.html")

  echo "  [bench] save (local commit only, no network)..." >&2
  save_time=$(bench_time /dev/null bash -eu -s -- "$graph_dir" <<'SAVE'
  graph_dir=$1
  mkdir -p "$graph_dir/entities/bench-test-entity/depends-on"
  cat > "$graph_dir/entities/bench-test-entity/entity.md" <<'EOF'
---
id: bench-test-entity
label: Benchmark Test Entity
type: concept
created_at: 2026-07-18
updated_at: 2026-07-18
---
## Overview
Test entity for save benchmark.
EOF
  cat > "$graph_dir/entities/bench-test-entity/depends-on/syn-entity-1.md" <<'EOF'
---
from: bench-test-entity
to: syn-entity-1
type: depends-on
valid_until: null
---
## Insight
Benchmark test relation.
EOF
  git -C "$graph_dir" add -A
  git -C "$graph_dir" commit -m "bench: save test"
SAVE
  )

  recall="1.0"
  if [ "$beacon_expected" -gt 0 ]; then
    recall=$(python3 -c "print(f'{min($beacon_found / $beacon_expected, 1.0):.2f}')")
  fi

  if [ "$FIRST" -eq 1 ]; then
    FIRST=0
  else
    printf ',' >> "$RESULTS_FILE"
  fi
  cat >> "$RESULTS_FILE" <<JSON
{"scale":$scale,"entities":$entity_count,"relations":$relation_count,
 "search_sec":$search_time,
 "search_beacon_sec":$beacon_search_time,"beacon_found":$beacon_found,"beacon_expected":$beacon_expected,"recall":$recall,
 "info_sec":$info_time,
 "view_sec":$view_time,"view_nodes":$view_nodes,
 "save_local_sec":$save_time}
JSON

  rm -rf "$tmp_dir"
}

echo "perstate 性能基准测试" >&2
echo "======================" >&2
if [ -n "$WORKTREE" ]; then
  echo "提示: --worktree 当前仅保留兼容，基准仍为每个 scale 生成隔离图谱。" >&2
fi
for scale in "${SCALES[@]}"; do
  echo "Scale: $scale 实体" >&2
  run_scale "$scale"
done

printf ']}' >> "$RESULTS_FILE"
cat "$RESULTS_FILE"
