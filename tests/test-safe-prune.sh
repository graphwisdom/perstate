#!/bin/bash
# 仅使用临时 HOME 和本地合成仓库，覆盖预览的只读性与执行保护。
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0 GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=perstate-tests GIT_AUTHOR_EMAIL=tests@example.invalid
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"

# 模拟 /tmp 和 /private/tmp 的差异，且安装目录和 HOME 均有空格。
mkdir -p "$TMP/physical/home dir" "$TMP/bin"
ln -s "$TMP/physical" "$TMP/alias"
export HOME="$TMP/alias/home dir"
ln -s "$ROOT/scripts" "$TMP/skill scripts"
PRUNE="$TMP/skill scripts/perstate-prune.sh"
PREPARE="$ROOT/scripts/perstate-prepare.sh"
reject() {
  if bash "$PRUNE" "$@" >/dev/null 2>&1; then
    printf '未拒绝: %s\n' "$*" >&2
    exit 1
  fi
}
for bad in 0d -1d 08d 1+2d 99999999999999999999d 1day --unknown; do reject "$bad"; done
reject 1d 2d
reject --execute --execute
reject --session-id
reject --session-id --execute
reject --session-id 'bad id'
reject --session-id test --session-id other

bash "$ROOT/scripts/perstate-init.sh" --repo "$TMP/state" --branch main --yes >/dev/null
wt=$(bash "$PREPARE" --session-id test)
bare="$HOME/.perstate/state.git"
trees=$(cd "$(dirname "$wt")" && pwd -P)
add_tree() { git -C "$bare" worktree add -q -b "$1" "${2:-$trees/$1}" main; }
keep=(active team/saved dirty staged untracked ignored locked busy hidden split status-error)
for name in "${keep[@]}" old team/free fresh; do add_tree "$name"; done
bash "$PREPARE" --session-id test --branch active --no-sync >/dev/null
bash "$PREPARE" --session-id other --branch team/saved --no-sync >/dev/null

# 默认分支已无绑定；保留相似路径、名称不匹配、符号链接和游离的 worktree。
add_tree outside "$trees-other/outside"
add_tree alias "$TMP/other alias"
ln -s "$TMP/other alias" "$trees/alias"
add_tree mismatch "$trees/wrong"
git -C "$bare" worktree add -q --detach "$trees/detached" main
add_tree stale
mv "$trees/stale" "$TMP/moved"
git -C "$bare" worktree lock --reason $'keep\nlocked' "$trees/locked"
busy_dir=$(git -C "$trees/busy" rev-parse --absolute-git-dir)
: > "$busy_dir/index.lock"
git -C "$bare" config status.showUntrackedFiles no
printf 'dirty\n' >> "$trees/dirty/README.md"
printf 'staged\n' >> "$trees/staged/README.md"
git -C "$trees/staged" add README.md
printf 'local\n' > "$trees/untracked/local"
printf '/secret\n' >> "$bare/info/exclude"
printf 'ignored\n' > "$trees/ignored/secret"
git -C "$trees/hidden" update-index --assume-unchanged README.md
printf 'hidden\n' >> "$trees/hidden/README.md"
git -C "$trees/split" update-index --split-index
splitdir=$(git -C "$trees/split" rev-parse --absolute-git-dir)
mkdir -p "$HOME/.perstate/.index"
printf 'index\n' > "$HOME/.perstate/.index/state__gone.content"
printf 'meta\n' > "$HOME/.perstate/.index/state__gone.meta"
for name in main "${keep[@]}" old team/free wrong detached; do touch -t 200001010000 "$trees/$name"; done
touch -t 200001010000 "$TMP/other alias" "$trees-other/outside" "$trees/old/README.md" "$splitdir"/sharedindex.*
touch -t 200101010000 "$TMP/later"

# 无输出但失败的 status 不是干净状态；记录禁止调用，防止错误被吞掉。
REAL_GIT=$(command -v git)
export REAL_GIT TMP
cat > "$TMP/bin/git" <<'SH'
#!/bin/bash
case " $* " in
  *' fetch '*|*' worktree prune '*|*' --force '*) printf '%s\n' "$*" >> "$TMP/forbidden"; exit 1 ;;
  *' status '*) if [[ "$*" = *'/status-error '* ]]; then : > "$TMP/failed-status"; exit 1; fi ;;
esac
exec "$REAL_GIT" "$@"
SH
chmod +x "$TMP/bin/git"
export PATH="$TMP/bin:$PATH"
git -C "$bare" remote set-url --push origin "$TMP/other"
reject 1d --execute
git -C "$bare" config --unset-all remote.origin.pushurl
cp -R "$HOME/.perstate" "$TMP/before"
git -C "$bare" show-ref > "$TMP/refs"
printf '  - %s\n' "$trees/old" "$trees/team/free" > "$TMP/expected"

bash "$PRUNE" 1d --session-id test > "$TMP/preview"
printf -v cmd '  bash %q 1d --session-id test --execute' "$PRUNE"
grep -Fxq "$cmd" "$TMP/preview"
grep '^  - ' "$TMP/preview" | diff -u "$TMP/expected" -
bash "$PRUNE" > "$TMP/default"
printf -v cmd '  bash %q 30d --execute' "$PRUNE"
grep -Fxq "$cmd" "$TMP/default"
grep '^  - ' "$TMP/default" | diff -u "$TMP/expected" -
test -f "$TMP/failed-status"
diff -r "$TMP/before" "$HOME/.perstate"

# 不传会话也必须保护全部绑定；实际执行与预览使用相同候选。
bash "$PRUNE" 1d --execute > "$TMP/execute"
grep '^  - ' "$TMP/execute" | diff -u "$TMP/expected" -
test ! -e "$trees/old"
test ! -e "$trees/team/free"
test -f "$trees-other/outside/.git"
for name in main "${keep[@]}" fresh wrong detached alias; do test -f "$trees/$name/.git"; done
for shared in "$splitdir"/sharedindex.*; do test "$TMP/later" -nt "$shared"; done
test ! -e "$TMP/forbidden"
git -C "$bare" show-ref | diff -u "$TMP/refs" -
cmp "$TMP/before/config.yml" "$HOME/.perstate/config.yml"
diff -r "$TMP/before/.index" "$HOME/.perstate/.index"
printf 'Prune: local preview and protected worktree checks passed.\n'
