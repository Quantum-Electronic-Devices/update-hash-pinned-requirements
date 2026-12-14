# Update hash-pinned requirements

A composite GitHub Action that regenerates hash-pinned requirements files (for
example with `uv pip compile --generate-hashes`) and keeps **one** pull request
with the result up to date. The pull request handling is
[Quantum-Electronic-Devices/create-pull-request](https://github.com/Quantum-Electronic-Devices/create-pull-request)
v2: this action sets up Python, runs the regenerate command and passes the result
on to it. For other jobs that should keep one pull request up to date (e.g. a
version bump in a `Dockerfile`), use `create-pull-request` directly.

## Behaviour

The result goes to one fixed branch (`bot/update-requirements` by default) and
one pull request, which is updated when newer versions appear and closed when
the base branch is already up to date. See
[create-pull-request](https://github.com/Quantum-Electronic-Devices/create-pull-request#behaviour)
for the details. Only the files listed in `files` are committed.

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
