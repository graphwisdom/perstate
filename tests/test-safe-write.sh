#!/bin/bash
# 仅使用临时 HOME 和本地合成仓库，所有入口均通过 Bash 调用。
set -euo pipefail
ROOT=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd -P)
TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT
unset CDPATH GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export HOME="$TMP/home" GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=perstate-tests GIT_AUTHOR_EMAIL=tests@example.invalid
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
mkdir -p "$HOME" "$TMP/outside"
cd "$TMP"
init() { bash "$ROOT/scripts/perstate-init.sh" --yes "$@"; }
save() { bash "$ROOT/scripts/perstate-commit.sh" --session-id test "$@"; }
reject() {
  if "$@" > "$TMP/rejection" 2>&1; then
    printf '第 %s 行应拒绝操作。\n' "${BASH_LINENO[0]}" >&2
    exit 1
  fi
}

# 非空目录不能被接管；无效协议和带凭据的地址不应回显或落盘。
mkdir occupied
printf 'private\n' > occupied/README.md
touch occupied/.hidden
reject init --repo occupied
[[ ! -e occupied/.git && "$(<occupied/README.md)" = private ]]
for repo in http://example.invalid/repo https://token@example.invalid/repo ssh://user:token@example.invalid/repo file:///repo; do
  reject init --repo "$repo"
  if grep -q token "$TMP/rejection"; then exit 1; fi
done
[[ ! -e "$HOME/.perstate/config.yml" ]]

# 已有仓库必须由用户自行开启 updateInstead；已有内容和无关变更均保留。
mkdir "$TMP/existing-home" "$TMP/bare-home"
git init -q -b main existing
printf 'keep\n' > existing/README.md
git -C existing add README.md
git -C existing commit -qm initial
HOME="$TMP/existing-home" reject init --repo existing
if git -C existing config --get receive.denyCurrentBranch; then exit 1; fi
git -C existing config receive.denyCurrentBranch updateInstead
touch existing/private
HOME="$TMP/existing-home" init --repo existing >/dev/null
[[ "$(<existing/README.md)" = keep && -f existing/private ]]
[[ "$(git -C existing diff --name-only HEAD^ HEAD)" = schema/ontology.md ]]
git init -q --bare empty.git
HOME="$TMP/bare-home" init --repo empty.git >/dev/null
git -C empty.git cat-file -e refs/heads/main:schema/ontology.md
if git -C empty.git config --get receive.denyCurrentBranch; then exit 1; fi

# 同名裸仓库也要核对 origin；不允许通过图谱目录软链接在仓库外写入内容。
git init -q -b main linked
git -C linked config receive.denyCurrentBranch updateInstead
ln -s "$TMP/outside" linked/schema
git -C linked add schema
git -C linked commit -qm linked
reject init --repo linked
reject init --repo "$TMP/other/linked"
[[ ! -e outside/ontology.md && ! -e other/linked && ! -e "$HOME/.perstate/config.yml" ]]

init --repo "$TMP/state" --branch main >/dev/null
wt=$(bash "$ROOT/scripts/perstate-prepare.sh" --session-id test)
config="$HOME/.perstate/config.yml"
[[ "$(git -C state config receive.denyCurrentBranch)" = updateInstead ]]
init --branch other >/dev/null
grep -Fxq 'default_branch: other' "$config"
[[ "$(bash "$ROOT/scripts/perstate-prepare.sh" --session-id test --read)" = "$wt" ]]
cp "$config" original
reject init --repo "$TMP/other/state"
reject init --repo "$TMP/another"
[[ ! -e another && ! -e other/state ]]

# 所有拒绝路径在暂存前失败，显式 worktree 也不能绕过绑定。
file='entities/a*/entity.md'
edge='entities/a*/likes/b.md'
mkdir -p "$wt/entities/a*/likes" "$wt/entities/abc" "$wt/entities/link"
touch "$wt/$file" "$wt/$edge" "$wt/entities/abc/entity.md" "$wt/private" outside/entity.md
ln -s "$TMP/outside" "$wt/entities/linked"
ln -s "$TMP/outside/entity.md" "$wt/entities/link/entity.md"
reject save
reject save --worktree "$TMP/state" --path "$file"
reject bash "$ROOT/scripts/perstate-commit.sh" --session-id unbound --worktree "$wt" --path "$file"
for bad in README.md "$wt/$file" entities/../entity.md entities/missing/entity.md entities/linked/entity.md entities/link/entity.md entities/abc/bad.md; do
  reject save --path "$file" --path "$bad"
done
git -C "$wt" diff --cached --quiet
git -C "$wt" add private
reject save --path "$file"
reject init --branch main
[[ "$(git -C "$wt" diff --cached --name-only)" = private ]]
git -C "$wt" restore --staged -- private
git -C "$wt" config remote.origin.pushurl "$TMP/empty.git"
reject init --branch main
reject save --path "$file"
git -C "$wt" config --unset remote.origin.pushurl
cmp original "$config"

# 字面路径只提交获批文件，支持修改与已跟踪文件删除，不自动推送已有本地历史。
printf 'new\n' >> "$wt/schema/ontology.md"
printf 'unrelated\n' >> "$wt/README.md"
save --worktree "$wt" --path "$file" --path "$edge" --path schema/ontology.md >/dev/null
[[ -f "state/$file" && -f "state/$edge" && ! -e state/private && ! -e state/entities/abc/entity.md ]]
[[ -f "$wt/private" && -f "$wt/entities/abc/entity.md" ]]
[[ "$(git -C "$wt" diff --name-only)" = README.md ]]
cmp "$wt/schema/ontology.md" state/schema/ontology.md
rm -- "$wt/$edge"
save --path "$edge" >/dev/null
[[ ! -e "state/$edge" ]]
remote=$(git -C state rev-parse HEAD)
git -C "$wt" commit --allow-empty -qm unrelated
printf 'more\n' >> "$wt/$file"
reject save --path "$file"
reject init --branch main
[[ "$(git -C state rev-parse HEAD)" = "$remote" ]]
git -C "$wt" diff --cached --quiet
cmp original "$config"
printf '安全写入测试通过。\n'
