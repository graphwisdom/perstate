#!/bin/bash
# test-correctness.sh — perstate 质量与正确性测试
# 验证：搜索召回率、图谱完整性、统计准确性与 view inert payload 契约
# 用法: test-correctness.sh
# 退出码: 0 = 全部通过，1 = 有失败

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PERSTATE_SCRIPTS="$PROJECT_ROOT/scripts"
PASS=0
FAIL=0
TMP_DIR=$(mktemp -d)
TEST_HOME="$TMP_DIR/home"
mkdir -p "$TEST_HOME"
export HOME="$TEST_HOME" PERSTATE_OFFLINE_ROOT="$TMP_DIR" GIT_ALLOW_PROTOCOL=file
trap 'rm -rf "$TMP_DIR"' EXIT

pass() {
  echo "  ✅ $1"
  PASS=$((PASS + 1))
}

fail() {
  echo "  ❌ $1"
  FAIL=$((FAIL + 1))
}

assert_eq() {
  local name="$1" expected="$2" actual="$3"
  if [ "$actual" = "$expected" ]; then
    pass "$name"
  else
    fail "$name (期望=$expected, 实际=$actual)"
  fi
}

assert_ge() {
  local name="$1" expected="$2" actual="$3"
  if [ "$actual" -ge "$expected" ]; then
    pass "$name"
  else
    fail "$name (期望≥$expected, 实际=$actual)"
  fi
}

assert_nonempty() {
  local name="$1" value="$2"
  if [ -n "$value" ]; then
    pass "$name"
  else
    fail "$name"
  fi
}

count_substring() {
  local needle="$1"
  awk -v needle="$needle" 'index($0, needle) { count++ } END { print count + 0 }'
}

init_fixture_repo() {
  local graph="$1" branch="$2"
  (
    cd "$graph"
    git init -b "$branch" >/dev/null 2>&1
    git config user.name "perstate tests"
    git config user.email "perstate-tests@example.invalid"
    git add .
    git commit -m "init $branch fixture" >/dev/null
  )
}

generate_rich_view_fixture() {
  local graph="$1"
  mkdir -p \
    "$graph/entities/alpha/links" \
    "$graph/entities/unicode-node" \
    "$graph/entities/proto/links" \
    "$graph/entities/injection/links" \
    "$graph/schema"

  printf '# Test ontology\n' > "$graph/schema/ontology.md"

  cat > "$graph/entities/alpha/entity.md" <<'EOF'
---
id: alpha
label: Alpha
 type_ignored: yes
type: concept
---
# Alpha body

ALPHA SAFE TEXT
EOF

  cat > "$graph/entities/unicode-node/entity.md" <<'EOF'
---
id: unicode-节点
label: 你好，Sigma 🌏
type: technology
---
# Unicode

你好，世界 🌏 · café · Καλημέρα
EOF

  cat > "$graph/entities/proto/entity.md" <<'EOF'
---
id: __proto__
label: Prototype key
type: insight
---
# Prototype

PROTO CONTENT MUST REMAIN OWN DATA
EOF

  cat > "$graph/entities/injection/entity.md" <<'EOF'
---
id: injection
label: </script><script>globalThis.__PERSTATE_INJECTED__=1</script>
type: framework
---
# <img src=x onerror=globalThis.__PERSTATE_INJECTED__=2>

INJECTION BODY MUST RENDER AS SAFE TEXT 你好
EOF

  cat > "$graph/entities/alpha/links/to-unicode-a.md" <<'EOF'
---
from: alpha
to: unicode-节点
type: parallel-a
valid_until: null
---
PARALLEL EDGE A
EOF

  cat > "$graph/entities/alpha/links/to-unicode-b.md" <<'EOF'
---
from: alpha
to: unicode-节点
type: parallel-b
valid_until: null
---
PARALLEL EDGE B 你好
EOF

  cat > "$graph/entities/alpha/links/self.md" <<'EOF'
---
from: alpha
to: alpha
type: self-loop
valid_until: null
---
SELF LOOP CONTENT
EOF

  cat > "$graph/entities/proto/links/to-alpha.md" <<'EOF'
---
from: __proto__
to: alpha
type: prototype-link
valid_until: null
---
PROTO EDGE CONTENT
EOF

  cat > "$graph/entities/injection/links/to-proto.md" <<'EOF'
---
from: injection
to: __proto__
type: injection-link
valid_until: null
---
<script>globalThis.__PERSTATE_INJECTED__=3</script>
EOF

  cat > "$graph/entities/alpha/links/dangling.md" <<'EOF'
---
from: alpha
to: missing-node
type: dangling
valid_until: null
---
THIS EDGE MUST NOT ENTER THE PAYLOAD
EOF
}

