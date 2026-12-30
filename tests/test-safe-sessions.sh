#!/bin/bash
# 会话、目标路径、离线操作之间的边界；只使用本地临时 Git 数据。
set -euo pipefail
S=$(cd "$(dirname "$0")/../scripts" && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export HOME="$T/home" GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=perstate-tests GIT_AUTHOR_EMAIL=tests@example.invalid
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
mkdir -p "$HOME" "$T/bin"
run() { local script="$1"; shift; bash "$S/perstate-$script.sh" "$@"; }
reject() {
  if run "$@" >"$T/out" 2>"$T/err"; then printf '应拒绝: %s\n' "$*" >&2; exit 1; fi
}

# 未配置时仅接受显式限定到独立目录的离线快照，不能凭任意会话名读取。
mkdir -p "$T/fixture/entities" "$T/elsewhere"
reject view --session-id temp --worktree "$T/fixture" --no-open --output "$T/result.html"
export PERSTATE_OFFLINE_ROOT="$T/fixture"
mkdir -p "$T/fixture/entities/node/related/deeper"
printf 'private extra\n' > "$T/fixture/entities/node/related/deeper/note.md"
ln -s "$T/fixture/entities/node/related/deeper/note.md" "$T/fixture/entities/node/entity.md"
run view --session-id temp --worktree "$T/fixture" --no-open --output "$T/result.html" > "$T/view.log"
grep -Fq 'nodes scanned=0 rendered=0 skipped=0; edges scanned=0' "$T/view.log"
ln -s "$T/elsewhere" "$T/fixture/outside"
reject view --session-id temp --worktree "$T/fixture/outside" --no-open --output "$T/other.html"
test ! -e "$T/other.html"

run init --repo "$T/state repo" --branch main --yes >/dev/null
config="$HOME/.perstate/config.yml"
bare="$HOME/.perstate/state repo.git"
sid='item.1-test'
wt=$(run prepare --session-id "$sid")
test "$(run prepare --read --session-id "$sid")" = "$wt"
cp "$config" "$T/before"
reject prepare --read --session-id itemX1-test
reject prepare --read --session-id "$sid" --force-sync
reject prepare --session-id "$sid" --repo "$T/other/state repo"
reject prepare --session-id "$sid" --branch '../outside'
reject prepare --session-id $'other\nkey'
reject switch --session-id "$sid" --name missing
reject fork --session-id "$sid" --name main
cmp "$T/before" "$config"

# 已有配置始终优先，即使显式传离线目录也不能越过绑定。
for cmd in search info view index; do
  case "$cmd" in
    search) args=(sample) ;;
    view) args=(--no-open --output "$T/other.html") ;;
    index) args=(--check) ;;
    info) reject info --session-id "$sid" --worktree "$T/fixture"; continue ;;
  esac
  reject "$cmd" --session-id "$sid" --worktree "$T/fixture" "${args[@]}"
done
reject view --session-id "$sid" --output "$wt/unwanted.html" --no-open
reject view --session-id "$sid" --output "$config" --no-open
test ! -e "$wt/unwanted.html"

# 记录被调用的 Git 子命令，既断言结果，也确认没有悄悄发起网络操作。
export REAL_GIT LOG="$T/git-commands"
REAL_GIT=$(command -v git)
cat > "$T/bin/git" <<'GIT'
#!/bin/bash
printf '%s\n' "$*" >> "$LOG"
exec "$REAL_GIT" "$@"
GIT
chmod 700 "$T/bin/git"
export PATH="$T/bin:$PATH"
run prepare --session-id "$sid" --read >/dev/null
run prepare --session-id "$sid" --no-sync --sync-window 0 >/dev/null
reject prepare --session-id "$sid" --no-sync --branch unknown
reject prepare --session-id "$sid" --no-sync --force-sync
# 本地副本缺失时不能悄悄 clone 或更新配置。
mv "$bare" "$T/held.git"
reject prepare --session-id "$sid" --no-sync
mv "$T/held.git" "$bare"
run info --session-id "$sid" --status >/dev/null
run info --session-id "$sid" >/dev/null
run index --session-id "$sid" --check >/dev/null
run search --session-id "$sid" absent >/dev/null
run view --session-id "$sid" --no-open --output "$T/managed.html" >/dev/null
if grep -Eq '(^| )(clone|fetch|pull|push|ls-remote|remote show|worktree prune)( |$)' "$LOG"; then exit 1; fi
cmp "$T/before" "$config"

# 同名仓库、重定向的 push URL、目录分支不符均须拒绝。
git -C "$bare" remote set-url --push origin "$T/other/state repo"
reject prepare --session-id "$sid" --read
git -C "$bare" config --unset remote.origin.pushurl
git -C "$wt" switch -qc temporary
reject prepare --session-id "$sid" --read
git -C "$wt" switch -q main
ln -s "$T/elsewhere" "$(dirname "$wt")/alias"
reject prepare --session-id "$sid" --branch alias/child
cmp "$T/before" "$config"

# 格式含糊的配置不能被当成首个匹配项使用。
printf '  %s:\n    branch: main\n' "$sid" >> "$config"
reject view --session-id "$sid" --output "$T/other.html" --no-open
cp "$T/before" "$config"
printf 'default_repo: %s\n' "$T/state repo" >> "$config"
reject prepare --session-id "$sid" --read
cp "$T/before" "$config"

# 多段分支可正常绑定；另一个会话不受影响。
run prepare --session-id other --no-sync >/dev/null
run fork --session-id "$sid" --name experiments/test >/dev/null
nested=$(run prepare --session-id "$sid" --read)
test "$nested" = "$(dirname "$wt")/experiments/test"
test "$(run prepare --session-id other --read)" = "$wt"
reject view --session-id "$sid" --worktree "$wt" --output "$T/other.html" --no-open
run switch --session-id "$sid" --name main >/dev/null
test "$(run prepare --session-id "$sid" --read)" = "$wt"
printf 'Sessions: binding, origin, offline reads, side effects and branch isolation passed.\n'
