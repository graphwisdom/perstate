#!/bin/bash
# perstate-view.sh — 在浏览器渲染只读 Sigma 记忆图谱
# 用法: perstate-view.sh [--session-id <id>] [--worktree <path>] [--output <path>] [--no-open]
# 依赖: bash、awk、find、sort、xargs、base64；浏览器运行时从 esm.sh 加载固定版本 ESM

set -euo pipefail
umask 077

WORKTREE=""
SESSION_ID=""
OUTPUT=""
OPEN_BROWSER=true

usage() {
  cat <<'EOF'
用法: perstate-view.sh [--session-id <id>] [--worktree <path>] [--output <path>] [--no-open]

  --session-id <id>  使用已绑定的会话
  --worktree <path>  指定 worktree（必须同时提供 --session-id）
  --output <path>    输出 HTML 路径；默认使用 mktemp 随机路径
  --no-open          只生成 HTML，不打开浏览器

默认最多渲染 50000 个节点和 250000 条关系；扫描计数仍覆盖全部文件。
可用 PERSTATE_VIEW_MAX_NODES / PERSTATE_VIEW_MAX_EDGES 覆盖上限。
EOF
}

die() {
  echo "错误: $*" >&2
  exit 1
}

require_value() {
  [ "$#" -ge 2 ] && [ -n "$2" ] && [ "${2#--}" = "$2" ] || die "$1 需要一个值"
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --worktree)
      require_value "$@"
      WORKTREE="$2"
      shift 2
      ;;
    --session-id)
      require_value "$@"
      SESSION_ID="$2"
      shift 2
      ;;
    --output)
      require_value "$@"
      OUTPUT="$2"
      shift 2
      ;;
    --no-open)
      OPEN_BROWSER=false
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "未知参数: $1"
      ;;
  esac
done

if [ -n "$WORKTREE" ] && [ -z "$SESSION_ID" ]; then
  die "--worktree 必须配合 --session-id 使用，不能绕过会话绑定。"
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -z "$WORKTREE" ] && [ -n "$SESSION_ID" ]; then
  CONFIG="$HOME/.perstate/config.yml"
  if [ -f "$CONFIG" ]; then
    if ! WORKTREE=$("$SCRIPT_DIR/perstate-prepare.sh" --session-id "$SESSION_ID" --read); then
      die "perstate-prepare.sh 执行失败"
    fi
  fi
fi

if [ -z "$WORKTREE" ] || [ ! -d "$WORKTREE" ]; then
  die "worktree 不存在。请先运行 perstate-init.sh。"
fi

positive_limit() {
  local name="$1" value="$2"
  # BSD awk 和 mawk 的 %d 均可精确输出此范围；先去掉十进制前导零。
  value="${value#"${value%%[!0]*}"}"
  case "$value" in
    ''|*[!0-9]*) die "$name 必须是正整数" ;;
  esac
  if [ "${#value}" -gt 10 ] || [ "$value" -gt 2147483647 ]; then
    die "$name 不能超过 2147483647"
  fi
  printf '%s' "$value"
}
MAX_NODES=$(positive_limit PERSTATE_VIEW_MAX_NODES "${PERSTATE_VIEW_MAX_NODES-50000}")
MAX_EDGES=$(positive_limit PERSTATE_VIEW_MAX_EDGES "${PERSTATE_VIEW_MAX_EDGES-250000}")

TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"
case "$TMP_BASE" in /*) ;; *) TMP_BASE="$PWD/$TMP_BASE" ;; esac
TMP_ROOT=""
HTML_STAGE=""
OUTPUT_SEED=""
DEFAULT_OUTPUT=false
FINALIZED=false

cleanup() {
  if [ -n "$OUTPUT_SEED" ] && [ -e "$OUTPUT_SEED" ]; then
    rm -f -- "$OUTPUT_SEED"
  fi
  if [ -n "$HTML_STAGE" ] && [ -e "$HTML_STAGE" ]; then
    rm -f -- "$HTML_STAGE"
  fi
  if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
    rm -rf -- "$TMP_ROOT"
  fi
  if [ "$DEFAULT_OUTPUT" = true ] && [ "$FINALIZED" = false ] && [ -n "$OUTPUT" ] && [ -e "$OUTPUT" ]; then
    rm -f -- "$OUTPUT"
  fi
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM

TMP_ROOT=$(mktemp -d "$TMP_BASE/perstate-view.XXXXXXXX")

if [ -z "$OUTPUT" ]; then
  OUTPUT_SEED=$(mktemp "$TMP_BASE/perstate-graph.XXXXXXXX")
  OUTPUT="${OUTPUT_SEED}.html"
  if ! ln -- "$OUTPUT_SEED" "$OUTPUT"; then
    die "无法创建随机输出文件"
  fi
  DEFAULT_OUTPUT=true
  rm -f -- "$OUTPUT_SEED"
  OUTPUT_SEED=""
elif [[ "$OUTPUT" != /* ]]; then
  OUTPUT="$PWD/$OUTPUT"
fi
[ ! -d "$OUTPUT" ] || die "输出路径不能是目录: $OUTPUT"
OUTPUT_DIR=$(dirname "$OUTPUT")
[ -d "$OUTPUT_DIR" ] || die "输出目录不存在: $OUTPUT_DIR"
HTML_STAGE=$(mktemp "$OUTPUT_DIR/.perstate-view.XXXXXXXX")

cd "$WORKTREE"

# BSD awk 不支持以 NUL 分隔的输入。按批传递路径，仅在清单中转义 % 和换行，
# 不改变排序或实际文件名。后续用同一 awk 进程处理所有批次，节点表只建立一次。
list_files() {
  [ -d entities ] || return 0
  find entities "$@" -type f -print0 | LC_ALL=C sort -z | LC_ALL=C xargs -0 -n 512 awk '
    BEGIN {
      for (i = 1; i < ARGC; i++) {
        path = ARGV[i]
        gsub(/%/, "%25", path)
        gsub(/\n/, "%0A", path)
        print path
      }
      exit
    }'
}
list_files -mindepth 2 -maxdepth 2 -name entity.md > "$TMP_ROOT/nodes.list"
list_files -mindepth 3 -name '*.md' ! -name entity.md > "$TMP_ROOT/edges.list"

if ! BRANCH=$(git branch --show-current 2>/dev/null); then
  BRANCH="unknown"
fi
[ -n "$BRANCH" ] || BRANCH="unknown"
if ! REMOTE_URL=$(git remote get-url origin 2>/dev/null); then
  REMOTE_URL="local"
fi
BADGE="${REMOTE_URL%/}"
BADGE="${BADGE##*/}"
case "$BADGE" in
  *:*) BADGE="${BADGE##*:}" ;;
