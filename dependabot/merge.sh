#!/usr/bin/env bash
# Approves and merges a Dependabot pull request when every update is a patch,
# or a minor update of a package past 0.x, and every required status check has
# passed on its head commit. Stripe packages are left to a person whatever the
# update, as the Stripe review expects: the pinned apiVersion has to match the
# new SDK. Every commit must be Dependabot's own and signed, so that nobody's
# code is approved in Dependabot's name, and the merge names the head commit
# that was checked, so that nothing pushed afterwards is merged with it.
#
# The caller runs this as the last job of the build, after the jobs that report
# the required checks, so nothing waits here: a required check that has not
# passed by now leaves the pull request for a person. Auto-merge is not used,
# so repositories can keep it off; with it on, GitHub offers it as the default
# way to merge every pull request. A label records either outcome.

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

# Prints "context<TAB>state" for every required check on the head commit, the
# state being success, failure or pending; a check that has not reported is
# pending. As for branch protection, a neutral or skipped check run passes.
states() {
  local required="$1" runs statuses
  runs=$(mktemp)
  statuses=$(mktemp)
  # Called in a condition, where set -e does not apply: fail explicitly.
  gh api --paginate --slurp \
    "repos/${GITHUB_REPOSITORY}/commits/${HEAD_SHA}/check-runs?per_page=100" > "${runs}" \
    && gh api --paginate --slurp \
      "repos/${GITHUB_REPOSITORY}/commits/${HEAD_SHA}/statuses?per_page=100" > "${statuses}" \
    && jq -nr --slurpfile runs "${runs}" --slurpfile statuses "${statuses}" \
    --argjson required "${required}" '
    ($runs[0] | map(.check_runs[])) as $runs |
    ($statuses[0] | add // []) as $statuses |
    $required[] as $context |
    ([$runs[] | select(.name == $context)] | max_by(.id)) as $run |
    ([$statuses[] | select(.context == $context)] | first) as $status |
    if $run != null then
      if $run.status != "completed" then "pending"
      elif ($run.conclusion | IN("success", "neutral", "skipped")) then "success"
      else "failure" end
    elif $status == null or $status.state == "pending" then "pending"
    elif $status.state == "success" then "success"
    else "failure" end |
    "\($context)\t\(.)"' \
    || { rm -f "${runs}" "${statuses}"; return 1; }
  rm -f "${runs}" "${statuses}"
}

# Without required checks, nothing would test the update. With them, each must
# have passed by now: the caller runs this after the jobs that report them.
required=$(gh api "repos/${GITHUB_REPOSITORY}/branches/${BASE}" \
  --jq '.protection.required_status_checks.contexts // []' 2> /dev/null || echo '[]')
checks=$(jq length <<< "${required}")
if [[ "${checks}" == 0 ]]; then
  reasons+=$'\n'"${BASE} requires no status checks, so nothing would test the update before it merges."
elif current=$(states "${required}" 2> /dev/null); then
  while IFS=$'\t' read -r context state; do
    case "${state}" in
      success) ;;
      failure) reasons+=$'\n'"The required check ${context} failed." ;;
      *) reasons+=$'\n'"The required check ${context} has not finished; is it reported by a job that this one needs?" ;;
    esac
  done <<< "${current}"
else
  reasons+=$'\n'"The required checks could not be read."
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

summary() {
  tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
}

{
  echo '# Dependabot'
  echo
  echo "${updates:-No updates were recognized.}"
  echo
  if [[ -z "${reasons}" ]]; then
    echo "Eligible: the ${checks} required checks passed on ${HEAD_SHA:0:7}, so it is approved and merged."
  else
    echo 'Left for a person:'
    echo
    sed 's/^/- /' <<< "${reasons}"
  fi
  if [[ "${DRY_RUN}" == true ]]; then
    echo
    echo '_Dry run: nothing was approved or merged._'
  fi
} | summary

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
leave() {
  label "${REVIEW}" "${APPROVED}" D93F0B 'A Dependabot update that needs a person'
}

if [[ -n "${reasons}" ]]; then
  leave
  exit 0
fi

# Merge exactly the commit that was checked: if anything was pushed since,
# GitHub refuses the merge.
gh pr review --approve "${PULL_REQUEST}" --body "$(printf '%s\n\n%s\n' \
  "Approved automatically: every update is a patch, or a minor update past 0.x, and the required checks passed on ${HEAD_SHA:0:7}." \
  "${updates}")"
if ! gh pr merge --squash --match-head-commit "${HEAD_SHA}" "${PULL_REQUEST}"; then
  {
    echo
    echo 'Left for a person: the merge failed.'
  } | summary
  leave
  echo "::error::The pull request could not be merged."
  exit 1
fi
label "${APPROVED}" "${REVIEW}" 0E8A16 'A Dependabot update merged automatically'
echo $'\nMerged.' | summary
