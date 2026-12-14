#!/usr/bin/env bash
# Commits the changed files to one fixed branch and keeps one pull request for it up to date.
# Run by action.yml and pull-request/action.yml; every input arrives as an environment variable (see the step's `env`).
set -euo pipefail

: "${GH_TOKEN:?}" "${GH_REPO:?}" "${SERVER_URL:?}" "${FILES:?}" "${BRANCH:?}" "${BASE_BRANCH:?}" "${TITLE:?}"
: "${BODY=}" "${LABELS=}" "${COMMIT_USER_NAME:?}" "${COMMIT_USER_ID:?}" "${GITHUB_OUTPUT:?}"
GITHUB_STEP_SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/null}"

result=""
pr_url=""
finish() {
  local rc=$?
  trap - EXIT
  {
    echo "result=${result}"
    echo "pull-request-url=${pr_url}"
  } >> "${GITHUB_OUTPUT}"
  exit "${rc}"
}
trap finish EXIT

if [[ ! "${BRANCH}" =~ ^[A-Za-z0-9][A-Za-z0-9._/+-]*$ ]] || ! git check-ref-format "refs/heads/${BRANCH}"; then
  echo "::error::'branch' is not a valid branch name"
  exit 1
fi
if [[ "${BRANCH}" == "${BASE_BRANCH}" ]]; then
  echo "::error::'branch' must not be the base branch, because it is overwritten"
  exit 1
fi
if [[ ! "${COMMIT_USER_NAME}" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\[bot\])?$ ]]; then
  echo "::error::'commit-user-name' is not a valid GitHub login"
  exit 1
fi
if [[ ! "${COMMIT_USER_ID}" =~ ^[0-9]+$ ]]; then
  echo "::error::'commit-user-id' must be a number"
  exit 1
fi
author_email="${COMMIT_USER_ID}+${COMMIT_USER_NAME}@users.noreply.github.com"

