# Update hash-pinned requirements

A composite GitHub Action that regenerates hash-pinned requirements files (for
example with `uv pip compile --generate-hashes`) and keeps **one** pull request
with the result up to date. It uses only `git` and the `gh` CLI that are
preinstalled on GitHub-hosted runners.

## Behaviour

- **One pull request, overwritten.** The result always goes to the same branch
  (`bot/update-requirements` by default). When a newer result appears, the
  branch is force-pushed and the open pull request's title and body are
  updated, instead of opening another pull request.
- **No needless pushes.** If the open pull request already has the new result,
  and the base branch's copy of the files has not changed since it was built,
  nothing is pushed (so CI does not rerun every day). If the base branch's
  copy _has_ changed (e.g. a Dependabot pull request touching the same file was
  merged), the branch is rebuilt so it does not conflict.
- **Obsolete pull requests are closed.** If the base branch is already up to
  date, the open pull request is closed with a comment and its branch deleted.
- **Declined results are not offered again.** If somebody else closed the last
  pull request without merging it, the same result is not proposed again; a
  newer result opens a new pull request.
- **Other people's commits are never overwritten.** If the branch contains a
  non-merge commit by someone other than the commit user, the action fails
  instead of force-pushing. Merge commits (the "Update branch" button) are fine.
  Every push uses `--force-with-lease` against the commit the run saw.
- **Only the listed files are committed.**
- **Token handling.** The token is supplied to git through a credential helper
  that reads it from the environment. It never appears in a command line, a URL
  or the log.
- **Labels are best effort** and are only added when the pull request is created.

## Usage

```yaml
name: Update requirements

on:
  push:
    branches: [master]
    paths: [pyproject.toml]
  schedule:
    - cron: "17 1 * * *"
  workflow_dispatch:

# The branch is pushed and the pull request opened with the token passed to the action.
permissions:
  contents: read

concurrency:
  group: update-requirements
  cancel-in-progress: false

jobs:
  update-requirements:
    runs-on: ubuntu-latest
    timeout-minutes: 10
    steps:
      - uses: actions/checkout@v7
        with:
          persist-credentials: false

      - uses: Quantum-Electronic-Devices/update-hash-pinned-requirements@v1
        with:
          github-token: ${{ secrets.BOT_PAT }}
          labels: dependencies, python
          commit-user-name: my-bot
          commit-user-id: 123456
```

A pull request opened with the workflow's own `GITHUB_TOKEN` does not trigger
other workflows (such as CI), so pass a personal access token or a GitHub App
token with permission to push branches and to create, edit and close pull
requests.

## Inputs

| Input              | Default                                                                       | Description                                                                                                                                                    |
| ------------------ | ----------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `github-token`     | (required)                                                                    | Token that may push the branch and manage pull requests.                                                                                                       |
| `python-version`   | `3.14`                                                                        | Python version to set up.                                                                                                                                      |
| `install-command`  | `python3 -m pip install --upgrade pip && python3 -m pip install --group lock` | Installs the tool the regenerate command needs.                                                                                                                |
| `command`          | `scripts/update-requirements.sh --upgrade`                                    | Regenerates the files in place.                                                                                                                                |
| `files`            | `requirements.txt`                                                            | The regenerated files, one per line. Only these are committed.                                                                                                 |
| `branch`           | `bot/update-requirements`                                                     | The one branch the pull request is made from. Never push your own commits to it. It cannot be a prefix of other branches (`a/b` cannot exist next to `a/b/c`). |
| `base-branch`      | the triggering branch                                                         | Branch the pull request targets.                                                                                                                               |
| `title`            | `[pip] Update the hash-pinned requirements`                                   | Pull request title and commit message.                                                                                                                         |
| `body`             | (a short description)                                                         | Pull request body. A diff of the changed pins is appended.                                                                                                     |
| `labels`           |                                                                               | Comma-separated labels added when the pull request is created.                                                                                                 |
| `commit-user-name` | `github-actions[bot]`                                                         | Login the commit is attributed to; should own `github-token`.                                                                                                  |
| `commit-user-id`   | `41898282`                                                                    | Numeric ID of that account (`gh api users/<login> --jq .id`).                                                                                                  |

## Outputs

| Output             | Description                                                              |
| ------------------ | ------------------------------------------------------------------------ |
| `result`           | `created`, `updated`, `unchanged`, `declined`, `closed` or `up-to-date`. |
| `pull-request-url` | URL of the pull request that was created, updated or closed.             |

## Keeping one pull request for other changes

The pull request handling is also available on its own, as the `pull-request` action in this repository. Use it
for any scheduled job that changes files and should keep **one** pull request up to date instead of opening a new
one each time, for example a job that bumps a version in a `Dockerfile`. It behaves as described above: the branch
is overwritten on every change, the title and body are updated, and an open pull request is closed when the files
have no changes any more. Run it whenever the job runs, not only when there is a change, so that it can close a
pull request that is no longer needed.

```yaml
- name: Bump the version
  run: sed -i -E "s/(PYTHON_VERSION=)[0-9.]+/\1${NEW_VERSION}/" Dockerfile

- uses: Quantum-Electronic-Devices/update-hash-pinned-requirements/pull-request@v1
  with:
    github-token: ${{ secrets.BOT_PAT }}
    files: Dockerfile
    branch: bot/update-python
    title: "[Docker] Bump Python to ${{ env.NEW_VERSION }}"
    body: Updates `PYTHON_VERSION` in the Dockerfile.
```

It takes the same inputs as the main action except `python-version`, `install-command` and `command`, and has the
same outputs. `files`, `branch` and `title` are required.
