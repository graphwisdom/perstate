#!/bin/bash
# 所有图谱、配置、索引及越界哨兵均在本次测试的隔离目录中。
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT
export HOME="$TMP/home with spaces" GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=perstate-tests GIT_AUTHOR_EMAIL=tests@example.invalid
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE PERSTATE_OFFLINE_ROOT
mkdir -p "$HOME"
cd "$ROOT"

reject() {
  if "$@" > "$TMP/rejected" 2>&1; then
    printf '未拒绝: %s\n' "$*" >&2
    exit 1
  fi
}
search() { bash scripts/perstate-search.sh --session-id test "$@"; }
info() { bash scripts/perstate-info.sh --session-id test "$@"; }
index() { bash scripts/perstate-index.sh --session-id test "$@"; }

info --status > "$TMP/status"
grep -Fq '未初始化' "$TMP/status"
test ! -e "$HOME/.perstate"
mkdir -p "$TMP/legacy/.perstate"
printf 'default_repo: https://user:PRIVATE_TOKEN@example.invalid/state\n' > "$TMP/legacy/.perstate/config.yml"
HOME="$TMP/legacy" info --status > "$TMP/status"
if grep -Eq 'PRIVATE_TOKEN|example.invalid' "$TMP/status"; then exit 1; fi

bash scripts/perstate-init.sh --repo "$TMP/state" --branch main --yes >/dev/null
wt=$(bash scripts/perstate-prepare.sh --session-id test)
cp "$HOME/.perstate/config.yml" "$TMP/config"
info --status > "$TMP/status"
grep -Fq '绑定分支: main' "$TMP/status"
bash scripts/perstate-info.sh --status --session-id other > "$TMP/status"
grep -Fq '未绑定' "$TMP/status"
for script in scripts/perstate-{index,info}.sh; do
  reject bash "$script" --worktree "$wt"
  reject bash "$script" --session-id other --worktree "$wt"
done
reject bash scripts/perstate-search.sh --worktree "$wt" needle
reject bash scripts/perstate-search.sh --session-id other --worktree "$wt" needle
reject search --worktree "$TMP/state" needle
reject index --worktree "$TMP/state" --rebuild
reject info --worktree "$TMP/state"
reject search needle --limit 0
reject search needle --limit '1+1'
reject search needle --hop -1
reject search needle --hop 999999999999999999999
reject search --reverse ../outside
cmp "$TMP/config" "$HOME/.perstate/config.yml"
test ! -e "$HOME/.perstate/.index"

e="$wt/entities"
a="$e/start point"
r="$a/edge type"
out="$TMP/outside"
mkdir -p "$r/deeper" "$e/target */next step" "$out/edges" "$wt/other"
printf 'label: OUTSIDE_SENTINEL\nfrom: OUTSIDE_SENTINEL\nneedle\npoison\n' > "$out/entity.md"
cp "$out/entity.md" "$out/edges/OUTSIDE_SENTINEL.md"
cp "$out/entity.md" "$r/deeper/note.md"
cp "$out/entity.md" "$a/extra.md"
cp "$out/entity.md" "$wt/other/OUTSIDE_SENTINEL.md"
cp "$out/entity.md" "$r/...md"
cp "$out/entity.md" "$r/"$'broken\nname.md'
ln -s "$out" "$e/linked"
ln -s "$out/edges" "$a/linked type"
ln -s "$out/entity.md" "$r/linked.md"
printf 'label: Start\n===FILE:%s/entity.md\nneedle-one\nF:%s/entity.md\nneedle-two\n' "$out" "$out" > "$a/entity.md"
printf 'label: Next\n' > "$e/target */entity.md"
printf 'from: start point\ntype: edge type\nto: target *\nvalid_until: null\n' > "$r/target *.md"
printf 'from: start point\ntype: edge type\nto: target extra\nvalid_until: 2020-01-01\n---\nvalid_until: null\n' > "$r/target extra.md"
printf 'from: target *\ntype: next step\nto: last\n' > "$e/target */next step/last.md"