files=()
while IFS= read -r file; do
  file="${file#"${file%%[![:space:]]*}"}"
  file="${file%"${file##*[![:space:]]}"}"
  [[ -n "${file}" ]] && files+=("${file}")
done <<< "${FILES}"
if [[ ${#files[@]} -eq 0 ]]; then
  echo "::error::'files' names no file"
  exit 1
fi

# The checkout does not persist credentials, so git gets the token from a credential helper that reads it from the
# environment. The token never appears in a command line, a URL or the log.
export GIT_TERMINAL_PROMPT=0
export GIT_CONFIG_COUNT=2
export GIT_CONFIG_KEY_0="credential.${SERVER_URL}.helper"
export GIT_CONFIG_VALUE_0=""
export GIT_CONFIG_KEY_1="credential.${SERVER_URL}.helper"
# shellcheck disable=SC2016 # expanded by the helper when git calls it, not here
export GIT_CONFIG_VALUE_1='!f() { echo username=x-access-token; echo "password=${GH_TOKEN}"; }; f'

# The account the pull requests belong to: the owner of the token if it can be determined (personal access tokens),
# otherwise the commit user (GitHub App tokens).
me="$(gh api user --jq '.login' 2>/dev/null || true)"
[[ -n "${me}" ]] || me="${COMMIT_USER_NAME}"

# Pull requests from the branch, newest first. Assigned separately so that an API failure stops the run.
pulls="$(gh api -X GET "repos/${GH_REPO}/pulls" \
           -f state=all -f sort=created -f direction=desc -f per_page=100 -f head="${GH_REPO%%/*}:${BRANCH}" \
           --jq '.[] | [.number, .state, (if .merged_at then "merged" else "unmerged" end), .user.login, .html_url] | @tsv')"
open_number="" open_url="" open_author=""
last_closed_number="" last_closed_author=""
while IFS=$'\t' read -r number state merged author url; do
  [[ -n "${number}" ]] || continue
  if [[ "${state}" == "open" ]]; then
    [[ -n "${open_number}" ]] || { open_number="${number}"; open_url="${url}"; open_author="${author}"; }
  elif [[ "${merged}" == "unmerged" && -z "${last_closed_number}" ]]; then
    last_closed_number="${number}"
    last_closed_author="${author}"
  fi
done <<< "${pulls}"

if [[ -n "${open_number}" && "${open_author,,}" != "${me,,}" ]]; then
  echo "::error::Pull request #${open_number} from ${BRANCH} was opened by ${open_author}, not by ${me}; not touching it"
  exit 1
fi

# The tip of the branch as it is now. ls-remote also fails loudly on an authentication problem.
old_sha="$(git ls-remote --heads origin "refs/heads/${BRANCH}" | cut -f1)"

git add -- "${files[@]}"
if git diff --cached --quiet -- "${files[@]}"; then
  echo "Nothing to update: ${files[*]} on ${BASE_BRANCH} already has these changes." >> "${GITHUB_STEP_SUMMARY}"
  if [[ -n "${open_number}" ]]; then
    # E.g. the same versions were merged another way: the open pull request is obsolete.
    gh pr close "${open_number}" --delete-branch \
      --comment "Closing: ${files[*]} on \`${BASE_BRANCH}\` already has these changes."
    pr_url="${open_url}"
    result="closed"
    echo "Closed ${open_url}, ${BASE_BRANCH} already has these changes"
  else
    result="up-to-date"
    echo "Nothing to update: ${files[*]} on ${BASE_BRANCH} already has these changes"
  fi
  exit 0
fi

# The version changes, for the log, the step summary and the pull request.
changes="$(git diff --cached --unified=0 -- "${files[@]}" | grep -E '^[+-][A-Za-z0-9]' | sed -E 's/[[:space:]]*\\$//' || true)"
# shellcheck disable=SC2016 # literal backticks of a Markdown code block
summary="$(printf '```diff\n%s\n```\n' "${changes}")"
echo "${summary}" >> "${GITHUB_STEP_SUMMARY}"
echo "${changes}"

# The new content of each file, as blob ids, to compare with what a branch already has.
new_blobs="$(for file in "${files[@]}"; do git rev-parse ":${file}"; done)"
blobs_of() {
  local commit="$1" file
  for file in "${files[@]}"; do git rev-parse --verify --quiet "${commit}:${file}" || echo missing; done
}

if [[ -n "${open_number}" ]]; then
  # The parent of the pull request's commit is the base it was built on.
  git fetch --quiet --no-tags --depth=2 origin "refs/pull/${open_number}/head"
  if [[ "$(blobs_of FETCH_HEAD)" == "${new_blobs}" && "$(blobs_of FETCH_HEAD~1)" == "$(blobs_of HEAD)" ]]; then
    pr_url="${open_url}"
    result="unchanged"
    echo "${open_url} already has this result, nothing to do"
    exit 0
  fi
  # The branch is overwritten, so make sure nobody else committed to it. Merge commits ("Update branch") are fine.
  foreign="$(gh api "repos/${GH_REPO}/pulls/${open_number}/commits" --paginate \
               --jq ".[] | select((.parents | length) == 1 and .commit.author.email != \"${author_email}\") | .sha")"
  if [[ -n "${foreign}" ]]; then
    echo "::error::${BRANCH} has commits by somebody else; not overwriting them. Merge or close ${open_url}."
    exit 1
  fi
elif [[ -n "${last_closed_number}" && "${last_closed_author,,}" == "${me,,}" ]]; then
  # Somebody else closed the last pull request without merging it: do not offer the same result again.
  closed_by="$(gh api "repos/${GH_REPO}/issues/${last_closed_number}" --jq '.closed_by.login // ""')"
  if [[ "${closed_by,,}" != "${me,,}" ]]; then
    git fetch --quiet --no-tags --depth=1 origin "refs/pull/${last_closed_number}/head"
    if [[ "$(blobs_of FETCH_HEAD)" == "${new_blobs}" ]]; then
      result="declined"
      echo "This result was declined in pull request #${last_closed_number}, nothing to do"
      exit 0
    fi
  fi
fi

git checkout --quiet -B "${BRANCH}"
git -c user.name="${COMMIT_USER_NAME}" -c user.email="${author_email}" commit --quiet -m "${TITLE}"
# --force-with-lease: only overwrite the exact commit seen above (or, if there was none, only create the branch), so a
# push from somebody else in the meantime is never clobbered.
git push --quiet --force-with-lease="refs/heads/${BRANCH}:${old_sha}" origin "HEAD:refs/heads/${BRANCH}"

body="$(printf '%s\n\n## Changes\n\n%s\n' "${BODY%$'\n'}" "${summary}")"
if [[ -n "${open_number}" ]]; then
  gh pr edit "${open_number}" --title "${TITLE}" --body "${body}" >/dev/null
  pr_url="${open_url}"
  result="updated"
  echo "Updated ${open_url}"
  exit 0
fi

pr_url="$(gh pr create --head "${BRANCH}" --base "${BASE_BRANCH}" --title "${TITLE}" --body "${body}")"
result="created"
echo "Created ${pr_url}"

# A missing label must not undo a created pull request.
IFS=',' read -r -a label_list <<< "${LABELS}"
for label in "${label_list[@]}"; do
  label="${label#"${label%%[![:space:]]*}"}"
  label="${label%"${label##*[![:space:]]}"}"
  [[ -n "${label}" ]] || continue
  gh pr edit "${pr_url}" --add-label "${label}" >/dev/null || echo "::warning::Could not add the '${label}' label"
done
