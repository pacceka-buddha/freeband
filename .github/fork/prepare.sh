#!/bin/bash
# Checks out the branches named in $BRANCHES: the first one, with the others merged into it.
# Runs in a full clone of the fork; nothing is pushed.
set -eo pipefail
read -r -a names <<< "${BRANCHES:-}"
[ "${#names[@]}" -gt 0 ] || { echo "No branch given"; exit 1; }
for b in "${names[@]}"; do
  [[ "$b" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || { echo "Not a branch name: $b"; exit 1; }
  git rev-parse -q --verify "refs/remotes/origin/$b^{commit}" > /dev/null || { echo "The fork has no branch called $b. Push it first."; exit 1; }
done
git config user.name "Fork build"
git config user.email "fork-build@users.noreply.github.com"
git checkout -q --detach "refs/remotes/origin/${names[0]}"
git log -1 --format="${names[0]}: %h %s"
for b in "${names[@]:1}"; do
  if ! git merge -q --no-edit "refs/remotes/origin/$b"; then
    echo "$b does not merge with the branches before it. Files in conflict:"
    git diff --name-only --diff-filter=U
    exit 1
  fi
  git log -1 --format="$b: %h %s" "refs/remotes/origin/$b"
done
