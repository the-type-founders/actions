#!/usr/bin/env bash
# Approves a Dependabot pull request and enables auto-merge when every update
# is a patch, or a minor update of a package past 0.x, and the base branch
# requires status checks, which GitHub waits for before it merges. Stripe
# packages are left to a person whatever the update, as the Stripe review
# expects: the pinned apiVersion has to match the new SDK. Every
# commit must be Dependabot's own and signed, so that nobody's code is approved
# in Dependabot's name. Otherwise it leaves the pull request for a person, and
# turns auto-merge off in case a later commit made an eligible pull request
# ineligible. A label records either outcome.

set -euo pipefail

# One line for every update that needs a person, if any.
reasons=$(jq -r '
  def major: tostring | ltrimstr("v") | (capture("^(?<m>[0-9]+)\\.") // {}) | .m;
  if length == 0 then "No updates were recognized." else .[] |
    "\(.dependencyName) \(.prevVersion) → \(.newVersion)" as $update |
    if .dependencyName | test("^(stripe|@stripe/.+)$") then
      "\($update): Stripe updates are reviewed by hand, against the pinned apiVersion"
    elif .updateType == "version-update:semver-patch" then empty
    elif .updateType == "version-update:semver-minor" then
      if (.prevVersion | major) == null then "\($update): the version is not semantic"
      elif (.prevVersion | major) == "0" then "\($update): a minor update before 1.0 may break"
      else empty end
    else "\($update): \(.updateType // "" | ltrimstr("version-update:") | if . == "" then "unknown" else . end) update"
    end
  end' <<< "${DEPENDENCIES:-[]}")

updates=$(jq -r '.[] | "- \(.dependencyName) \(.prevVersion) → \(.newVersion) (\(.updateType // "unknown" | ltrimstr("version-update:")))"' \
  <<< "${DEPENDENCIES:-[]}")

# Auto-merge waits only for required checks: without any, it merges at once.
checks=$(gh api "repos/${GITHUB_REPOSITORY}/branches/${BASE}" \
  --jq '.protection.required_status_checks.contexts // [] | length' 2> /dev/null || echo 0)
if [[ "${checks}" == 0 ]]; then
  reasons+=$'\n'"${BASE} requires no status checks, so nothing would test the update before it merges."
fi

# A commit that someone else pushed onto the branch is not Dependabot's update.
# An unknown author counts as someone else.
if foreign=$(gh api --paginate "repos/${GITHUB_REPOSITORY}/pulls/${PULL_REQUEST_NUMBER}/commits" \
  --jq '.[] | select(.author.login != "dependabot[bot]" or .commit.verification.verified != true)
    | "\(.sha[0:7]) by \(.author.login // .commit.author.name)\(if .commit.verification.verified then "" else ", unsigned" end)"' \
  2> /dev/null); then
  while read -r commit; do
    if [[ -n "${commit}" ]]; then
      reasons+=$'\n'"Commit ${commit} is not Dependabot's own signed commit."
    fi
  done <<< "${foreign}"
else
  reasons+=$'\n'"The commits could not be read to check who made them."
fi
reasons=$(sed '/^$/d' <<< "${reasons}")

{
  echo '# Dependabot'
  echo
  echo "${updates:-No updates were recognized.}"
  echo
  if [[ -z "${reasons}" ]]; then
    echo "Eligible: approved, and merged once the ${checks} required checks pass."
  else
    echo 'Left for a person:'
    echo
    sed 's/^/- /' <<< "${reasons}"
  fi
  if [[ "${DRY_RUN}" == true ]]; then
    echo
    echo '_Dry run: nothing was approved or merged._'
  fi
} | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"

if [[ "${DRY_RUN}" == true ]]; then
  exit 0
fi

APPROVED=auto-approved-dependency
REVIEW=needs-human-review

# Labels make either outcome easy to find later. Failing to set one is worth a
# warning, not a different outcome.
label() {
  local add="$1" remove="$2" color="$3" description="$4"
  gh label create "${add}" --repo "${GITHUB_REPOSITORY}" --color "${color}" --description "${description}" \
    > /dev/null 2>&1 || true
  gh pr edit "${PULL_REQUEST}" --add-label "${add}" > /dev/null \
    || echo "::warning::The ${add} label has not been set."
  # The other label may not exist, in the repository or on the pull request.
  gh pr edit "${PULL_REQUEST}" --remove-label "${remove}" > /dev/null 2>&1 || true
}

if [[ -n "${reasons}" ]]; then
  gh pr merge --disable-auto "${PULL_REQUEST}" 2> /dev/null || true
  label "${REVIEW}" "${APPROVED}" D93F0B 'A Dependabot update that needs a person'
  exit 0
fi

gh pr review --approve "${PULL_REQUEST}" --body "$(printf '%s\n\n%s\n' \
  'Approved automatically: every update is a patch, or a minor update past 0.x. It merges once the required checks pass.' \
  "${updates}")"
gh pr merge --auto --squash "${PULL_REQUEST}"
label "${APPROVED}" "${REVIEW}" 0E8A16 'A Dependabot update approved automatically'
