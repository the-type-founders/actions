#!/usr/bin/env bash
# Fails while the pull request changes a Stripe package and no member has
# commented stripe-reviewed since its latest commit.

set -euo pipefail

STRIPE='^(stripe|@stripe/.+)$'

# Print "name version" for every Stripe package a manifest declares or locks.
versions() {
  local path="$1" ref="$2"
  gh api "repos/${GITHUB_REPOSITORY}/contents/${path}?ref=${ref}" \
    -H 'Accept: application/vnd.github.raw+json' 2>/dev/null \
    | jq -r --arg stripe "${STRIPE}" --arg path "${path}" '
        if ($path | endswith("package-lock.json")) then
          (.packages // {}) | to_entries[]
          | select(.key | test("(^|/)node_modules/(stripe|@stripe/[^/]+)$"))
          | "\(.key | sub("^.*node_modules/"; "")) \(.value.version)"
        else
          [.dependencies, .devDependencies, .peerDependencies, .optionalDependencies]
          | map(. // {} | to_entries[]) | .[]
          | select(.key | test($stripe))
          | "\(.key) \(.value)"
        end' \
    | sort -u \
    || true
}

# The files endpoint diffs against the merge base, so compare with it too.
MERGE_BASE=$(gh api "repos/${GITHUB_REPOSITORY}/compare/${BASE_SHA}...${HEAD_SHA}" \
  --jq .merge_base_commit.sha)

changed=()
while read -r path; do
  [[ -z "${path}" ]] && continue
  before=$(versions "${path}" "${MERGE_BASE}")
  after=$(versions "${path}" "${HEAD_SHA}")
  if [[ "${before}" != "${after}" ]]; then
    while read -r line; do
      [[ -n "${line}" ]] && changed+=("${path}: ${line}")
    done < <(diff <(echo "${before}") <(echo "${after}") | grep -E '^[<>]' \
      | sed -e 's/^</removed/' -e 's/^>/added/' || true)
  fi
done < <(gh api --paginate "repos/${GITHUB_REPOSITORY}/pulls/${PULL_REQUEST}/files" \
  --jq '.[] | select(.filename | test("(^|/)package(-lock)?\\.json$")) | .filename')

COMMENTS="repos/${GITHUB_REPOSITORY}/issues/${PULL_REQUEST}/comments"
MARKER="<!-- stripe -->"
REPORT="${RUNNER_TEMP:-/tmp}/stripe.md"

# The previous comment is replaced, so that the latest one reflects the latest
# commit. Posting requires pull-requests: write, which is optional: without
# it, the report is only in the log.
remove() {
  gh api "${COMMENTS}" --paginate \
    --jq ".[] | select(.body | startswith(\"${MARKER}\")) | .id" \
    | xargs -I {} gh api --silent --method DELETE \
      "repos/${GITHUB_REPOSITORY}/issues/comments/{}"
}
post() {
  remove && gh api --silent --method POST "${COMMENTS}" --field "body=@${REPORT}"
}

if [[ ${#changed[@]} -eq 0 ]]; then
  echo "No Stripe changes."
  # A later commit may have dropped the Stripe changes of an earlier one.
  remove || echo "The previous comment has not been removed."
  exit 0
fi

echo "This pull request changes Stripe packages:"
printf '  %s\n' "${changed[@]}"
echo

HEAD_DATE=$(gh api "repos/${GITHUB_REPOSITORY}/commits/${HEAD_SHA}" \
  --jq .commit.committer.date)

# Print "login association" for every stripe-reviewed comment by a person
# after the latest commit, oldest first.
candidates() {
  gh api --paginate "${COMMENTS}" \
    | jq -r --arg since "${HEAD_DATE}" '.[]
      | select(.user.type != "Bot")
      | select(.created_at > $since)
      | select(.body | split("\n") | map(gsub("^\\s+|\\s+$"; "")) | index("stripe-reviewed"))
      | "\(.user.login) \(.author_association)"' 2>/dev/null || true
}

# Whether a commenter counts as a member. The token of a workflow cannot see
# private organization membership, so a private member's comment reads as
# CONTRIBUTOR; anyone who can write to the repository counts as well.
member() {
  local login="$1" association="$2" permission
  case "${association}" in
    OWNER | MEMBER | COLLABORATOR) return 0 ;;
  esac
  permission=$(gh api "repos/${GITHUB_REPOSITORY}/collaborators/${login}/permission" \
    --jq .permission 2>/dev/null || true)
  [[ "${permission}" == "admin" || "${permission}" == "write" ]]
}

# The latest comment by a member wins.
REVIEWER=""
while read -r login association; do
  [[ -z "${login}" ]] && continue
  if member "${login}" "${association}"; then
    REVIEWER="${login}"
  fi
done < <(candidates)

{
  echo "${MARKER}"
  echo
  echo '# Stripe'
  echo
  if [[ -n "${REVIEWER}" ]]; then
    echo '> [!NOTE]'
    echo "> Reviewed by ${REVIEWER} after the latest commit."
  else
    echo '> [!WARNING]'
    echo '> '`
      `'The following Stripe packages have changed. '`
      `'Please check that the pinned apiVersion still matches the new SDK, '`
      `'then comment a line reading exactly `stripe-reviewed`. '`
      `'Only a comment from a member after the latest commit counts.'
  fi
  echo
  echo '<details>'
  echo
  echo '```'
  printf '%s\n' "${changed[@]}"
  echo '```'
  echo
  echo '</details>'
} > "${REPORT}"

if ! post; then
  echo "The report has not been posted as a comment."
fi

if [[ -n "${REVIEWER}" ]]; then
  echo "Reviewed by ${REVIEWER} after the latest commit (${HEAD_DATE})."
  exit 0
fi

echo "::error::Stripe update needs review. Check that the pinned apiVersion" \
  "still matches the new SDK, then comment a line reading exactly" \
  "stripe-reviewed. Only a comment from a member after the latest commit" \
  "(${HEAD_DATE}) counts."
exit 1
