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

if [[ ${#changed[@]} -eq 0 ]]; then
  echo "No Stripe changes."
  exit 0
fi

echo "This pull request changes Stripe packages:"
printf '  %s\n' "${changed[@]}"
echo

HEAD_DATE=$(gh api "repos/${GITHUB_REPOSITORY}/commits/${HEAD_SHA}" \
  --jq .commit.committer.date)

REVIEWER=$(gh api --paginate "repos/${GITHUB_REPOSITORY}/issues/${PULL_REQUEST}/comments" \
  | jq -r --arg since "${HEAD_DATE}" '.[]
    | select(.user.type != "Bot")
    | select(.author_association == "OWNER"
        or .author_association == "MEMBER"
        or .author_association == "COLLABORATOR")
    | select(.created_at > $since)
    | select(.body | split("\n") | map(gsub("^\\s+|\\s+$"; "")) | index("stripe-reviewed"))
    | .user.login' 2>/dev/null | tail -n 1 || true)

if [[ -n "${REVIEWER}" ]]; then
  echo "Reviewed by ${REVIEWER} after the latest commit (${HEAD_DATE})."
  exit 0
fi

cat <<EOF
::error::Stripe update needs review. Check that the repository's pinned Stripe
apiVersion still matches the new SDK, then comment a line reading exactly
stripe-reviewed. Only a comment from a member made after the latest commit
(${HEAD_DATE}) counts.
EOF
exit 1
