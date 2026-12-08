#!/usr/bin/env bash
# Approves a Dependabot pull request and enables auto-merge when every update
# is a patch, or a minor update of a package past 0.x, and the base branch
# requires status checks, which GitHub waits for before it merges. Otherwise
# it leaves the pull request for a person, and turns auto-merge off in case a
# later commit made an eligible pull request ineligible.

set -euo pipefail

# One line for every update that needs a person, if any.
reasons=$(jq -r '
  def major: tostring | ltrimstr("v") | (capture("^(?<m>[0-9]+)\\.") // {}) | .m;
  if length == 0 then "No updates were recognized." else .[] |
    "\(.dependencyName) \(.prevVersion) → \(.newVersion)" as $update |
    if .updateType == "version-update:semver-patch" then empty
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

if [[ -n "${reasons}" ]]; then
  gh pr merge --disable-auto "${PULL_REQUEST}" 2> /dev/null || true
  exit 0
fi

gh pr review --approve "${PULL_REQUEST}" --body "$(printf '%s\n\n%s\n' \
  'Approved automatically: every update is a patch, or a minor update past 0.x. It merges once the required checks pass.' \
  "${updates}")"
gh pr merge --auto --squash "${PULL_REQUEST}"