cat > "$TMP_DIR/extract_payload.py" <<'PY'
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
raw = base64.b64decode(encoded, validate=True)
payload = json.loads(raw.decode("utf-8", errors="strict"))
json.dump(payload, sys.stdout, ensure_ascii=False, sort_keys=True)
PY

cat > "$TMP_DIR/validate_payloads.py" <<'PY'
import json
import sys

synthetic = json.load(open(sys.argv[1], encoding="utf-8"))
rich = json.load(open(sys.argv[2], encoding="utf-8"))
rich_html = open(sys.argv[3], encoding="utf-8").read()

for name, payload in (("synthetic", synthetic), ("rich", rich)):
    assert set(payload) == {"version", "meta", "nodes", "edges", "contents"}, name
    assert payload["version"] == 1, name
    assert isinstance(payload["nodes"], list), name
    assert isinstance(payload["edges"], list), name
    assert isinstance(payload["contents"], dict), name
    assert isinstance(payload["contents"]["nodes"], dict), name
    assert isinstance(payload["contents"]["edges"], dict), name
    node_ids = [node["id"] for node in payload["nodes"]]
    edge_ids = [edge["id"] for edge in payload["edges"]]
    assert len(node_ids) == len(set(node_ids)), name
    assert len(edge_ids) == len(set(edge_ids)), name
    assert set(payload["contents"]["nodes"]) == set(node_ids), name
    assert set(payload["contents"]["edges"]) == set(edge_ids), name
    assert all(edge["from"] in node_ids and edge["to"] in node_ids for edge in payload["edges"]), name
    assert payload["meta"]["nodes"]["rendered"] == len(payload["nodes"]), name
    assert payload["meta"]["edges"]["rendered"] == len(payload["edges"]), name

assert len(synthetic["nodes"]) == 50
assert len(synthetic["edges"]) == 150
assert synthetic["meta"]["partial"] is False

expected_nodes = {"alpha", "unicode-节点", "__proto__", "injection"}
expected_edges = {
    "entities/alpha/links/self.md",
    "entities/alpha/links/to-unicode-a.md",
    "entities/alpha/links/to-unicode-b.md",
    "entities/injection/links/to-proto.md",
    "entities/proto/links/to-alpha.md",
}
assert {node["id"] for node in rich["nodes"]} == expected_nodes
assert {edge["id"] for edge in rich["edges"]} == expected_edges
assert rich["meta"]["partial"] is False
assert rich["meta"]["nodes"] == {"rendered": 4, "scanned": 4, "skipped": 0}
assert rich["meta"]["edges"] == {
    "rendered": 5,
    "scanned": 6,
    "skipped": 1,
    "dangling": 1,
    "limited": 0,
}
assert "missing-node" not in {node["id"] for node in rich["nodes"]}
assert all(edge["to"] != "missing-node" for edge in rich["edges"])
assert sum(edge["from"] == "alpha" and edge["to"] == "unicode-节点" for edge in rich["edges"]) == 2
assert any(edge["from"] == "alpha" and edge["to"] == "alpha" for edge in rich["edges"])
assert "PROTO CONTENT MUST REMAIN OWN DATA" in rich["contents"]["nodes"]["__proto__"]
assert "你好，世界 🌏 · café · Καλημέρα" in rich["contents"]["nodes"]["unicode-节点"]
assert "</script><script>globalThis.__PERSTATE_INJECTED__=1</script>" in next(
    node["label"] for node in rich["nodes"] if node["id"] == "injection"
)
assert "PARALLEL EDGE B 你好" in rich["contents"]["edges"]["entities/alpha/links/to-unicode-b.md"]
assert "THIS EDGE MUST NOT ENTER THE PAYLOAD" not in json.dumps(rich, ensure_ascii=False)

assert '<script type="text/plain" id="graph-data">' in rich_html
assert "new Sigma(" in rich_html
assert "window, \"__PERSTATE_VIEW__\"" in rich_html
assert "vis-network" not in rich_html
assert "var NODES" not in rich_html
assert "</script><script>globalThis.__PERSTATE_INJECTED__=1</script>" not in rich_html

print(json.dumps({
    "synthetic": {"nodes": len(synthetic["nodes"]), "edges": len(synthetic["edges"])},
    "rich": {
        "nodes": len(rich["nodes"]),
        "edges": len(rich["edges"]),
        "dangling": rich["meta"]["edges"]["dangling"],
    },
}, ensure_ascii=False, sort_keys=True))
PY

echo "perstate 正确性测试"
echo "===================="

echo "1. 生成合成测试图谱..."
GRAPH="$TMP_DIR/test-graph"
bash "$SCRIPT_DIR/gen-synthetic-graph.sh" "$GRAPH" 50 3 >&2
init_fixture_repo "$GRAPH" test

