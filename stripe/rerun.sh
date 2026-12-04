#!/usr/bin/env bash
# Re-runs the failed Stripe review of a pull request after a member comments
# stripe-reviewed. A comment-triggered run reports on the default branch, so
# the pull request's own run has to read the comment.

set -euo pipefail

case "${COMMENT_ASSOCIATION}" in
  OWNER | MEMBER | COLLABORATOR) ;;
  *)
    echo "Ignoring a comment from a ${COMMENT_ASSOCIATION}."
    exit 0
    ;;
esac
if [[ "${COMMENT_USER_TYPE}" == "Bot" ]]; then
  echo "Ignoring a comment from a bot."
  exit 0
fi

# owner/repo/.github/workflows/stripe.yml@refs/heads/main -> stripe.yml
WORKFLOW="${WORKFLOW_REF%@*}"
WORKFLOW="${WORKFLOW##*/}"

# The issue_comment payload has only the pull request's URL, not its head,
# so look the head up.
HEAD_SHA=$(gh api "repos/${GITHUB_REPOSITORY}/pulls/${PULL_REQUEST}" --jq .head.sha)

RUN=$(gh run list \
  --repo "${GITHUB_REPOSITORY}" \
  --workflow "${WORKFLOW}" \
  --commit "${HEAD_SHA}" \
  --event pull_request \
  --limit 1 \
  --json databaseId \
  --jq '.[0].databaseId // empty')

if [[ -z "${RUN}" ]]; then
  echo "No ${WORKFLOW} run for ${HEAD_SHA}; nothing to re-run."
  exit 0
fi

# A run still in progress may have read the comments before this one arrived.
gh run watch "${RUN}" --repo "${GITHUB_REPOSITORY}" > /dev/null || true

CONCLUSION=$(gh run view "${RUN}" --repo "${GITHUB_REPOSITORY}" --json conclusion --jq .conclusion)
if [[ "${CONCLUSION}" == "success" ]]; then
  echo "Run ${RUN} already passed."
  exit 0
fi

echo "Re-running the failed jobs of run ${RUN} for ${HEAD_SHA}..."
gh run rerun "${RUN}" --repo "${GITHUB_REPOSITORY}" --failed
