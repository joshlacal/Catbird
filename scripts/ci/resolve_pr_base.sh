#!/usr/bin/env bash
# Print the commit a pull_request job should diff against.
#
# actions/checkout builds refs/pull/N/merge: a synthetic merge of the PR head
# onto the base branch tip *as of the checkout*. github.event.pull_request.base.sha
# is only refreshed when the PR itself is synchronized, so once other commits land
# on the base branch it points at an older commit. Diffing the merge commit against
# that stale SHA attributes every newly landed base-branch change to the PR, and
# ratchet files read from it miss budget changes made on the base branch since.
#
# The merge commit's first parent is the base tip the PR was actually merged onto,
# so that is the correct diff base. When HEAD is not a merge (the job checked out
# the PR head directly), fall back to the merge base with the event's base SHA.
#
# Usage: resolve_pr_base.sh [event-base-sha]
set -euo pipefail

event_base="${1:-}"

if git rev-parse -q --verify 'HEAD^2^{commit}' >/dev/null; then
  git rev-parse 'HEAD^1'
  exit 0
fi

if [[ -n "$event_base" ]] && git cat-file -e "${event_base}^{commit}" 2>/dev/null; then
  git merge-base "$event_base" HEAD
  exit 0
fi

echo "resolve_pr_base.sh: HEAD is not a merge commit and no usable event base SHA was given" >&2
exit 1