echo "2. 搜索召回率测试..."
BEACON_RESULT=$(HOME="$TEST_HOME" bash "$PERSTATE_SCRIPTS/perstate-search.sh" \
  --worktree "$GRAPH" --session-id test "SEARCHBEACON" --limit 50)
BEACON_FOUND=$(printf '%s\n' "$BEACON_RESULT" | count_substring "SEARCHBEACON-")
assert_eq "搜索找到 SEARCHBEACON 标记" 5 "$BEACON_FOUND"

echo "3. 普通关键词搜索测试..."
BENCH_RESULT=$(HOME="$TEST_HOME" bash "$PERSTATE_SCRIPTS/perstate-search.sh" \
  --worktree "$GRAPH" --session-id test "benchmark" --limit 50)
assert_nonempty "搜索 benchmark 有结果" "$BENCH_RESULT"

echo "4. 反向查找测试..."
REVERSE_RESULT=$(HOME="$TEST_HOME" bash "$PERSTATE_SCRIPTS/perstate-search.sh" \
  --worktree "$GRAPH" --session-id test --reverse syn-entity-1)
REVERSE_FOUND=$(printf '%s\n' "$REVERSE_RESULT" | count_substring "syn-entity")
assert_ge "反向查找 syn-entity-1 有结果" 1 "$REVERSE_FOUND"

echo "5. 多跳遍历测试..."
HOP_GRAPH="$TMP_DIR/hop-graph"
mkdir -p "$HOP_GRAPH/entities/hop-start/depends-on" "$HOP_GRAPH/entities/hop-end"
cat > "$HOP_GRAPH/entities/hop-start/entity.md" <<'EOF'
---
id: hop-start
label: Hop Start
type: concept
---
UNIQUE-HOP-START
EOF
cat > "$HOP_GRAPH/entities/hop-end/entity.md" <<'EOF'
---
id: hop-end
label: Hop End
type: concept
---
Terminal hop node.
EOF
cat > "$HOP_GRAPH/entities/hop-start/depends-on/hop-end.md" <<'EOF'
---
from: hop-start
to: hop-end
type: depends-on
valid_until: null
---
Finite traversal edge.
EOF
init_fixture_repo "$HOP_GRAPH" hop
HOP_RESULT=$(HOME="$TEST_HOME" bash "$PERSTATE_SCRIPTS/perstate-search.sh" \
  --worktree "$HOP_GRAPH" --session-id hop "UNIQUE-HOP-START" --limit 5 --hop 2)
HOP_FOUND=$(printf '%s\n' "$HOP_RESULT" | count_substring "hop-start --depends-on--> hop-end")
assert_eq "多跳遍历找到终点" 1 "$HOP_FOUND"

echo "6. info 统计准确性测试..."
INFO_RESULT=$(HOME="$TEST_HOME" bash "$PERSTATE_SCRIPTS/perstate-info.sh" \
  --worktree "$GRAPH" --session-id test)
INFO_ENTITIES=$(printf '%s\n' "$INFO_RESULT" | awk '/实体数/ { print $NF; exit }')
INFO_RELATIONS=$(printf '%s\n' "$INFO_RESULT" | awk '/关系总数/ { print $NF; exit }')
INFO_VALID=$(printf '%s\n' "$INFO_RESULT" | awk '/├ 有效/ { print $NF; exit }')
INFO_SUPERSEDED=$(printf '%s\n' "$INFO_RESULT" | awk '/├ 已取代/ { print $NF; exit }')
INFO_UNDECLARED=$(printf '%s\n' "$INFO_RESULT" | awk '/└ 未声明/ { print $NF; exit }')
assert_eq "info 实体数" 50 "$INFO_ENTITIES"
assert_eq "info 关系数" 150 "$INFO_RELATIONS"
TOTAL=$((INFO_VALID + INFO_SUPERSEDED + INFO_UNDECLARED))
assert_eq "valid+superseded+undeclared=relation_count" "$INFO_RELATIONS" "$TOTAL"
assert_ge "superseded > 0" 1 "$INFO_SUPERSEDED"

echo "7. 合成图 Base64 payload 完整性测试..."
HTML_OUTPUT="$TMP_DIR/test-view.html"
HOME="$TEST_HOME" bash "$PERSTATE_SCRIPTS/perstate-view.sh" \
  --worktree "$GRAPH" --session-id test --output "$HTML_OUTPUT" --no-open
if [ -s "$HTML_OUTPUT" ]; then
  pass "HTML 文件已生成且非空"
else
  fail "HTML 文件已生成且非空"
fi
python3 "$TMP_DIR/extract_payload.py" "$HTML_OUTPUT" > "$TMP_DIR/synthetic-payload.json"
pass "合成图 inert Base64 payload 可按 UTF-8 JSON 完整解析"

