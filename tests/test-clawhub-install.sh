#!/bin/bash
# 模拟 ClawHub 解包：脚本没有执行位也应能完成会话绑定、读写和切换分支。
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=perstate-tests GIT_AUTHOR_EMAIL=tests@example.invalid
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"

SKILL_DIR="$TMP/installed skills/@owner/perstate"
mkdir -p "$HOME" "$SKILL_DIR"
cp -R "$ROOT/scripts" "$SKILL_DIR/"
cp "$ROOT/SKILL.md" "$ROOT/SKILL.zh.md" "$SKILL_DIR/"
cd "$SKILL_DIR"
chmod 0644 scripts/*.sh scripts/*.bash
# 宿主可能设置 CDPATH，加载公共库时仍须使用安装目录。
mkdir -p "$TMP/other/scripts"
CDPATH="$TMP/other" bash scripts/perstate-info.sh --status >/dev/null

# 技能命令表是 Agent 的入口，不能只验证手动绕过入口的脚本调用。
for doc in SKILL.md SKILL.zh.md; do
  for script in scripts/perstate-*.sh; do
    grep -Fq "bash \"\$SKILL_DIR/$script\"" "$doc" || {
      printf '%s: missing Bash invocation for %s\n' "$doc" "$script" >&2
      exit 1
    }
  done
done

# 不能只测 --worktree：这会绕开脚本内部的 prepare 调用。
bash scripts/perstate-init.sh --repo "$TMP/state" --branch main --yes >/dev/null
wt=$(bash scripts/perstate-prepare.sh --session-id test)
bash scripts/perstate-info.sh --status --session-id test > "$TMP/status"
grep -Fq '绑定分支: main' "$TMP/status"
bash "$ROOT/tests/gen-synthetic-graph.sh" "$wt" 10 1 >/dev/null
(
  cd "$wt"
  paths=(--path schema/ontology.md)
  for file in entities/*/entity.md entities/*/*/*.md; do paths+=(--path "$file"); done
  bash "$SKILL_DIR/scripts/perstate-commit.sh" --session-id test --message 'test: add fixtures' "${paths[@]}" >/dev/null
)
git -C "$TMP/state" cat-file -e HEAD:entities/syn-entity-10/entity.md
bash scripts/perstate-view.sh --session-id test --no-open --output "$TMP/view.html" > "$TMP/view.log"
grep -Fq 'nodes scanned=10 rendered=10 skipped=0' "$TMP/view.log"
test -s "$TMP/view.html"

# search/info 重建失败时会静默回退，须独立确认索引确实已刷新。
bash scripts/perstate-search.sh --session-id test SEARCHBEACON > "$TMP/search"
grep -Fq 'SEARCHBEACON-10' "$TMP/search"
test "$(bash scripts/perstate-index.sh --session-id test --worktree "$wt" --check)" = fresh
bash scripts/perstate-fork.sh --session-id test --name other >/dev/null
bash scripts/perstate-info.sh --session-id test > "$TMP/info"
grep -Eq '实体数:[[:space:]]+10$' "$TMP/info"
test "$(bash scripts/perstate-index.sh --session-id test --worktree "$(dirname "$wt")/other" --check)" = fresh

# 仅在本地源仓库创建目标分支，验证 switch 不只是改配置并打印成功。
git -C "$TMP/state" branch target main
bash scripts/perstate-switch.sh --session-id test --name target >/dev/null
test -f "$(dirname "$wt")/target/entities/syn-entity-10/entity.md"
bash scripts/perstate-prune.sh 30d --session-id test > "$TMP/prune"
grep -Fq 'bash scripts/perstate-prune.sh 30d --session-id test --execute' "$TMP/prune"
for script in scripts/*.sh scripts/*.bash; do test ! -x "$script"; done
printf 'ClawHub: all commands passed with non-executable scripts.\n'