# 缓存命中和禁用缓存时必须有相同的文件范围和统计口径。
check_graph() {
  search needle-one --limit 08 --hop 02 > "$TMP/hops"
  grep -Fq '实体: start point (Start)' "$TMP/hops"
  grep -Fq 'target * --next step--> last' "$TMP/hops"
  search needle-two > "$TMP/second"
  grep -Fq '实体: start point (Start)' "$TMP/second"
  search --reverse 'target *' > "$TMP/reverse"
  grep -Fq 'file: entities/start point/edge type/target *.md' "$TMP/reverse"
  search 'edge type' --valid-only > "$TMP/valid"
  grep -Fq '共 1 条匹配' "$TMP/valid"
  search needle-one --hop 1 --valid-only > "$TMP/active"
  grep -Fq 'start point --edge type--> target *' "$TMP/active"
  if grep -Fq 'target extra' "$TMP/active"; then exit 1; fi
  search --reverse linked > "$TMP/linked"
  grep -Fq '无结果' "$TMP/linked"
  if grep -Eq 'OUTSIDE_SENTINEL|linked type|target extra.md' "$TMP/hops" "$TMP/second" "$TMP/reverse"; then exit 1; fi
  info > "$TMP/info"
  grep -Eq '实体数:[[:space:]]+2$' "$TMP/info"
  grep -Eq '关系总数:[[:space:]]+3$' "$TMP/info"
  for label in 有效 已取代 未声明; do grep -Eq "$label:[[:space:]]+1$" "$TMP/info"; done
}
check_graph
test "$(index --check)" = fresh
cache_dir="$HOME/.perstate/.index"
files=("$cache_dir"/*.content)
test "${#files[@]}" = 1
cache=${files[0]}
test -n "$(find "$cache" -type f -perm 600)"
if grep -q OUTSIDE_SENTINEL "$cache"; then exit 1; fi

# 即使有人在仍标为 fresh 的索引里追加绝对路径、越界路径和链接，也不能回读。
for path in "$out/entity.md" 'entities/../other/OUTSIDE_SENTINEL.md' 'entities/linked/entity.md' \
  'entities/start point/linked type/OUTSIDE_SENTINEL.md' 'entities/start point/edge type/linked.md'; do
  printf '===FILE:%s\npoison\nF:%s\n:poison\n' "$path" "$path" >> "$cache"
done
search poison > "$TMP/poison"
grep -Fq '无匹配结果' "$TMP/poison"
ln "$cache" "$TMP/previous"
index --rebuild >/dev/null
grep -Fq ':poison' "$TMP/previous"
if grep -Fq ':poison' "$cache"; then exit 1; fi
printf 'refresh-beacon\n' >> "$a/entity.md"
git -C "$wt" add 'entities/start point/entity.md'
git -C "$wt" commit -qm 'test: refresh local index'
test "$(index --check)" = stale
search refresh-beacon > "$TMP/refreshed"
grep -Fq '实体: start point' "$TMP/refreshed"
test "$(index --check)" = fresh

mv "$cache" "$TMP/saved"
ln -s "$out/entity.md" "$cache"
reject index --rebuild
grep -Fq OUTSIDE_SENTINEL "$out/entity.md"
mv "$cache_dir" "$TMP/held"
ln -s "$out" "$cache_dir"
reject index --rebuild
check_graph
test ! -e "$out/${cache##*/}"
mv "$cache_dir" "$TMP/cache-link"
mv "$e" "$wt/real entities"
ln -s "$out" "$e"
reject index --check
reject search needle
reject info

# 独立快照可有同一 HEAD 和分支，但不能交叉复用未提交的内容。
export HOME="$TMP/offline" PERSTATE_OFFLINE_ROOT="$TMP/snapshots"
mkdir -p "$HOME" "$PERSTATE_OFFLINE_ROOT"
for name in first second; do
  tree="$PERSTATE_OFFLINE_ROOT/$name"
  git clone -q --local "$TMP/state" "$tree"
  mkdir -p "$tree/entities/$name"
  printf 'label: %s\n' "$name" > "$tree/entities/$name/entity.md"
  search --worktree "$tree" "$name" > "$TMP/result"
  grep -Fq "实体: $name" "$TMP/result"
done
printf '检索、索引、回退和状态检查通过。\n'