esac
BADGE="${BADGE%.git}"
[ -n "$BADGE" ] || BADGE="local"

# 空图也需要四个有效的（空）数据流。
for stream in nodes edges node-content edge-content; do
  : > "$TMP_ROOT/$stream.jsonl"
done

cat > "$HTML_STAGE" <<'HTML_HEAD'
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1">
  <title>perstate graph</title>
  <style>
    :root { color-scheme: light; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
    * { box-sizing: border-box; }
    body { margin: 0; overflow: hidden; color: #1f2937; background: #fff; }
    #header { height: 68px; padding: 11px 22px; display: flex; align-items: center; justify-content: space-between; gap: 20px; color: #e5e7eb; background: linear-gradient(135deg, #111827, #172554); }
    #header-main { min-width: 0; }
    #header h1 { margin: 0; font-size: 18px; font-weight: 650; }
    #branch, #counts, #layout-status { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    #branch { margin-top: 2px; color: #a5b4c7; font-size: 11px; }
    #counts { margin-top: 2px; color: #93a4ba; font-size: 11px; }
    #header-side { display: flex; align-items: center; gap: 12px; flex: 0 0 auto; }
    #layout-status { max-width: 280px; color: #a5b4c7; font-size: 11px; }
    #badge { max-width: 240px; padding: 3px 10px; overflow: hidden; color: #cbd5e1; background: rgb(255 255 255 / 10%); border-radius: 999px; font-size: 11px; text-overflow: ellipsis; white-space: nowrap; }
    #graph { width: 100vw; height: calc(100vh - 68px); background: #fff; }
    #status { position: fixed; inset: 68px 0 0; z-index: 50; display: grid; place-items: center; padding: 32px; color: #475569; background: rgb(255 255 255 / 92%); font-size: 14px; text-align: center; }
    #status[hidden] { display: none; }
    #status.error { color: #991b1b; background: rgb(254 242 242 / 96%); }
    #preview { position: fixed; top: 84px; right: 16px; z-index: 100; display: none; width: min(520px, calc(100vw - 32px)); max-height: calc(100vh - 104px); padding: 20px; overflow-y: auto; background: #fff; border: 1px solid #e5e7eb; border-radius: 10px; box-shadow: 0 10px 36px rgb(15 23 42 / 18%); }
    #preview.visible { display: block; }
    #preview-close { position: absolute; top: 8px; right: 10px; width: 32px; height: 32px; padding: 0; color: #94a3b8; background: transparent; border: 0; border-radius: 5px; cursor: pointer; font-size: 20px; }
    #preview-close:hover { color: #1f2937; background: #f1f5f9; }
    #preview-title { margin: 0 34px 12px 0; padding-bottom: 8px; color: #111827; border-bottom: 2px solid #f1f5f9; font-size: 17px; overflow-wrap: anywhere; }
    #preview-content { color: #334155; font-size: 13px; line-height: 1.65; overflow-wrap: anywhere; }
    #preview-content h1, #preview-content h2, #preview-content h3, #preview-content h4, #preview-content h5, #preview-content h6 { margin: 18px 0 8px; color: #172554; line-height: 1.3; }
    #preview-content h1 { font-size: 18px; } #preview-content h2 { font-size: 16px; } #preview-content h3 { font-size: 14px; }
    #preview-content p { margin: 8px 0; white-space: pre-wrap; }
    #preview-content ul, #preview-content ol { margin: 8px 0; padding-left: 24px; }
    #preview-content pre { padding: 10px 12px; overflow-x: auto; background: #f1f5f9; border-radius: 6px; white-space: pre-wrap; }
    #preview-content code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; }
    .meta-table { width: 100%; margin-bottom: 14px; border-collapse: collapse; font-size: 12px; }
    .meta-table td { padding: 4px 7px; border-bottom: 1px solid #f1f5f9; vertical-align: top; }
    .meta-key { width: 96px; color: #64748b; font-weight: 600; white-space: nowrap; }
    .meta-value { color: #334155; white-space: pre-wrap; }
    .body-section { padding-top: 4px; border-top: 1px solid #e5e7eb; }
    .empty { color: #94a3b8; font-style: italic; }
    .relationship-list { margin: 0 0 14px; padding: 10px 10px 10px 28px; background: #f8fafc; border-radius: 6px; }
    .relationship-list button { padding: 2px 0; border: 0; background: none; color: inherit; font: inherit; cursor: pointer; text-decoration: underline; }
    .relationship-list .selected { color: #172554; font-weight: 700; }
    #legend { position: fixed; left: 0; bottom: 0; display: flex; flex-wrap: wrap; gap: 4px 12px; padding: 6px 12px; color: #334155; background: rgb(255 255 255 / 90%); font-size: 12px; pointer-events: none; }
    #legend span::before { display: inline-block; width: 9px; height: 9px; margin-right: 4px; border-radius: 50%; background: var(--color); content: ""; }
    .relationship-id { color: #64748b; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 11px; }
  </style>
</head>
<body>
  <header id="header">
    <div id="header-main">
      <h1>perstate</h1>
      <div id="branch"></div>
      <div id="counts"></div>
    </div>
    <div id="header-side">
      <div id="layout-status">initializing</div>
      <div id="badge"></div>
    </div>
  </header>
  <main id="graph" aria-label="Knowledge graph"></main>
  <div id="legend" aria-label="Entity types"></div>
  <div id="status" role="status" aria-live="polite">Decoding graph data…</div>
  <aside id="preview" aria-label="Graph item preview">
    <button id="preview-close" type="button" aria-label="Close preview">×</button>
    <h2 id="preview-title"></h2>
    <div id="preview-content"></div>
  </aside>
  <script type="text/plain" id="graph-data">
HTML_HEAD
LC_ALL=C VIEW_TMP="$TMP_ROOT" VIEW_BRANCH="$BRANCH" VIEW_BADGE="$BADGE" \
  awk -v maxnodes="$MAX_NODES" -v maxedges="$MAX_EDGES" -f "$SCRIPT_DIR/perstate-view.awk" \
    "$TMP_ROOT/nodes.list" "$TMP_ROOT/edges.list" | base64 >> "$HTML_STAGE"
cat >> "$HTML_STAGE" <<'HTML_BODY'
  </script>
  <script type="module">
    const graphContainer = document.getElementById("graph");
    const statusElement = document.getElementById("status");
    const branchElement = document.getElementById("branch");
    const countsElement = document.getElementById("counts");
    const layoutStatusElement = document.getElementById("layout-status");
    const badgeElement = document.getElementById("badge");
    const previewElement = document.getElementById("preview");
    const previewTitleElement = document.getElementById("preview-title");
    const previewContentElement = document.getElementById("preview-content");
    const closePreviewButton = document.getElementById("preview-close");

    class ViewError extends Error {
      constructor(stage, message, cause) {
        super(message, cause ? { cause } : undefined);
        this.name = "PerstateViewError";
        this.stage = stage;
      }
    }

    const runtime = {
      engine: "sigma",
      graph: null,
      renderer: null,
      stats: {
        nodes: 0,
        edges: 0,
        skippedEdges: 0,
        partial: false,
        layoutMs: 0,
        overlapPairs: 0,
        error: null,
      },
    };
    let resolveReady;
    let rejectReady;
    const ready = new Promise((resolve, reject) => {
      resolveReady = resolve;
      rejectReady = reject;
    });
    ready.catch(() => {});
    const api = {};
    Object.defineProperties(api, {
      ready: { enumerable: true, value: ready },
      engine: { enumerable: true, get: () => runtime.engine },
      graph: { enumerable: true, get: () => runtime.graph },
      renderer: { enumerable: true, get: () => runtime.renderer },
      stats: { enumerable: true, get: () => Object.freeze({ ...runtime.stats }) },
    });
    Object.freeze(api);
    Object.defineProperty(window, "__PERSTATE_VIEW__", { enumerable: true, configurable: false, writable: false, value: api });

    function setLoading(message) {
      statusElement.classList.remove("error");
      statusElement.hidden = false;
      statusElement.textContent = message;
      layoutStatusElement.textContent = message;
    }

    function showError(error) {
      const stage = error && error.stage ? error.stage : "render";
      const message = error instanceof Error ? error.message : String(error);
      runtime.stats.error = `${stage}: ${message}`;
      statusElement.classList.add("error");
      statusElement.hidden = false;
      statusElement.dataset.stage = stage;
      statusElement.textContent = `${stage} error: ${message}`;
      layoutStatusElement.textContent = `${stage} error`;
    }

    function decodePayload() {
      try {
        const encoded = document.getElementById("graph-data").textContent.replace(/\s+/g, "");
        const binary = atob(encoded);
        const bytes = new Uint8Array(binary.length);
        for (let index = 0; index < binary.length; index++) bytes[index] = binary.charCodeAt(index);
        return JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
      } catch (error) {
        throw new ViewError("data", "graph payload is not valid Base64 UTF-8 JSON", error);
      }
    }

    function validatePayload(payload) {
      if (payload?.version !== 1 || !Array.isArray(payload.nodes) || !Array.isArray(payload.edges)) {
        throw new ViewError("data", "expected version 1 graph data with nodes and edges arrays");
      }
      if (payload.meta?.nodes?.rendered !== payload.nodes.length || payload.meta?.edges?.rendered !== payload.edges.length ||
          !payload.contents?.nodes || !payload.contents?.edges) {
        throw new ViewError("data", "graph counts or document maps are incomplete");
      }
      const nodeIds = new Set();
      for (const node of payload.nodes) {
        if (!node || typeof node.id !== "string" || node.id.trim() === "") {
          throw new ViewError("data", "node id must be a non-empty string");
        }
        if (nodeIds.has(node.id)) throw new ViewError("data", `duplicate node id: ${JSON.stringify(node.id)}`);
        if (typeof ownContent(payload.contents.nodes, node.id) !== "string") {
          throw new ViewError("data", `missing node content: ${JSON.stringify(node.id)}`);
        }
        nodeIds.add(node.id);
      }
      const edgeIds = new Set();
      for (const edge of payload.edges) {
        if (!edge || typeof edge.id !== "string" || edge.id === "") throw new ViewError("data", "edge id must be a non-empty string");
        if (edgeIds.has(edge.id)) throw new ViewError("data", `duplicate edge id: ${JSON.stringify(edge.id)}`);
        if (!nodeIds.has(edge.from) || !nodeIds.has(edge.to)) throw new ViewError("data", `dangling rendered edge: ${JSON.stringify(edge.id)}`);
        if (typeof ownContent(payload.contents.edges, edge.id) !== "string") {
          throw new ViewError("data", `missing edge content: ${JSON.stringify(edge.id)}`);
        }
        edgeIds.add(edge.id);
      }
      return payload;
    }

    function supportsWebGL() {
      try {
        const canvas = document.createElement("canvas");
        return Boolean(canvas.getContext("webgl2") || canvas.getContext("webgl") || canvas.getContext("experimental-webgl"));
      } catch (_error) {
        return false;
      }
    }

    function withTimeout(promise, milliseconds, stage, message) {
      return Promise.race([
        promise,
        new Promise((_, reject) => setTimeout(() => reject(new ViewError(stage, message)), milliseconds)),
      ]);
    }

    function nextFrame() {
      return new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve)));
    }

    function compareIds(left, right) {
      return left < right ? -1 : left > right ? 1 : 0;
    }

    function hash32(value, seed = 2166136261) {
      let hash = seed >>> 0;
      for (let index = 0; index < value.length; index++) {
        hash ^= value.charCodeAt(index);
        hash = Math.imul(hash, 16777619);
      }
      hash ^= hash >>> 16;
      return hash >>> 0;
    }

    function stablePosition(id, count) {
      const first = hash32(id);
      const second = hash32(id, 2246822519);
      const angle = (first / 4294967296) * Math.PI * 2;
      const radius = Math.sqrt((second + 1) / 4294967297) * Math.max(10, Math.sqrt(Math.max(count, 1)) * 2.8);
      return { x: Math.cos(angle) * radius, y: Math.sin(angle) * radius };
    }

    function sunflowerLayout(graph, ids) {
      const goldenAngle = Math.PI * (3 - Math.sqrt(5));
      const spacing = ids.length > 50000 ? 3.2 : ids.length > 20000 ? 3.8 : 4.5;
      ids.forEach((id, index) => {
        const phase = (hash32(id) / 4294967296 - 0.5) * 0.18;
        const angle = index * goldenAngle + phase;
        const radius = spacing * Math.sqrt(index + 0.5);
        graph.mergeNodeAttributes(id, { x: Math.cos(angle) * radius, y: Math.sin(angle) * radius });
      });
    }

    function layoutTier(nodeCount, edgeCount) {
      if (nodeCount > 10000) return { mode: "sunflower", iterations: 0 };
      if (nodeCount < 2 || !edgeCount) return { mode: "stable", iterations: 0 };
      if (nodeCount <= 250) return { mode: "forceatlas2", iterations: 350 };
      if (nodeCount <= 1000) return { mode: "forceatlas2", iterations: 250 };
      if (nodeCount <= 3000) return { mode: "forceatlas2", iterations: 160 };
      return { mode: "forceatlas2", iterations: 80 };
    }

    function forceAtlasSettings(nodeCount) {
      if (nodeCount <= 500) return { gravity: 0.8, scalingRatio: 15, slowDown: 1, barnesHutOptimize: nodeCount > 200, barnesHutTheta: 0.5, adjustSizes: true };
      if (nodeCount <= 2500) return { gravity: 0.3, scalingRatio: 40, slowDown: 2, barnesHutOptimize: true, barnesHutTheta: 0.6, adjustSizes: true };
      return { gravity: 0.08, scalingRatio: 90, slowDown: 3, barnesHutOptimize: true, barnesHutTheta: 0.8, adjustSizes: true };
    }

    function collisionGeometry(graph, ids) {
      let minX = Infinity;
      let maxX = -Infinity;
      let minY = Infinity;
      let maxY = -Infinity;
      let maxSize = 1;
      const positions = ids.map((id) => {
        const attributes = graph.getNodeAttributes(id);
        const x = Number.isFinite(attributes.x) ? attributes.x : 0;
        const y = Number.isFinite(attributes.y) ? attributes.y : 0;
        const size = Number.isFinite(attributes.size) ? attributes.size : 1;
        minX = Math.min(minX, x); maxX = Math.max(maxX, x);
        minY = Math.min(minY, y); maxY = Math.max(maxY, y);
        maxSize = Math.max(maxSize, size);
        return { id, x, y, size, radius: 0 };
      });
      const extent = Math.max(maxX - minX, maxY - minY, Math.sqrt(Math.max(ids.length, 1)));
      // Work in graph units, independent of the viewport. Budget a 600px stage
      // for ordinary graphs and cap the area occupied by dots on large graphs.
      const unitsPerPixel = extent / Math.max(600, 4 * maxSize * Math.sqrt(ids.length));
      for (const point of positions) point.radius = point.size * unitsPerPixel;
      return { positions, cellSize: 2 * maxSize * unitsPerPixel, unitsPerPixel };
    }

    // A cell is as wide as the largest dot. Compare only with earlier points
    // in this cell or its eight neighbors, both during layout and on screen.
    function overlapPairs(points, cellSize, onOverlap) {
      const buckets = new Map();
      let pairs = 0;
      for (const point of points) {
        const x = Math.floor(point.x / cellSize);
        const y = Math.floor(point.y / cellSize);
        for (let i = x - 1; i <= x + 1; i++) {
          for (let j = y - 1; j <= y + 1; j++) {
            const candidates = buckets.get(`${i},${j}`);
            if (!candidates) continue;
            for (const other of candidates) {
              const distance = Math.hypot(point.x - other.x, point.y - other.y);
              const minimum = point.radius + other.radius;
              if (distance >= minimum) continue;
              pairs++;
              if (onOverlap) onOverlap(point, other, distance, minimum);
            }
          }
        }
        const key = `${x},${y}`;
        if (!buckets.has(key)) buckets.set(key, []);
        buckets.get(key).push(point);
      }
      return pairs;
    }

    const stagePadding = 30;
    function separateCollisions(graph, ids) {
      if (ids.length < 2) return;
      const { positions, cellSize, unitsPerPixel } = collisionGeometry(graph, ids);
      const maxRounds = ids.length > 20000 ? 16 : ids.length > 10000 ? 24 : ids.length > 5000 ? 40 : 72;
      for (let round = 0; round < maxRounds; round++) {
        for (const point of positions) point.dx = point.dy = 0;
        const pairs = overlapPairs(positions, cellSize, (a, b, distance, minimum) => {
          // Leave a little clearance instead of converging to tangency from below.
          const push = (minimum * 1.04 - distance) / 2;
          const angle = distance ? Math.atan2(a.y - b.y, a.x - b.x)
            : hash32(`${a.id}\u0000${b.id}`) / 4294967296 * Math.PI * 2;
          const dx = Math.cos(angle) * push;
          const dy = Math.sin(angle) * push;
          a.dx += dx; a.dy += dy;
          b.dx -= dx; b.dy -= dy;
        });
        if (!pairs) break;
        for (const point of positions) {
          point.x += point.dx;
          point.y += point.dy;
        }
      }

      // Sigma fits the *final* bounding box to the short side of the stage,
      // while node sizes are CSS pixels. Keep the two sets of radii in sync.
      const span = Math.min(graphContainer.clientWidth, graphContainer.clientHeight) - 2 * stagePadding;
      let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
      for (const { x, y } of positions) {
        minX = Math.min(minX, x); maxX = Math.max(maxX, x);
        minY = Math.min(minY, y); maxY = Math.max(maxY, y);
      }
      const scale = Math.min(1, Math.max(span, 1) * unitsPerPixel / Math.max(maxX - minX, maxY - minY));
      for (const { id, x, y, size } of positions) graph.mergeNodeAttributes(id, { x, y, size: size * scale });
    }

    function screenOverlaps(graph, renderer) {
      let maxRadius = 0;
      const points = graph.mapNodes((id, attributes) => {
        const radius = renderer.scaleSize(attributes.size);
        maxRadius = Math.max(maxRadius, radius);
        return { ...renderer.graphToViewport(attributes), radius };
      });
      return overlapPairs(points, 2 * maxRadius);
    }

    const groupColors = new Map([
      ["domain", "#d25158"], ["concept", "#257de0"], ["technology", "#269856"],
      ["person", "#ab55c6"], ["framework", "#c3641b"], ["insight", "#009887"],
    ]);
    const defaultNodeColor = "#6b7280";

    function nodeColor(group) {
      return groupColors.get(group) || defaultNodeColor;
    }

    function hexToRgb(hex) {
      const match = /^#([a-f\d]{2})([a-f\d]{2})([a-f\d]{2})$/i.exec(hex);
      return match ? { r: parseInt(match[1], 16), g: parseInt(match[2], 16), b: parseInt(match[3], 16) } : { r: 107, g: 114, b: 128 };
    }

    function rgbToHex(red, green, blue) {
      return `#${[red, green, blue].map((value) => Math.max(0, Math.min(255, Math.round(value))).toString(16).padStart(2, "0")).join("")}`;
    }

    function dimColor(hex, amount) {
      const color = hexToRgb(hex);
      return rgbToHex(255 + (color.r - 255) * amount, 255 + (color.g - 255) * amount, 255 + (color.b - 255) * amount);
    }

    function roundedRectanglePath(context, x, y, width, height, radius) {
      if (typeof context.roundRect === "function") {
        context.roundRect(x, y, width, height, radius);
        return;
      }
      const safeRadius = Math.min(radius, width / 2, height / 2);
      context.moveTo(x + safeRadius, y);
      context.lineTo(x + width - safeRadius, y);
      context.quadraticCurveTo(x + width, y, x + width, y + safeRadius);
      context.lineTo(x + width, y + height - safeRadius);
      context.quadraticCurveTo(x + width, y + height, x + width - safeRadius, y + height);
      context.lineTo(x + safeRadius, y + height);
      context.quadraticCurveTo(x, y + height, x, y + height - safeRadius);
      context.lineTo(x, y + safeRadius);
      context.quadraticCurveTo(x, y, x + safeRadius, y);
    }

    function parseFrontmatter(rawContent) {
      const lines = String(rawContent || "").replace(/\r\n?/g, "\n").split("\n");
      if (lines[0] !== "---") return { metadata: [], body: lines };
      let closing = -1;
      for (let index = 1; index < lines.length; index++) {
        if (lines[index] === "---") { closing = index; break; }
      }
      if (closing < 0) return { metadata: [], body: lines };
      const metadata = [];
      let current = null;
      for (const line of lines.slice(1, closing)) {
        const item = /^\s+-\s+(.*)$/.exec(line);
        if (item && current) {
          current.values.push(item[1].trim());
          continue;
        }
        const field = /^([A-Za-z0-9_.-]+):\s*(.*)$/.exec(line);
        if (!field) continue;
        current = { key: field[1], values: [] };
        if (field[2].trim() && field[2].trim() !== "null" && field[2].trim() !== "[]") current.values.push(field[2].trim());
        metadata.push(current);
      }
      return { metadata: metadata.filter((item) => item.values.length > 0), body: lines.slice(closing + 1) };
    }

    function renderMarkdownSubset(lines, target) {
      const fragment = document.createDocumentFragment();
      let paragraph = [];
      let list = null;
      let code = null;

      const flushParagraph = () => {
        if (!paragraph.length) return;
        const element = document.createElement("p");
        element.textContent = paragraph.join(" ");
        fragment.appendChild(element);
        paragraph = [];
      };
      const closeList = () => { list = null; };
      const flushCode = () => {
        if (code === null) return;
        const pre = document.createElement("pre");
        const element = document.createElement("code");
        element.textContent = code.join("\n");
        pre.appendChild(element);
        fragment.appendChild(pre);
        code = null;
      };

      for (const line of lines) {
        if (code !== null) {
          if (/^\s*```/.test(line)) flushCode();
          else code.push(line);
          continue;
        }
        if (/^\s*```/.test(line)) {
          flushParagraph(); closeList(); code = [];
          continue;
        }
        const heading = /^(#{1,6})\s+(.*)$/.exec(line);
        if (heading) {
          flushParagraph(); closeList();
          const element = document.createElement(`h${heading[1].length}`);
          element.textContent = heading[2];
          fragment.appendChild(element);
          continue;
        }
        const unordered = /^\s*[-*+]\s+(.*)$/.exec(line);
        const ordered = /^\s*\d+[.)]\s+(.*)$/.exec(line);
        if (unordered || ordered) {
          flushParagraph();
          const tagName = ordered ? "ol" : "ul";
          if (!list || list.tagName.toLowerCase() !== tagName) {
            list = document.createElement(tagName);
            fragment.appendChild(list);
          }
          const item = document.createElement("li");
          item.textContent = (ordered || unordered)[1];
          list.appendChild(item);
          continue;
        }
        if (line.trim() === "") {
          flushParagraph(); closeList();
          continue;
        }
        closeList();
        paragraph.push(line.trim());
      }
      flushParagraph();
      flushCode();
      if (!fragment.childNodes.length) {
        const empty = document.createElement("p");
        empty.className = "empty";
        empty.textContent = "(no content available)";
        fragment.appendChild(empty);
      }
      target.appendChild(fragment);
    }

    function renderDocument(rawContent, target) {
      target.replaceChildren();
      const parsed = parseFrontmatter(rawContent);
      if (parsed.metadata.length) {
        const table = document.createElement("table");
        table.className = "meta-table";
        const body = document.createElement("tbody");
        for (const item of parsed.metadata) {
          const row = document.createElement("tr");
          const key = document.createElement("td");
          const value = document.createElement("td");
          key.className = "meta-key";
          value.className = "meta-value";
          key.textContent = item.key;
          value.textContent = item.values.join(", ");
          row.append(key, value);
          body.appendChild(row);
        }
        table.appendChild(body);
        target.appendChild(table);
      }
      const section = document.createElement("div");
      section.className = "body-section";
      renderMarkdownSubset(parsed.body, section);
      target.appendChild(section);
    }

    function ownContent(map, id) {
      return Object.prototype.hasOwnProperty.call(map, id) ? map[id] : undefined;
    }

    // Graphology adjacency and Sigma caches use ordinary objects. Escape only
    // reserved keys and the escape prefix; never change repository IDs in previews.
    function nodeKey(id) {
      return id.startsWith("~") || id in Object.prototype ? `~${id}` : id;
    }

    async function buildView(payload, modules, tier) {
      const Sigma = modules[0].default;
      const { EdgeArrowProgram, NodeCircleProgram } = modules[1];
      const Graph = modules[2].default;
      const forceAtlas2 = modules[3]?.default;
      if (typeof Sigma !== "function" || typeof Graph !== "function" || (tier.iterations && typeof forceAtlas2?.assign !== "function") || !EdgeArrowProgram || !NodeCircleProgram) {
        throw new ViewError("dependency", "esm.sh modules did not expose the expected APIs");
      }

      const nodes = [...payload.nodes].sort((left, right) => compareIds(left.id, right.id));
      const edges = [...payload.edges].sort((left, right) => compareIds(left.id, right.id));
      const graph = new Graph({ multi: true, type: "directed" });
      const degree = new Map(nodes.map((node) => [node.id, 0]));
      for (const edge of edges) {
        degree.set(edge.from, degree.get(edge.from) + 1);
        degree.set(edge.to, degree.get(edge.to) + 1);
      }
      let maximumDegree = 1;
      for (const value of degree.values()) maximumDegree = Math.max(maximumDegree, value);
      const baseSize = nodes.length > 50000 ? 1.3 : nodes.length > 20000 ? 1.6 : nodes.length > 5000 ? 2.1 : nodes.length > 1000 ? 2.8 : 4;
      for (const node of nodes) {
        const position = stablePosition(node.id, nodes.length);
        const nodeDegree = degree.get(node.id);
        graph.addNode(nodeKey(node.id), {
          id: node.id,
          label: typeof node.label === "string" && node.label ? node.label : node.id,
          group: typeof node.group === "string" ? node.group : "",
          color: nodeColor(node.group),
          size: baseSize * (1 + 0.22 * Math.sqrt(nodeDegree / maximumDegree)),
          type: "circle",
          x: position.x,
          y: position.y,
        });
      }
      for (const edge of edges) {
        graph.addEdgeWithKey(edge.id, nodeKey(edge.from), nodeKey(edge.to), {
          label: typeof edge.label === "string" ? edge.label : "",
          color: "#d8dde4",
          size: 0.35,
          type: "arrow",
        });
      }
      runtime.graph = graph;
      const groups = new Set(nodes.map(({ group }) => groupColors.has(group) ? group : "other"));
      if (groups.size > 1) {
        for (const group of [...groupColors.keys(), "other"]) {
          if (!groups.has(group)) continue;
          const item = document.createElement("span");
          item.style.setProperty("--color", nodeColor(group));
          item.textContent = group;
          document.getElementById("legend").appendChild(item);
        }
      }

      const ids = graph.nodes().sort(compareIds);
      setLoading(tier.iterations ? `Computing ForceAtlas2 layout (${tier.iterations} iterations)…` : `Computing ${tier.mode} layout…`);
      await nextFrame();
      const layoutStarted = performance.now();
      try {
        if (tier.mode === "sunflower") {
          sunflowerLayout(graph, ids);
        } else if (tier.iterations) {
          forceAtlas2.assign(graph, { iterations: tier.iterations, settings: forceAtlasSettings(ids.length) });
        }
        for (const id of ids) {
          const attributes = graph.getNodeAttributes(id);
          if (!Number.isFinite(attributes.x) || !Number.isFinite(attributes.y)) {
            const fallback = stablePosition(id, ids.length);
            graph.mergeNodeAttributes(id, fallback);
          }
        }
        separateCollisions(graph, ids);
        runtime.stats.layoutMs = Math.round((performance.now() - layoutStarted) * 10) / 10;
      } catch (error) {
        throw new ViewError("layout", error instanceof Error ? error.message : String(error), error);
      }

      let selectedNode = null;
      let selectedEdge = null;
      let renderer = null;

      function clearSelection() {
        selectedNode = null;
        selectedEdge = null;
        previewElement.classList.remove("visible");
        renderer.refresh();
      }

      // Straight arrows share the same hit target for parallel edges and no
      // target at all for a self-loop. Make each document reachable by name.
      function appendRelations(from, to) {
        const ids = graph.directedEdges(from, to).sort(compareIds);
        if (!ids.length) return;
        const heading = document.createElement("h3");
        heading.textContent = `${from === to ? "Self-loops" : "Relationships"} (${ids.length})`;
        const list = document.createElement("ul");
        list.className = "relationship-list";
        for (const id of ids) {
          const item = document.createElement("li");
          const label = document.createElement("button");
          label.type = "button";
          label.textContent = graph.getEdgeAttribute(id, "label") || "(untyped)";
          label.addEventListener("click", () => showEdge(id));
          if (id === selectedEdge) {
            item.className = "selected";
            label.setAttribute("aria-current", "true");
          }
          const path = document.createElement("span");
          path.className = "relationship-id";
          path.textContent = ` — ${id}`;
          item.append(label, path);
          list.appendChild(item);
        }
        previewContentElement.append(heading, list);
      }

      function showNode(node) {
        selectedNode = node;
        selectedEdge = null;
        const { id, label, group } = graph.getNodeAttributes(node);
        previewTitleElement.textContent = `${label || id} · ${group || "unknown"}`;
        renderDocument(ownContent(payload.contents.nodes, id), previewContentElement);
        appendRelations(node, node);
        previewElement.classList.add("visible");
        previewElement.scrollTop = 0;
        renderer.refresh();
      }

      function showEdge(edge) {
        selectedNode = null;
        selectedEdge = edge;
        const from = graph.source(edge);
        const to = graph.target(edge);
        previewTitleElement.textContent = `${graph.getNodeAttribute(from, "id")} → ${graph.getNodeAttribute(to, "id")}`;
        previewContentElement.replaceChildren();
        appendRelations(from, to);
        const heading = document.createElement("h3");
        heading.textContent = graph.getEdgeAttribute(edge, "label") || "Selected relationship";
        const content = document.createElement("div");
        renderDocument(ownContent(payload.contents.edges, edge), content);
        previewContentElement.append(heading, content);
        previewElement.classList.add("visible");
        previewElement.scrollTop = 0;
        renderer.refresh();
      }

      closePreviewButton.addEventListener("click", clearSelection);

      setLoading("Starting Sigma renderer…");
      await nextFrame();
      try {
        renderer = new Sigma(graph, graphContainer, {
          stagePadding,
          renderLabels: nodes.length <= 20000,
          labelFont: "-apple-system, BlinkMacSystemFont, sans-serif",
          labelSize: 11,
          labelWeight: "500",
          labelColor: { color: "#5a5a6a" },
          labelRenderedSizeThreshold: nodes.length <= 1000 ? 2 : nodes.length > 5000 ? 10 : 3,
          labelDensity: nodes.length <= 250 ? 1 : nodes.length > 5000 ? 0.06 : 0.12,
          labelGridCellSize: 80,
          renderEdgeLabels: false,
          defaultNodeType: "circle",
          nodeProgramClasses: { circle: NodeCircleProgram },
          defaultEdgeType: "arrow",
          edgeProgramClasses: { arrow: EdgeArrowProgram },
          defaultNodeColor,
          defaultEdgeColor: "#d8dde4",
          minCameraRatio: 0.01,
          maxCameraRatio: 10,
          hideEdgesOnMove: true,
          hideLabelsOnMove: nodes.length > 5000,
          zIndex: true,
          enableEdgeEvents: true,
          defaultDrawNodeHover(context, data, settings) {
            if (!data.label) return;
            const fontSize = settings.labelSize || 12;
            const font = settings.labelFont || "sans-serif";
            const weight = settings.labelWeight || "600";
            context.font = `${weight} ${fontSize}px ${font}`;
            const textWidth = context.measureText(data.label).width;
            const nodeSize = data.size || 8;
            const centerX = data.x;
            const centerY = data.y - nodeSize - 10;
            const paddingX = 8;
            const paddingY = 5;
            const width = textWidth + paddingX * 2;
            const height = fontSize + paddingY * 2;
            context.beginPath();
            roundedRectanglePath(context, centerX - width / 2, centerY - height / 2, width, height, 4);
            context.fillStyle = "#fff";
            context.fill();
            context.strokeStyle = data.color || defaultNodeColor;
            context.lineWidth = 2;
            context.stroke();
            context.fillStyle = "#111827";
            context.textAlign = "center";
            context.textBaseline = "middle";
            context.fillText(data.label, centerX, centerY);
            context.beginPath();
            context.arc(data.x, data.y, nodeSize + 4, 0, Math.PI * 2);
            context.strokeStyle = data.color || defaultNodeColor;
            context.lineWidth = 2;
            context.globalAlpha = 0.5;
            context.stroke();
            context.globalAlpha = 1;
          },
          nodeReducer(nodeId, data) {
            const result = { ...data };
            if (selectedNode) {
              if (nodeId === selectedNode) {
                result.color = "#172554";
                result.zIndex = 3;
                result.highlighted = true;
              } else if (graph.hasEdge(nodeId, selectedNode) || graph.hasEdge(selectedNode, nodeId)) {
                result.color = data.color;
                result.zIndex = 2;
                result.highlighted = true;
              } else {
                result.color = dimColor(data.color, 0.22);
                result.zIndex = 0;
              }
            } else if (selectedEdge) {
              const source = graph.source(selectedEdge);
              const target = graph.target(selectedEdge);
              if (nodeId === source || nodeId === target) {
                result.color = "#172554";
                result.zIndex = 2;
                result.highlighted = true;
              } else {
                result.color = dimColor(data.color, 0.22);
              }
            }
            return result;
          },
          edgeReducer(edgeId, data) {
            const result = { ...data };
            if (selectedNode) {
              const source = graph.source(edgeId);
              const target = graph.target(edgeId);
              result.color = source === selectedNode || target === selectedNode ? "#64748b" : dimColor(data.color, 0.3);
            } else if (selectedEdge) {
              result.color = edgeId === selectedEdge ? "#172554" : dimColor(data.color, 0.25);
              result.zIndex = edgeId === selectedEdge ? 2 : 0;
            }
            return result;
          },
        });
        runtime.renderer = renderer;
        graphContainer.dataset.engine = "sigma";
        renderer.on("clickNode", ({ node }) => showNode(node));
        renderer.on("clickEdge", ({ edge }) => showEdge(edge));
        renderer.on("clickStage", clearSelection);
        await withTimeout(new Promise((resolve) => {
          const afterRender = () => {
            renderer.off("afterRender", afterRender);
            resolve();
          };
          renderer.on("afterRender", afterRender);
          renderer.refresh();
        }), 15000, "render", "Sigma did not complete its first frame within 15 seconds");
      } catch (error) {
        if (error instanceof ViewError) throw error;
        throw new ViewError("render", error instanceof Error ? error.message : String(error), error);
      }

      runtime.stats.overlapPairs = screenOverlaps(graph, renderer);
    }

    (async () => {
      try {
        const payload = validatePayload(decodePayload());
        runtime.stats.nodes = payload.nodes.length;
        runtime.stats.edges = payload.edges.length;
        runtime.stats.skippedEdges = Number(payload.meta.edges.skipped) || 0;
        runtime.stats.partial = Boolean(payload.meta.partial);
        branchElement.textContent = `branch: ${String(payload.meta.branch || "unknown")}`;
        badgeElement.textContent = String(payload.meta.badge || "local");
        countsElement.textContent = `nodes: ${payload.meta.nodes.rendered} rendered / ${payload.meta.nodes.scanned} scanned / ${payload.meta.nodes.skipped} skipped · edges: ${payload.meta.edges.rendered} rendered / ${payload.meta.edges.scanned} scanned / ${payload.meta.edges.skipped} skipped (${payload.meta.edges.dangling} dangling, ${payload.meta.edges.limited} limited)${payload.meta.partial ? " · partial" : ""}`;
        if (!supportsWebGL()) throw new ViewError("webgl", "WebGL is unavailable; Sigma requires WebGL");

        setLoading("Loading pinned Sigma dependencies from esm.sh…");
        const tier = layoutTier(payload.nodes.length, payload.edges.length);
        let modules;
        try {
          modules = await withTimeout(Promise.all([
            import("https://esm.sh/sigma@3.0.3?target=es2020"),
            import("https://esm.sh/sigma@3.0.3/rendering?target=es2020"),
            import("https://esm.sh/graphology@0.25.4?target=es2020"),
            tier.iterations ? import("https://esm.sh/graphology-layout-forceatlas2@0.10.1?target=es2020") : null,
          ]), 30000, "dependency", "esm.sh dependency loading timed out after 30 seconds");
        } catch (error) {
          if (error instanceof ViewError) throw error;
          throw new ViewError("dependency", error instanceof Error ? error.message : String(error), error);
        }

        await buildView(payload, modules, tier);
        statusElement.hidden = true;
        layoutStatusElement.textContent = `${tier.mode} · ${runtime.stats.layoutMs} ms · ${runtime.stats.overlapPairs} overlaps`;
        resolveReady(api);
      } catch (error) {
        const normalized = error instanceof ViewError ? error : new ViewError("render", error instanceof Error ? error.message : String(error), error);
        showError(normalized);
        rejectReady(normalized);
      }
    })();
  </script>
</body>
</html>
HTML_BODY

chmod 600 "$HTML_STAGE"
mv -f -- "$HTML_STAGE" "$OUTPUT"
HTML_STAGE=""
FINALIZED=true

echo "图谱已生成: $OUTPUT"
cat "$TMP_ROOT/stats"

if [ "$OPEN_BROWSER" = true ]; then
  if [ "$(uname)" = "Darwin" ]; then
    open "$OUTPUT"
  elif command -v xdg-open >/dev/null 2>&1; then
    xdg-open "$OUTPUT"
  else
    echo "请手动打开: $OUTPUT"
  fi
fi
