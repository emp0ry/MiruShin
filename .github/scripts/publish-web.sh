#!/usr/bin/env bash
set -euo pipefail
test "$GITHUB_REPOSITORY" = emp0ry/MiruShin
test "$GITHUB_REF" = refs/heads/main
test "$(gh api "repos/$GITHUB_REPOSITORY/commits/main" --jq .sha)" = "$GITHUB_SHA"

# No repository checkout, Flutter build files or workflow credentials in this tree.
cd "$RUNNER_TEMP/publication"
git init --quiet --initial-branch=web-production
git remote add origin https://github.com/emp0ry/MiruShin.git
git config --local credential.https://github.com.helper '!gh auth git-credential'
git config user.name 'github-actions[bot]'
git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
if [[ -n "$(git ls-remote --heads origin refs/heads/web-production)" ]]; then
  git fetch --quiet --depth 1 --filter=blob:none origin refs/heads/web-production
  git reset --quiet --soft FETCH_HEAD
fi
git add --force -- app release.json
git commit --quiet --allow-empty -m "Publish browser assets from $GITHUB_SHA"
git push origin HEAD:refs/heads/web-production
