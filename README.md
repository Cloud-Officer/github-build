# github-build [![Build](https://github.com/Cloud-Officer/github-build/actions/workflows/build.yml/badge.svg)](https://github.com/Cloud-Officer/github-build/actions/workflows/build.yml)

## Table of Contents

* [Introduction](#introduction)
* [Installation](#installation)
* [Usage](#usage)
  * [Examples](#examples)
  * [Argument Persistence](#argument-persistence)
  * [Auto Scaling Group Rollout](#auto-scaling-group-rollout)
  * [Xcode Cloud Publish](#xcode-cloud-publish)
  * [Test Shards](#test-shards)
  * [Configuration Files](#configuration-files)
  * [Feature Triggers](#feature-triggers)
  * [Required Secrets](#required-secrets)
  * [Maintenance Scripts](#maintenance-scripts)
* [Contributing](#contributing)

## Introduction

This is a GitHub Action build file generator. It will detect and enable linters, enable license check, detect the
languages including dependencies like mongodb, mysql, redis and opensearch, enable the unit tests framework, enable CodeDeploy,
detect custom AWS and Vercel deployments and enable Slack notification.

Alongside `.github/workflows/build.yml`, it generates the companion workflow `auto-approve.yml` (approves pull
requests opened by code owners) and, when a `.dockerhub` file is present, `docker.yml` plus two required `Docker Build`
jobs in `build.yml`. Any legacy
`.github/dependabot.yml` is removed, as CVE alerts are handled through the repository settings instead, and the
retired `.github/workflows/dependencies.yml` and `.github/workflows/soup.yml` are removed on every run.

It will also update the `.gitignore` file and check the repository settings.

The concept is simple. If the build file exists, it will be read and updated. If it does not exist, it will be
generated. Most of the sections are preserved (some are sorted alphabetically).

This tool leverages heavily [ci-actions](https://github.com/Cloud-Officer/ci-actions)
and [soup](https://github.com/Cloud-Officer/soup).

## Installation

Prerequisites are Ruby >= 4.0 and Bundler.

Run `bundle install` to install dependencies, then run the command.

After installation, verify by running:

```bash
./bin/github-build.rb --help
```

## Usage

Run `./bin/github-build.rb` in the root of the project.

```bash
Usage: github-build options

options
        --build_file file            Path to build file
        --excluded_folders excluded_folders
                                     Comma separated list of folder paths to ignore
        --gitignore_config_file file Path to gitignore config file
        --languages_config_file file Path to languages config file
        --linters_config_file file   Path to linters config file
        --options-apt file           Path to APT options file
        --options-mongodb file       Path to MongoDB options file
        --options-mysql file         Path to MySQL options file
        --options-redis file         Path to Redis options file
        --options-opensearch file    Path to OpenSearch options file
        --application_name application_name
                                     Name of the CodeDeploy application
        --asg_rollout_environments environments
                                     After each CodeDeploy deploy, roll out the auto scaling groups of these environments through deploy-runner, e.g. beta1,rc5,prod3
        --asg_rollout_instances instances
                                     Instances whose standalone AMI is built and auto scaling group rolled out (default: the CodeDeploy application name)
        --organization organization  GitHub organization
        --force_codedeploy_setup     Force executing the setup step in CodeDeploy even if not technically required
        --get_ignored_folders        Output ignored folders as JSON and exit
        --ignored_linters ignored_linters
                                     Ignore linter keys in linter config file
        --no_strict_version_check [keys]
                                     Do not auto-update when VERSION options do not match recommended defaults (a version file still moves to the latest patch of its minor); optionally only for a comma separated list of languages or services, e.g. php,mysql
        --test_shards test_shards    Split unit tests into parallel jobs, e.g. test=4,test:system=2,jest=3 (keys: test, test:system, jest)
        --xcode_cloud_publish        On a version tag, publish the notarized macOS application Xcode Cloud built to AWS S3
        --sync_required_status_checks
                                     When branch protection requires checks that are no longer generated, overwrite the remote check list with the expected one without asking (useful when renaming jobs/matrix values)
        --skip_semgrep               Skip Semgrep
        --skip_gitignore             Skip update of gitignore file
        --skip_license_check         Skip license check
        --skip_repository_settings   Skip check of repository settings
        --skip_slack                 Skip slack
    -h, --help                       Show this message
```

Create a [Github personal access token](https://github.com/settings/tokens) and set it in the `GITHUB_TOKEN`
environment variable to enable the repository settings check.

The default branch is protected by a repository ruleset named `github-build`, which targets `~DEFAULT_BRANCH`. On the
first run against a repository that still has a classic branch protection rule, its required checks, pull request
bypass allowances and review dismissal restrictions are carried over to the ruleset. The classic rule is then deleted,
but only once the ruleset is confirmed active. Do not use GitHub's **Convert to ruleset** button: `github-build`
manages the ruleset itself.

### Examples

On this repository.

```bash
./bin/github-build.rb --skip_slack --skip_repository_settings

Generating build file...
Reading current build file .github/workflows/build.yml...
    Detecting linters...
        Enabling Actionlint...
        Enabling Markdownlint...
        Enabling Rubocop...
        Enabling Semgrep...
        Enabling ShellCheck...
        Enabling Trivy...
        Enabling Yamllint...
    Adding soup...
    Detecting languages...
        Enabling Shell Script...
        Enabling Ruby...
    Adding PR body check...
    Adding auto-approve workflow...
Updating .gitignore...
    Detected templates: eclipse, emacs, jetbrains, linux, macos, netbeans, nova, ruby, rubymine, sublimetext, vim, visualstudiocode, windows
    Custom patterns: Claude Code, Claude Code skill review artifacts, Cursor, GitHub Copilot, OpenAI Codex, Credentials
```

Dropping `--skip_repository_settings` adds a `Configuring repository settings...` section at the end, which requires
`GITHUB_TOKEN` to be set.

### Argument Persistence

When you run `github-build` with command-line arguments, they are saved as a comment on the first line of the
generated build file:

```yaml
# github-build --skip_slack
---
name: Build
```

On subsequent runs, if you invoke `github-build` with **no arguments**, it automatically reads and re-applies the
saved arguments from the build file. This means you only need to specify your flags once.

To change the persisted arguments, either:

* Run `github-build` again with the new set of flags, or
* Edit the `# github-build ...` comment at the top of the build file directly

One-shot flags are never persisted: `--sync_required_status_checks` is stripped from the saved comment so it only
applies to the run where it is passed. Flags on the tool's removed-options list — options that were dropped from the
CLI — are stripped from a saved header with a warning on the next run, so old headers self-heal instead of failing.

### Auto Scaling Group Rollout

With `appspec.yml`, `--asg_rollout_environments` adds a step after each environment's CodeDeploy deploy that builds
the AMIs of the standalone instances and rolls the auto scaling groups out through the account's `deploy-runner`
CodeBuild project (`cloud-officer/ci-actions/codedeploy/asg-rollout`). Each environment goes to the deploy job of its
tier: `beta1` and `beta2` run in `Beta Deploy`, one after the other, and `prod3` in `Prod Deploy`.
`--asg_rollout_instances` lists the instances to build and roll (`api`, `grpc`, `worker`, `ml`) and defaults to the
CodeDeploy application name. The step uses the AWS credentials of the other deploy steps, which must be allowed to
start and follow `deploy-runner` builds (the `ci` policy of the aws repository's codedeploy stack).

```bash
github-build --asg_rollout_environments beta1,prod3 --asg_rollout_instances api,worker
```

### Xcode Cloud Publish

`--xcode_cloud_publish` adds a `macOS Publish` job that runs on tags, after the other jobs. For a version tag (`3.13`)
it waits for the Xcode Cloud build, verifies the notarized application and uploads it with its SHA-256 to
`s3://<bucket>/<repository>/<tag>/` (`cloud-officer/ci-actions/xcode-cloud/publish`). The job is skipped until
`XCODE_CLOUD_BUCKET` is set, and clearing it switches the job off again.

| Setting | Kind | Value |
| --- | --- | --- |
| `XCODE_CLOUD_BUCKET` | Variable | S3 bucket |
| `APPLE_TEAM_ID` | Variable | Apple team that signs the application |
| `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY` | Secret | App Store Connect API key that can read Xcode Cloud builds |
| `AWS_ROLE_TO_ASSUME`, `AWS_DEFAULT_REGION` | Variable, secret | AWS role and region, as for the other deploy jobs |

```bash
github-build --xcode_cloud_publish
```

### Test Shards

`--test_shards` splits slow unit tests into parallel jobs. Each key takes a shard count from 1 to 32:

* `test` and `test:system`: Rails unit and system tests (needs `bin/rails` and a `test/` directory). List every task
  to run: `test=4,test:system=2`, or `test:system=1` to run system tests unsplit.
* `jest`: Jest, using its built-in `--shard`.

```bash
github-build --test_shards test=4,test:system=2
```

The unit-test job becomes one shard job per task, with a `shard` matrix. Rails shards take the sorted test files
round-robin; system files only go to `test:system`. The original job keeps its id and name and turns into a small
aggregator that passes only when its shards succeed, so required status checks such as `Ruby Unit Tests (test)` and
deploy-job conditions do not change.

The existing test step is the template: its env and other lines are kept, and only the test command is rewritten. On
the `bin/rails` line the task (`test`, `test:system` or `${{matrix.task}}`) becomes the shard's files, in a separate
`bin/rails test` call preceded by the line's other tasks plus `test:prepare` (so hooks such as `tailwindcss:build`
still run); on the `jest` line `--shard=i/N` is
appended. A shard fails when no test file is found at all. Generation stops with an error if that line cannot be found. Removing the flag
regenerates the single job.

When a sharded Rails app has `simplecov` in `Gemfile.lock`, the shards also measure coverage across the whole suite.
Each shard test step gets `SIMPLECOV_SHARD: ${{matrix.shard}}` and an `Upload Coverage` step uploads its
`coverage/.resultset.json`. The aggregator's first task leg then runs the job's setup steps, downloads every shard result
set and merges them with `SimpleCov.collate`, which reads the app's `.simplecov`: its `minimum_coverage` fails the check
on the merged figure. Keep the floor out of the shards, since each one runs only part of the suite:

```ruby
# .simplecov
SimpleCov.configure do
  load_profile 'rails'
  enable_coverage :branch
  minimum_coverage line: 80, branch: 80 unless ENV.key?('SIMPLECOV_SHARD')
end
```

`test/test_helper.rb` then starts it with `require 'simplecov'` and `SimpleCov.start`.

### Configuration Files

`github-build` ships sensible defaults under `config/`. Each file below can be overridden with a CLI flag pointing at
your own copy; the path is resolved relative to the `github-build` installation directory, not the current project.
Required keys are validated at startup — a missing key fails fast with a clear `ConfigError`.

#### Linters (`--linters_config_file`, default `config/linters.yaml`)

A map of linter id → definition. Each entry **must** define `short_name`, `long_name`, `uses`, `path`, and
`pattern`. Optional keys: `condition` (a GitHub Actions `if:` expression), `config` (a single config file name or
a list of names when a linter ships several, e.g. Trivy's `["trivy.yaml", ".trivyignore"]`; a name may
include a directory, e.g. Brakeman's `config/brakeman.yml`, bundled under `config/linters/config/`), `preserve_config`
(keep the project's existing config instead of overwriting it), `content_match` / `content_match_pattern` (filter
matched files by their contents), `shebang_match` (regex matched against the first line of extensionless files, so
a widened `pattern` can be narrowed back down — used by ShellCheck for shell tools installed onto `PATH`),
`reviewdog` (the linter reports through reviewdog, so the step receives the job's `GITHUB_TOKEN` instead of the
org PAT), and `permissions` (job-level permissions override).

```yaml
actionlint:
  short_name: Actionlint
  long_name: Github Actions Linter
  uses: cloud-officer/ci-actions/linters/actionlint
  path: ".github/workflows"
  pattern: ".*\\.(yml|yaml)$"
  condition: "github.event_name == 'pull_request'" # optional
  config:                                           # optional (string or list)
```

#### Languages (`--languages_config_file`, default `config/languages.yaml`)

A map of language id → definition. Each entry **must** define `short_name` and `long_name`, and an entry that
declares `file_extension` **must** also declare `dependencies` as a list (an empty list is fine). Common optional
keys: `file_extension`, `version_files[]`, `setup_options[]` (each `{ name, value }`), `runs-on` (runner family
`ubuntu`/`macos` or an explicit image, defaults to `ubuntu`), `cache_option` and `cache_dependency_path_option`
(names of the setup options that enable dependency caching and pass the lockfile paths to hash — both are needed
together), `dependencies[]` (each with at least `dependency_file`, plus
`package_manager_name`/`package_manager_default`/`package_manager_update`, optional `package_manager_once` for a
command that installs a tool system-wide rather than a directory's dependencies, `cache_name` feeding
`cache_option`, `install_dirs[]` and `*_dependency` service markers), `unit_test_framework_name`,
`unit_test_framework_default`, `failure_artifacts[]` (each `{ marker, paths[] }`: when the `marker` glob matches at the
repo root, the unit test job uploads `paths` as an artifact on failure; a malformed entry is rejected).

A top-level `excluded_dirs[]` is the single source of truth for directories skipped everywhere: file scanning
(combined with every dependency entry's `install_dirs`), `.gitignore` template detection, and the
`ghb:excluded-dirs:start` / `ghb:excluded-dirs:end` block regenerated inside each managed linter config
(`.eslintrc.json`, `.flake8`, `.bandit`, `.yamllint.yml`, `.pmd.xml`, `.semgrepignore`, `.cfnlintrc`,
`.swiftlint.yml`, `.markdownlint-cli2.yaml`, `trivy.yaml`). `--get_ignored_folders` prints that resolved list as
JSON.

```yaml
ruby:
  short_name: ruby
  long_name: Ruby
  file_extension: rb
  version_files:
    - .ruby-version
  dependencies:
    - dependency_file: Gemfile
      package_manager_name: Bundler
      package_manager_default: bundle install
      package_manager_update: bundle config set frozen false ; bundle update --all
  unit_test_framework_name: RSpec
  unit_test_framework_default: bundle exec rspec --format documentation
```

#### Service options (`--options-apt`, `--options-mongodb`, `--options-mysql`, `--options-redis`, `--options-opensearch`)

Each file has a top-level `options:` list; every entry **must** define `name` (an optional `value` becomes the
default). These map to environment variables consumed by the generated setup step.

```yaml
options:
  - name: apt-packages
    value:
```

#### Gitignore (`--gitignore_config_file`, default `config/gitignore.yaml`)

* `always_enabled:` — list of [gitignore.io](https://gitignore.io) template names always included.
* `extension_detection:` — map of template → detection rule (`extensions[]`, `files[]`, and/or
  `packages: { <file>: [<regex>...] }`); the template is added when the project matches.
* `custom_patterns:` — map of group → `{ patterns: [...] }`, always appended under a section delimited by
  `# BEGIN Managed patterns` / `# END Managed patterns` markers. The groups cover AI tool directories and
  credential files (`.env*`, `.envrc`, `.npmrc`, private keys, signing certificates and keystores), with `!`
  exceptions for committable files such as `.env.example`, `.env.test` and AWS RDS CA bundles. An existing
  `# BEGIN AI Assistants` section is replaced on regeneration.

The fetched gitignore.io template is validated before `.gitignore` is written: a body over 1 MB, not valid
UTF-8, containing control characters, looking like HTML, missing the `# Created by` / `# End of` gitignore.io
framing, or containing a bare `!`, a line over 1024 characters, a trailing unescaped backslash, or a catch-all
pattern such as `*` or `/**` makes the run fail with a `ConfigError` and leaves `.gitignore` untouched.

```yaml
always_enabled:
  - linux
  - macos
custom_patterns:
  claudecode:
    patterns:
      - "# Claude Code"
      - ".claude/"
```

#### External actions (`config/actions.yaml`, no CLI override)

A map of external (non `cloud-officer/*`) action name → pinned version, used as the single source of truth for the
third-party actions emitted into generated workflows. It has no CLI flag: the weekly
`.github/workflows/external-actions-bump.yml` cron bumps these entries to the latest upstream major and opens a pull
request for review. `cloud-officer/*` actions are versioned separately. The file must be a non-empty map of
action name to version string.

```yaml
actions/checkout: v7
peter-evans/create-pull-request: v8
```

### Feature Triggers

Certain features are automatically activated based on the presence of specific files or directories in the
repository. No CLI flags are needed for these; they are detected on every run.

| File / Directory | Effect | How to Disable |
| ---------------- | --------------------------------------------------------------------------------------------------------- | ----------------------------------- |
| `.aws` | Adds an AWS commands job to the workflow | Remove the `.aws` file |
| `appspec.yml` | Adds CodeDeploy and environment deployment jobs (`beta_deploy`, `rc_deploy`, `prod_deploy`) | Remove `appspec.yml` |
| `vercel.json` (or a `"vercel"`/`"next"` dependency in `package.json`) | Adds Vercel deployment jobs (`beta_deploy`, `rc_deploy`, `prod_deploy`) driving the Vercel CLI. Ignored when `appspec.yml` is present (CodeDeploy wins). Custom steps such as `vercel alias` are preserved across regenerations | Remove `vercel.json` and the `vercel`/`next` dependency |
| `.dockerhub` | Generates a separate Docker Hub workflow (`.github/workflows/docker.yml`) that pushes images on tag events, refusing to publish a tag whose commit is not already on the default branch, and adds `Docker Build (amd64)` and `Docker Build (arm64)` jobs to `build.yml` that build the image without pushing on native `ubuntu-latest` and `ubuntu-24.04-arm` runners. Both become required status checks; they rely on the build-only mode (`push: 'false'`, `platforms`) of `cloud-officer/ci-actions/docker@v3` and need no secrets | Remove the `.dockerhub` file |
| `.github/pull_request_template.md` (also at the root or in `docs/`, any case) | Adds a `PR Body Check` job to `build.yml`, run on pull requests only (including body edits), that calls `cloud-officer/ci-actions/pr-body@v3` to fail a pull request whose body leaves a template section missing, empty or still a placeholder. The check uses no AI and becomes a required status check | Remove the PR template |
| `ci_scripts/` | Adds `Xcode` to the expected branch protection status checks and, for Swift projects, drops the `Swift Unit Tests` job since Xcode Cloud runs the tests (dependency information is still collected) | Remove the `ci_scripts/` directory |
| A language's `failure_artifacts` marker (Rails `test/system/`, `playwright.config.*`, `cypress.config.*`, Laravel Dusk `tests/Browser/`, `build.gradle*`, `pom.xml`) | Adds an `Upload Failure Artifacts` step after the test step of that language's unit test job, uploading the marker's `paths` (e.g. `tmp/screenshots`, `test-results`, `build/reports/tests`) when the job fails. The artifact name carries `strategy.job-index`, so a hand-added `strategy.matrix` on the job (for example Rails `test` / `test:system` legs run through `${{matrix.task}}` in the test step) uploads each leg separately; the matrix, the test command and the step's customised `if:`/`with:` are preserved across regenerations | Remove the marker, or the `failure_artifacts` entry from `config/languages.yaml` |
| `simplecov` in `Gemfile.lock` with Rails `--test_shards` | Adds `SIMPLECOV_SHARD` and an `Upload Coverage` step to each Rails shard job, and a setup, `Download Coverage` and `Merge Coverage` (`SimpleCov.collate`) sequence on the aggregator's first task leg, so the app's `.simplecov` floor is checked once on the whole suite (see [Test Shards](#test-shards)) | Remove `simplecov` or the Rails `--test_shards` keys |
| `php-packages.txt` | Installs PHP from the Ubuntu archive instead of `shivammathur/setup-php`: the packages it lists (one per line, `#` comments allowed, e.g. `php8.5-intl`) go to the `PHP-PACKAGES` env and the `php-packages` input of the PHP setup step (unit tests and CodeDeploy) and of the `phpstan`/`phpcs` linters. Those jobs keep their runner (whose image must be Ubuntu 26.04, as `ubuntu-latest` and the organization larger runners now are) and get the AWS credentials of [AWS Secrets](#aws-secrets-codedeploy-and-custom-aws-deployments) to read the signed S3 apt repository holding the extensions Ubuntu lacks | Remove `php-packages.txt` |
| `.github/workflows/smoke.yml` | Adds that hand-maintained workflow's job names to the expected branch protection status checks so they stay required across regenerations. Matrix jobs are expanded into the names GitHub reports, e.g. `Setup action (${{ matrix.os }})` becomes `Setup action (ubuntu-latest)` and `Setup action (macos-latest)`. The workflow itself is never generated or modified | Remove `.github/workflows/smoke.yml` |

### Required Secrets

Generated workflows reference the following GitHub Actions secrets that must be configured in target repositories.
Every job authenticates with the run's own `${{github.token}}`; `GH_BOT_PAT` is the only long-lived GitHub credential
still required. `auto-approve.yml` uses it, and so does this repository's hand-maintained `external-actions-bump.yml`.

A retired secret is rewritten on regeneration rather than preserved. Job builders copy the previous workflow's `with:`
and `env:` forward and only apply their defaults to a step that has none, so a reference written before a secret was
retired would otherwise be regenerated verbatim forever - and once the secret is deleted it expands to empty and fails
the step that needs it. `GHB::RETIRED_SECRETS` lists those references and their replacements, and `Workflow#write`
applies them to every generated file: `${{secrets.GH_PAT}}` becomes `${{github.token}}`. `GH_BOT_PAT` is live, not
retired, and is left alone.

#### Core Secrets (All Workflows)

| Secret       | Purpose                                                                                                                                                                                                                                                                                                                                                                                             |
|--------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `SSH_KEY`    | SSH private key used for repository checkout, private submodules and SSH-based git operations across all generated workflow jobs.                                                                                                                                                                                                                                                                   |
| `GH_BOT_PAT` | Token used by `auto-approve.yml` to read org team membership and approve pull requests opened by code owners, and by the hand-maintained `external-actions-bump.yml` to push its bump branch and open the pull request. Needs `pull-requests: write`, organization `members: read`, and `contents: write` on this repository. Self-approval is skipped when it resolves to the pull request author. |

#### AWS Secrets (CodeDeploy and Custom AWS Deployments)

Required when using CodeDeploy (`appspec.yml` present) or custom AWS deployments (`.aws` file present). The generated
Vercel deployment jobs also forward these credentials to the shared setup step, so they appear in Vercel-only
repositories as well.

| Secret                  | Purpose                                                                                            |
|-------------------------|----------------------------------------------------------------------------------------------------|
| `AWS_ACCESS_KEY_ID`     | AWS access key for authenticating S3 and CodeDeploy API calls.                                     |
| `AWS_SECRET_ACCESS_KEY` | AWS secret key paired with `AWS_ACCESS_KEY_ID` for AWS API authentication.                         |
| `AWS_DEFAULT_REGION`    | AWS region for API calls and CodeDeploy operations (e.g., `us-east-1`).                            |
| `CODEDEPLOY_BUCKET`     | S3 bucket name for storing CodeDeploy deployment packages. Used exclusively by the CodeDeploy job. |

To authenticate with GitHub OIDC instead of the access keys, set the `AWS_ROLE_TO_ASSUME` Actions **variable** (not a
secret) on the repository or organization to the ARN of an IAM role whose trust policy allows the repository. While
it is set, the generated steps pass `aws-role-to-assume` and leave the access-key inputs empty, the jobs using them
are granted `id-token: write`, and `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` are no longer read, so they can be
deleted once every repository using them has the variable. `AWS_DEFAULT_REGION` is still required. Regenerating an
existing workflow moves its generated access-key references to this form; customised credentials are left alone.

#### Vercel Secrets (Vercel Deployments)

Required when a `vercel.json` file (or a `vercel`/`next` dependency in `package.json`) is present and `appspec.yml`
is not.

| Secret              | Purpose                                                                  |
|---------------------|--------------------------------------------------------------------------|
| `VERCEL_TOKEN`      | Vercel access token used by the Vercel CLI to pull settings and deploy.  |
| `VERCEL_ORG_ID`     | Vercel organization (team) identifier used by the Vercel CLI.            |
| `VERCEL_PROJECT_ID` | Vercel project identifier used by the Vercel CLI.                        |

#### Slack Secret (Notifications)

Required unless `--skip_slack` is specified.

| Secret              | Purpose                                                                  |
|---------------------|--------------------------------------------------------------------------|
| `SLACK_WEBHOOK_URL` | Incoming webhook URL for posting workflow status notifications to Slack. |

#### Docker Hub Secrets (Docker Image Publishing)

Required when a `.dockerhub` file is present in the repository root. Only the tag-triggered `docker.yml` publish uses them; the
`Docker Build` jobs in `build.yml` do not.

| Secret            | Purpose                                                              |
|-------------------|----------------------------------------------------------------------|
| `DOCKER_USERNAME` | Docker Hub username for authenticating image pushes.                 |
| `DOCKER_PASSWORD` | Docker Hub password or access token for authenticating image pushes. |

### Maintenance Scripts

Two helper scripts keep the bundled configuration current. Both are run from the repository root and are not needed
to generate a build file.

* `bin/update_versions.sh` refreshes the pinned language and service versions in `config/languages.yaml` and
  `config/options/*.yaml` from their upstream sources.
* `bump-actions/bump-actions.sh` resolves every entry of `config/actions.yaml` to its latest upstream version and
  lists the available bumps; `--apply` rewrites the pinned versions in place. It requires an authenticated `gh` on
  `PATH` and is what the weekly `.github/workflows/external-actions-bump.yml` cron runs.

## Contributing

We love your input! We want to make contributing to this project as easy and transparent as possible, whether it's:

* Reporting a bug
* Discussing the current state of the code
* Submitting a fix
* Proposing new features
* Becoming a maintainer

Pull requests are the best way to propose changes to the codebase. We actively welcome your pull requests:

1. Fork the repo and create your branch from `master`.
2. If you've added code that should be tested, add tests. Ensure the test suite passes.
3. Update the documentation.
4. Make sure your code lints.
5. Issue that pull request!

When you submit code changes, your submissions are understood to be under the same [License](LICENSE) that covers the
project. Feel free to contact the maintainers if that's a concern.