echo "8. 注入、Unicode、__proto__、平行边、dangling、self-loop fixture..."
RICH_GRAPH="$TMP_DIR/rich-graph"
generate_rich_view_fixture "$RICH_GRAPH"
init_fixture_repo "$RICH_GRAPH" rich
RICH_HTML="$TMP_DIR/rich-view.html"
HOME="$TEST_HOME" bash "$PERSTATE_SCRIPTS/perstate-view.sh" \
  --worktree "$RICH_GRAPH" --session-id rich --output "$RICH_HTML" --no-open
python3 "$TMP_DIR/extract_payload.py" "$RICH_HTML" > "$TMP_DIR/rich-payload.json"
PAYLOAD_SUMMARY=$(python3 "$TMP_DIR/validate_payloads.py" \
  "$TMP_DIR/synthetic-payload.json" "$TMP_DIR/rich-payload.json" "$RICH_HTML")
assert_nonempty "nodes/edges/contents 与安全 fixture 契约全部通过" "$PAYLOAD_SUMMARY"
echo "  payload: $PAYLOAD_SUMMARY"

echo "9. 默认星团模式与显式开关..."
for mode in clusters no-clusters; do
  HOME="$TEST_HOME" bash "$PERSTATE_SCRIPTS/perstate-view.sh" \
    --worktree "$RICH_GRAPH" --session-id rich --output "$TMP_DIR/$mode.html" --no-open "--$mode"
done
cmp "$RICH_HTML" "$TMP_DIR/clusters.html"
python3 "$TMP_DIR/extract_payload.py" "$TMP_DIR/no-clusters.html" > "$TMP_DIR/standard-payload.json"
cmp "$TMP_DIR/rich-payload.json" "$TMP_DIR/standard-payload.json"
pass "默认输出与 --clusters 一致，--no-clusters 不改变图数据"

echo "10. 确定性截断、特殊路径和失败时保留已有输出..."
python3 - "$TMP_DIR" "$PERSTATE_SCRIPTS/perstate-view.sh" <<'PY'
import json
import os
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1])
view = sys.argv[2]
graph = root / 'rich-graph'
output = root / 'relative output.html'

def render(nodes='4', edges='5', error=None, target=output):
    result = subprocess.run(
        ['bash', view, '--worktree', graph, '--session-id', 'limits', '--no-open', '--output', target.name],
        cwd=root, capture_output=True, text=True,
        env=dict(os.environ, PERSTATE_VIEW_MAX_NODES=nodes, PERSTATE_VIEW_MAX_EDGES=edges),
    )
    if error:
        assert result.returncode and error in result.stderr, result
        return
    assert result.returncode == 0, result.stderr
    assert output.stat().st_mode & 0o777 == 0o600
    return json.loads(subprocess.check_output([sys.executable, root / 'extract_payload.py', output]))

assert render()['meta']['partial'] is False  # exact limits, plus a dangling edge
payload = render(nodes='002')
assert [n['id'] for n in payload['nodes']] == ['alpha', 'injection']
assert payload['meta']['partial'] is True
assert payload['meta']['edges'] == dict(scanned=6, rendered=1, skipped=5, dangling=1, limited=4)
assert set(payload['contents']['nodes']) == {'alpha', 'injection'}
assert list(payload['contents']['edges']) == ['entities/alpha/links/self.md']
assert render(edges='2')['meta']['edges'] == dict(scanned=6, rendered=2, skipped=4, dangling=1, limited=3)

before = output.read_bytes()
render(nodes='00', error='PERSTATE_VIEW_MAX_NODES')
render(edges='-1', error='PERSTATE_VIEW_MAX_EDGES')
render(target=graph, error='输出路径不能是目录')
invalid = graph / 'entities' / 'zzz' / 'entity.md'
invalid.parent.mkdir()
invalid.write_text('---\nid: alpha\n---\n')
render(nodes='1', error='重复 node id')
invalid.write_text('---\nid: " "\n---\n')
render(nodes='1', error='empty node id')
assert output.read_bytes() == before and not list(root.glob('.perstate-view.*'))

graph = root / 'empty'
graph.mkdir()
empty = render()
assert empty['nodes'] == empty['edges'] == [] and not empty['meta']['partial']
entity = graph / 'entities' / 'a %0A\nfolder' / 'entity.md'
entity.parent.mkdir(parents=True)
body = '---\r\nid: "0"\r\n---\r\n"quoted" \\path\t\x01\x7f\n你好\nid: not-frontmatter\n'
entity.write_bytes(body.encode())
assert render()['contents']['nodes'] == {'0': body}
PY
pass "上限、空图、特殊字符、输出权限、重复与空 ID 校验通过"

echo ""
echo "===================="
echo "通过: $PASS | 失败: $FAIL"
if [ "$FAIL" -gt 0 ]; then
  echo "结果: FAIL"
  exit 1
fi
echo "结果: ALL PASS"
