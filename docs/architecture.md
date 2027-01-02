# Architecture Design

## Table of Contents

- [Architecture diagram](#architecture-diagram)
- [Software units](#software-units)
- [Software of Unknown Provenance](#software-of-unknown-provenance)
- [Critical algorithms](#critical-algorithms)
- [Risk controls](#risk-controls)

## Architecture diagram

```mermaid
flowchart TD
    CLI["CLI entry point<br>bin/github-build.rb"] --> APP
    CFG["Configuration files<br>config/linters.yaml, languages.yaml, gitignore.yaml,<br>actions.yaml, options/*.yaml, linters/*"] --> APP
    APP["GHB::Application - orchestrator<br>config validation, workflow read/write,<br>default detection, required-check collection"]
    APP --> CTX["GHB::BuildContext<br>options, old/new workflow, file cache, submodules"]
    CTX --> BUILDERS
    CTX --> MANAGERS
    APP --> BUILDERS["Job builders<br>VariablesJobBuilder, LinterJobBuilder, LicensesJobBuilder,<br>LanguageJobBuilder, DockerBuildJobBuilder, PrBodyJobBuilder, CodeDeployJobBuilder,<br>VercelJobBuilder, AwsJobBuilder, XcodeCloudJobBuilder,<br>SlackJobBuilder, PhpPackagesBuilder"]
    APP --> MANAGERS["Post-generation managers<br>DependabotManager, DockerhubManager, AutoApproveManager,<br>GitignoreManager, RepositoryConfigurator"]
    BUILDERS --> MIXINS["Shared mixins<br>GHB::FileScanner, GHB::LinterIgnoreRenderer"]
    MANAGERS --> MIXINS
    MANAGERS --> RULES["GHB::GitignoreRules<br>pure gitignore rule logic"]
    RULES --> MIXINS
    MANAGERS --> API["GHB::GitHubAPIClient<br>REST, timeouts, rate-limit retries"]
    APP -->|default branch lookup| API
    API --> GITHUB(["GitHub REST API"])
    MANAGERS --> GIO(["gitignore.io API"])
    BUILDERS --> SHARDS["GHB::TestShards<br>unit-test job splitting"]
    SHARDS --> MODEL
    APP --> CHECKS["GHB::CheckNames<br>required-check names"]
    MANAGERS --> CHECKS
    BUILDERS --> MODEL["Workflow model<br>GHB::Workflow, GHB::Job, GHB::Step<br>sharing GHB::CopyableProperties"]
    MANAGERS --> MODEL
    MODEL --> OUT["Generated output<br>.github/workflows/build.yml,<br>docker.yml, auto-approve.yml<br>.gitignore, linter config files"]
    MANAGERS --> OUT
```

### System Overview

github-build is a Ruby CLI tool that automatically generates and updates GitHub Actions workflow files. It analyzes a repository to detect programming languages, linters, and dependencies, then generates appropriate CI/CD configuration files. The architecture follows a builder pattern where `Application` orchestrates specialized builder and manager classes.

### Component Interactions

1. The CLI entry point (`bin/github-build.rb`) instantiates `GHB::Application`
2. `Application` parses command-line options via `GHB::Options` and validates configuration
3. `Application` bundles the shared inputs (options, old/new workflow, file cache, submodules) into an immutable `GHB::BuildContext` that is passed to every builder
4. `Application` delegates workflow generation to specialized builders: `VariablesJobBuilder`, `LinterJobBuilder`, `LicensesJobBuilder`, `LanguageJobBuilder`, `DockerBuildJobBuilder`, `PrBodyJobBuilder`, `CodeDeployJobBuilder`, `VercelJobBuilder`, `AwsJobBuilder`, `XcodeCloudJobBuilder`, `SlackJobBuilder`, and `PhpPackagesBuilder` (which rewrites the PHP jobs built before it)
5. Post-generation managers handle output: `DependabotManager`, `AutoApproveManager`, `DockerhubManager`, `GitignoreManager`, and `RepositoryConfigurator`
6. `GitignoreManager` delegates pure rule logic (template detection, content transforms) to `GHB::GitignoreRules`
7. `FileScanner` mixin provides shared pure-Ruby file operations to builders that need file pattern matching
8. `GitHubAPIClient` centralizes GitHub REST API calls with retry logic for `RepositoryConfigurator` and for the default-branch lookup in `Application`
9. `Workflow`, `Job`, and `Step` classes model the GitHub Actions YAML structure

## Software units

### bin/github-build.rb

**Purpose:** CLI entry point. Instantiates `GHB::Application` with `ARGV`, exits with its return code, and maps uncaught exceptions to a non-zero exit.

**Location:** `bin/github-build.rb`

**Key Components:**

- Rescues `StandardError` (covering `GHB::ConfigError`, `GHB::GitHubAPIError` and `GHB::RepositorySettingsError`), prints `Error: <message>` to stderr and exits 1
- Walks the exception's `cause` chain, printing each link as an indented `caused by: <class>: <message>` line, so a wrapped failure keeps its origin
- Prints the backtrace only when `ENV['DEBUG']` is set

**Internal Dependencies:**

- `GHB::Application`

### GHB Module

**Purpose:** Root module providing constants and namespace for the application.

**Location:** `lib/ghb.rb`

**Key Components:**

- `ConfigError`: Custom exception class for configuration validation failures
- `GitHubAPIError`: Custom exception class for failed GitHub REST API calls (carries the response body for diagnosis)
- `RepositorySettingsError`: Custom exception class raised by `GHB::RepositoryConfigurator` when repository settings could not be applied (required-status-check mismatch, or a ruleset GitHub did not apply as requested)
- `ROOT`: Absolute path of the repository root; every bundled config path (`config/*.yaml`, `config/linters/*`) is resolved against it
- `CI_ACTIONS_VERSION`: Version tag for `cloud-officer/ci-actions` references
- `EXTERNAL_ACTIONS_CONFIG_FILE`: Path to the external (third-party) GitHub Actions version manifest (`config/actions.yaml`)
- `external_action(name)`: Class method that resolves an external action to its full `owner/repo@version` ref by reading the pinned version from `config/actions.yaml` (single source of truth bumped by the external-actions cron); raises `ConfigError` if the action is not listed
- `DEFAULT_BUILD_FILE`: Default path for workflow output
- `DEFAULT_GITIGNORE_CONFIG_FILE`: Path to gitignore configuration
- `DEFAULT_LANGUAGES_CONFIG_FILE`: Path to languages configuration
- `DEFAULT_LINTERS_CONFIG_FILE`: Path to linters configuration
- `SERVICES`: Registry of supported services (`apt`, `mongodb`, `mysql`, `redis`, `opensearch`); config file paths, CLI flags, config validation entries and dependency detection are all derived from it, so adding a service means adding one symbol plus a `config/options/<service>.yaml` file
- `ALWAYS_ENABLED_SERVICES`: Services applied to every detected language without dependency detection (`apt`)
- `DETECTABLE_SERVICES`: Services enabled only when a language dependency file contains their marker string
- `service_config_file(service)`: Default options file path for a service (`config/options/<service>.yaml`)
- `service_display_name(service)`: Human readable service name used in CLI help text
- `service_config_key(service)`: Config validation key for a service's options file (`<service>_options`)
- `service_dependency_key(service)`: Key holding a service's marker string in a language dependency entry (`<service>_dependency`)
- `DEFAULT_UBUNTU_VERSION`: Default Ubuntu runner OS
- `DEFAULT_MACOS_VERSION`: Default macOS runner OS
- `DEFAULT_JOB_TIMEOUT_MINUTES`: Default job timeout
- `SECRET_BUNDLES` / `secrets(*groups)`: Named bundles of GitHub Actions secret references (`:ssh`, `:github_token`, `:aws`) merged into a step's `with:`, so a step names the bundle it needs instead of repeating the `${{secrets.*}}` literals. `:aws` passes `aws-role-to-assume: ${{vars.AWS_ROLE_TO_ASSUME}}` for GitHub OIDC and expands the access-key inputs to empty while that repository or organization variable is set (configure-aws-credentials given both would sign the role assumption with the keys), so a repository keeps authenticating with `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` until the variable exists. `LEGACY_AWS_CREDENTIALS` holds the key-only references the bundle generated before
- `RETIRED_SECRETS`: Secret references that no longer resolve, mapped to their live replacement (`${{secrets.GH_PAT}}` → `${{github.token}}`). Applied by `GHB::Workflow#write`, the one pass every generated file goes through, because `Step#copy_properties` would otherwise carry a pre-retirement reference forward on every regeneration — and a retired secret expands to empty, failing whatever consumes it. `GH_BOT_PAT` is *not* retired: the generated auto-approve workflow still needs it to resolve
- `RUNNER_FAMILIES` / `runner_image(runs_on)`: Maps a runner family (`ubuntu`, `macos`) to its default image, defaulting to `DEFAULT_UBUNTU_VERSION` when unset and passing an unrecognised value through as an explicit runner image
- `generated_header(source_file)`: Builds the `# AUTO-GENERATED by github-build (<source_file>)` banner prepended to every generated workflow
- `vercel?`: Returns whether the repository deploys to Vercel — a `vercel.json` marker exists, or `package.json` declares a `"vercel"` or `"next"` dependency. The single predicate shared by `GHB::VercelJobBuilder#build` and `GHB::RepositoryConfigurator#augment_required_status_checks`, so the deploy jobs and the required `Vercel` check cannot disagree
- `validate_external_actions!(actions)`: Raises `ConfigError` unless the external actions manifest is a non-empty map of action name to version string; called by `external_action` and by `GHB::Application#validate_config_schema`

### GHB::Application

**Purpose:** Main orchestrator that delegates workflow generation to specialized builder and manager classes.

**Location:** `lib/ghb/application.rb`

**Key Components:**

- `initialize(argv)`: Parses command-line arguments and initializes workflow objects
- `execute`: Main entry point that outputs ignored folders (if requested) or delegates to builders and managers in sequence. `detect_default_branch` runs here rather than in `initialize`, after the ignored-folders early return, so `--get_ignored_folders` answers from the config files alone without shelling out to git

**Private Methods:**

- `detect_default_branch`: Detects the repository default branch, trying in order the local `origin/HEAD` ref, `remote_default_branch` and `api_default_branch`, then warning and falling back to `master` when none resolves it
- `remote_default_branch`: Asks the `origin` remote with `git ls-remote --symref origin HEAD`, with git terminal prompts disabled
- `api_default_branch`: Reads `default_branch` from the GitHub REST API through `GHB::GitHubAPIClient`, only when `GITHUB_TOKEN` is set and an `origin` remote exists; any error yields `nil`
- `configure_options(argv)`: Creates and parses `Options` from command-line arguments, re-raising `OptionParser::ParseError` as `ConfigError`
- `validate_config!`: Validates all YAML configuration files exist and have valid syntax, parsing them with `ConfigLoader#parse_config` so validation and runtime loads accept the same YAML
- `validate_config_schema(name, relative_path, data)`: Validates YAML schema structure, dispatching service options files to `validate_option_entries` and the external actions manifest to `GHB.validate_external_actions!`
- `validate_language_dependencies(data, relative_path)`: Validates the `dependencies` entries of `languages.yaml`
- `validate_language_failure_artifacts(data, relative_path)`: Rejects a `failure_artifacts` value in `languages.yaml` that is not a list of entries with a non-empty `marker` string and a non-empty list of `paths` strings
- `valid_failure_artifact?(artifact)`: Returns whether a single `failure_artifacts` entry has that shape
- `validate_entries(data, relative_path, entry_type, required_keys)`: Validates config entries have required keys
- `validate_option_entries(data, relative_path)`: Validates option config entries
- `workflow_read`: Reads existing workflow YAML file
- `workflow_set_defaults`: Sets workflow defaults from existing or new values. The workflow-level `permissions:` default is `{ contents: read }`; a block that exactly matches a superseded generator default (`contents: read` with `pull-requests: read` or `write`) is upgraded to it on regeneration, while any other user-tailored block is kept
- `collect_required_status_checks`: Collects status checks from generated jobs for branch protection through `GHB::CheckNames.for_job`, so matrix jobs become the per-combination check names GitHub actually creates (`Job (ubuntu-latest, 3.3)`); a job whose names cannot be resolved statically is warned about and skipped. Called from `execute` immediately after `LanguageJobBuilder`, `DockerBuildJobBuilder` and `PrBodyJobBuilder` and *before* `CodeDeployJobBuilder`, `VercelJobBuilder`, `AwsJobBuilder`, `XcodeCloudJobBuilder` and `SlackJobBuilder` run, so only the variables, linter, licenses, unit-test, Docker build and PR body jobs become required checks — deploy and notification jobs are gated by `deploy_if_statement` and must not block a merge
- `generated_env_keys`: The workflow-level env keys this tool owns — every `setup_options` name and `cache_option` of `config/languages.yaml`, every option name of the service options files (`GHB::SERVICES`), and `PhpPackagesBuilder::ENV_KEY`, upcased. Passed to `Workflow#prune_env` so a key the user added by hand is never pruned
- `workflow_write`: Writes the generated workflow to YAML file, right after `Workflow#adopt_aws_role` and `Workflow#prune_env(generated_env_keys)` have run over every generated job

**Constants:**

- `SERVICE_CONFIG_KEYS`: Validation keys of the service options files, derived from `GHB::SERVICES`

**Includes:**

- `GHB::FileScanner` (mixin for file operations)
- `GHB::ConfigLoader` (mixin for bundled config loading, via `FileScanner`)

**Internal Dependencies:**

- `GHB::Options`
- `GHB::Status`
- `GHB::BuildContext`
- `GHB::CheckNames`
- `GHB::GitHubAPIClient`
- `GHB::TestShards`
- `GHB::Workflow`
- `GHB::VariablesJobBuilder`
- `GHB::LinterJobBuilder`
- `GHB::LicensesJobBuilder`
- `GHB::LanguageJobBuilder`
- `GHB::DockerBuildJobBuilder`
- `GHB::PrBodyJobBuilder`
- `GHB::CodeDeployJobBuilder`
- `GHB::VercelJobBuilder`
- `GHB::AwsJobBuilder`
- `GHB::XcodeCloudJobBuilder`
- `GHB::SlackJobBuilder`
- `GHB::PhpPackagesBuilder`
- `GHB::DependabotManager`
- `GHB::DockerhubManager`
- `GHB::GitignoreManager`
- `GHB::AutoApproveManager`
- `GHB::RepositoryConfigurator`

**External Dependencies:**

- `find`
- `httparty`
- `json`
- `psych`

### GHB::Options

**Purpose:** Command-line argument parsing and configuration management.

**Location:** `lib/ghb/options.rb`

**Key Components:**

- `initialize(argv)`: Sets up option parser with defaults
- `parse`: Parses command-line arguments
- `args_comment`: Generates comment header for persisting arguments
- `asg_rollout_instances`: Returns the configured instances, defaulting to `[application_name]`
- `strict_version_check_for?(key)`: Returns whether a language or service is auto-updated to its recommended version, combining `strict_version_check` and `relaxed_version_keys`
- `self.checked_list(value, pattern, flag, expected)`: Splits a comma separated flag value and raises `ConfigError` when it is empty or an item does not match `pattern`

**Private Methods:**

- `args_from_file(file)`: Reads arguments from the `ARGS_COMMENT_PREFIX` first line of the existing build file, stripping any flags that no longer exist before replay; a header `Shellwords` cannot split raises `ConfigError`
- `strip_removed_flags(args, file)`: Drops `REMOVED_FLAGS` from persisted args (warning on stderr) so an old `build.yml` header self-heals on the next regeneration instead of aborting on `OptionParser::InvalidOption`
- `removed_flag(arg)`: Returns the removed flag an argument matches (bare or `flag=value` form), or `nil`

**Attributes:**

- `application_name`: CodeDeploy application name
- `asg_rollout_environments` / `asg_rollout_instances`: Environments (`beta1`, `rc5`, `prod3`) whose auto scaling groups the deploy jobs roll out through `deploy-runner`, and the instances to roll (`api`, `grpc`, `worker`, `ml`; default `[application_name]`), validated by `Options.checked_list`
- `build_file`: Path to output workflow file
- `excluded_folders`: Folders to ignore during detection
- `force_codedeploy_setup`: Force CodeDeploy setup regardless of detection
- `get_ignored_folders`: Output ignored folders as JSON and exit
- `gitignore_config_file`: Path to gitignore config file
- `ignored_linters`: Hash of linters to skip
- `languages_config_file`: Path to languages config file
- `linters_config_file`: Path to linters config file
- `options_config_files`: Hash of service symbol (`GHB::SERVICES`) to its options config path, one `--options-<service>` flag per entry
- `organization`: GitHub organization name
- `original_argv`: Original command-line arguments for reproducibility
- `skip_gitignore`: Skip gitignore updates
- `skip_license_check`: Skip license checking job
- `skip_repository_settings`: Skip GitHub repository settings configuration
- `skip_semgrep`: Skip semgrep linter
- `skip_slack`: Skip Slack notification job
- `strict_version_check`: Auto-update version files and env vars to recommended values on mismatch (default: true)
- `relaxed_version_keys`: Language short names or services (`--no_strict_version_check php,mysql`) excluded from that auto-update while the others keep it; a version file pinned to X.Y.Z still moves to the newest X.Y patch from the language's `latest_patches` (release lines still under security support per endoflife.date)
- `sync_required_status_checks`: When branch protection requires checks that are no longer generated, overwrite the remote check list with the expected one without asking (useful when renaming jobs or matrix values). Checks that are only missing are added without it
- `test_shards`: Hash of shard key (`:test`, `:'test:system'`, `:jest`) to shard count, parsed from `--test_shards test=4,test:system=2,jest=3` by `TestShards.parse`; empty means no sharding
- `xcode_cloud_publish`: Generate the `macos_publish` job

**Constants:**

- `EPHEMERAL_FLAGS`: One-shot flags (e.g. `--sync_required_status_checks`) that are stripped from `original_argv` so they are not persisted to the generated workflow header
- `ARGS_COMMENT_PREFIX`: The `# github-build` prefix of the argument comment written as the first line of the generated workflow and read back on the next run
- `REMOVED_FLAGS`: Flags removed from the CLI (`--mono_repo`, `--options-elasticsearch`, `--skip_dependabot`, `--only_dependabot`, `--skip_codeql`) that may still linger in a downstream repo's persisted `build.yml` header; stripped with a warning during replay so old headers self-heal
- `REMOVED_VALUE_FLAGS`: The removed flags that took a separate value argument (`--options-elasticsearch`), so `strip_removed_flags` also drops the value that follows the bare flag
- `ASG_ROLLOUT_ENVIRONMENT` / `ASG_ROLLOUT_INSTANCE`: Patterns the `--asg_rollout_environments` and `--asg_rollout_instances` items must match

**Internal Dependencies:**

- `GHB::Status`
- `GHB::TestShards`

**External Dependencies:**

- `optparse`
- `shellwords` (Ruby stdlib, for splitting the persisted argument comment)

### GHB::Status

**Purpose:** Exit code constants for application status.

**Location:** `lib/ghb/status.rb`

**Key Components:**

- `SUCCESS_EXIT_CODE`: 0
- `ERROR_EXIT_CODE`: 1

### GHB::CheckNames

**Purpose:** Turns a workflow job (name plus `strategy`) into the check-run names GitHub reports for it. Shared by `GHB::Application#collect_required_status_checks` (generated jobs) and `GHB::RepositoryConfigurator#augment_required_status_checks` (jobs of a hand-maintained `smoke.yml`), so both produce the same names.

**Location:** `lib/ghb/check_names.rb`

**Key Components:**

- `for_job(name, strategy)`: Returns the check names, or `nil` when they cannot be resolved statically (a dynamic matrix, an unknown `matrix.<key>`, or any other `${{ }}` expression in the name)
- `name_for(name, combination)`: GitHub's naming rule — when the name interpolates `${{ matrix.<key> }}` the values are substituted and nothing is appended; otherwise the combination's values are appended as `Name (v1, v2)`
- `matrix_combinations(matrix)` and its helpers (`symbolize_matrix_keys`, `matrix_control_entries`, `matrix_control_entry`, `expandable_axis?`, `scalar_matrix_value?`, `expand_axes`, `reject_excluded`, `apply_includes`): Expand a job matrix in GitHub's documented order — `exclude:` rows dropped first, then `include:` rows merged — returning `nil` when the matrix carries dynamic or non-scalar values

**Constants:**

- `MATRIX_CONTROL_KEYS`: Matrix keys (`include`, `exclude`) that shape the expansion instead of declaring an axis
- `EXPRESSION` / `MATRIX_EXPRESSION`: Match any `${{ }}` expression, and a `${{ matrix.<key> }}` reference

### GHB::BuildContext

**Purpose:** Immutable bundle of the values shared across job builders (`options`, `old_workflow`, `new_workflow`, `file_cache`, `submodules`), replacing the recurring keyword-argument clump. The container itself is frozen, though the referenced workflow/cache/submodules objects are still mutated in place by the pipeline.

**Location:** `lib/ghb/build_context.rb`

**Key Components:**

- `initialize(options:, new_workflow:, old_workflow:, file_cache:, submodules:)`: Stores shared inputs and freezes the instance

**Attributes:**

- `options`, `old_workflow`, `new_workflow`, `file_cache`, `submodules` (all read-only)

### GHB::FileScanner (Module)

**Purpose:** Shared utility module providing pure-Ruby file operations to avoid shell command injection. Included as a mixin by Application, LinterJobBuilder, LanguageJobBuilder, GitignoreManager, and GitignoreRules. Provides config-driven directory exclusions sourced from `languages.yaml` and excludes anything the repo's `.gitignore` ignores so ignored files never count toward language/dependency/linter detection.

**Location:** `lib/ghb/file_scanner.rb`

**Key Components:**

- `cached_file_read`, `config_path`, `parse_config`, `load_config`: Inherited from `GHB::ConfigLoader`
- `excluded_dirs_from_config`: Builds the list of excluded directory patterns from `languages.yaml` by combining `install_dirs` from all dependency entries with the top-level `excluded_dirs`, memoized per instance
- `excluded_paths_pattern(excluded_paths)`: Builds a single regexp from the caller-supplied exclusion paths (submodules, `--excluded_folders`, the linters config file) and `excluded_dirs_from_config`, so each scanned path is tested once. Each entry is escaped, stripped of a leading `./` and trailing `/`, and matched only as whole path segments, so `app` excludes `./app/` but not `./application/`
- `find_files_matching(path, pattern, excluded_paths, max_depth:)`: Recursively searches for files matching a regex pattern using `Find.find`, with optional depth limit, a single-pass exclusion test via `excluded_paths_pattern`, and gitignored-path exclusions via `git_ignored?`
- `git_ignored?(file_path)`: Returns whether a path is ignored by the repo's `.gitignore` (and global/exclude rules), matched relative to the repo root, by looking the path and its parent folders up in `gitignored_paths`, so the cost does not grow with the number of ignored entries
- `gitignored_paths`: Computes the `Set` of git-ignored files and directories once via `git ls-files --others --ignored --exclude-standard --directory` (so real `.gitignore` semantics apply); returns an empty set when git is unavailable or the cwd is not a repository, leaving scanning unfiltered
- `file_contains?(file, pattern)`: Checks if a file contains a literal string match using `File.foreach`
- `file_shebang_matches?(file, pattern)`: Matches a file's **first line only** against a regex, so a file is identified as a script by the shape of its shebang (`#!/bin/sh`, `#!/usr/bin/env bash`, `#!/bin/bash -e`) rather than by a fixed substring appearing anywhere in it. Returns `false` for a missing/unreadable file, an empty file, or a binary first line that is not valid UTF-8
- `atomic_copy_config(source, target)`: Atomically copies a config file using a temp file and rename, with optional transformation via block

**Includes:** `GHB::ConfigLoader`

**External Dependencies:**

- `fileutils` (Ruby stdlib, for `atomic_copy_config`)
- `find` (Ruby stdlib)
- `git` CLI (via `git ls-files` for gitignore-aware exclusion)

### GHB::ConfigLoader (Module)

**Purpose:** The single place bundled YAML configs are resolved and parsed, so validation and every runtime read share one root, one `permitted_classes` list and one symbolization rule. Included by `GHB::FileScanner`, so every class that includes `FileScanner` gets it.

**Location:** `lib/ghb/config_loader.rb`

**Key Components:**

- `cached_file_read(path)`: Caches and returns file contents in the shared `BuildContext#file_cache` to avoid redundant reads across builders
- `config_path(relative_path)`: Resolves a bundled config path against `GHB::ROOT`
- `parse_config(relative_path)`: Parses a bundled YAML config with `Psych.safe_load(..., permitted_classes: [Symbol])`, keeping string keys (used by `Application#validate_config!`)
- `load_config(relative_path)`: The runtime config loader: `parse_config` plus `deep_symbolize_keys`, memoized per instance and path (a `nil` result for an empty file included). Used for `languages.yaml`, `linters.yaml`, `gitignore.yaml` and the service options files

**External Dependencies:**

- `active_support/core_ext/hash/keys`
- `psych`

### GHB::LinterIgnoreRenderer (Module)

**Purpose:** Renders the canonical excluded-directory list (the same set `FileScanner` derives from `languages.yaml`) into each linter config's native ignore syntax, keeping every linter's ignore list aligned with a single source of truth. Each managed config carries a sentinel-delimited block (`ghb:excluded-dirs:start` / `ghb:excluded-dirs:end`) whose body is regenerated; configs without the sentinels are returned unchanged. Included as a mixin by `LinterJobBuilder`.

**Location:** `lib/ghb/linter_ignore_renderer.rb`

**Key Components:**

- `FORMATS`: Maps each managed config file name (`.eslintrc.json`, `.flake8`, `.bandit`, `.yamllint.yml`, `.pmd.xml`, `.semgrepignore`, `.cfnlintrc`, `.swiftlint.yml`, `.markdownlint-cli2.yaml`, `trivy.yaml`) to its native-syntax body renderer
- `MERGE_EXISTING_CONFIGS`: Managed configs (`trivy.yaml`) whose project-added lines outside the sentinel block must survive a rebuild. These are rendered against the project's own existing file rather than the bundled template; the other managed configs are fully curated by us and refreshed from the bundled template each build
- `ESLINT_EXTRA_IGNORES`: ESLint-only static globs (`**/*.workflow.js`) layered on top of the canonical excluded dirs. Workflow DSL scripts combine a top-level `export const meta` with a top-level `return` that no single ESLint parser mode can parse; they are validated by the Workflow runtime, not ESLint, so they are always ignored
- `manages?(config_name)`: Returns whether a given linter config has a managed excluded-dirs block
- `merges_existing?(config_name)`: Returns whether a config must be merged into the project's existing file (preserving content outside the managed block) rather than copied fresh from the bundled template
- `managed_block?(content)`: Returns whether `content` carries a complete sentinel-delimited managed block
- `render_excluded_dirs(config_name, content, dirs)`: Replaces the sentinel-delimited block in `content` with `dirs` rendered for the target config's native syntax (ESLint `ignorePatterns` — including the `ESLINT_EXTRA_IGNORES` globs, flake8 `extend-exclude`, Bandit `exclude`, yamllint ignore lines, PMD `exclude-pattern` entries, gitignore-style lines for `.semgrepignore`, cfn-lint `ignore_templates` globs, SwiftLint `excluded` quoted `**/<dir>` globs matched at any depth, markdownlint-cli2 `globs` quoted `!**/<dir>/**` negations, Trivy `scan.skip-dirs` quoted `**/<dir>` globs), or returns `content` unchanged when unmanaged or missing sentinels

### GHB::GitHubAPIClient

**Purpose:** Centralized GitHub REST API client with shared headers, bounded timeouts, rate-limit-aware retries, and error handling. Raises `GHB::GitHubAPIError` (carrying a truncated response body) when a response code falls outside the caller's `expected_codes`.

**Location:** `lib/ghb/github_api_client.rb`

**Key Components:**

- `initialize(token)`: Creates client with GitHub personal access token
- `get(url, expected_codes:)`: HTTP GET with response validation
- `put(url, body:, expected_codes:)`: HTTP PUT with response validation
- `post(url, body:, headers:, expected_codes:)`: HTTP POST with response validation
- `patch(url, body:, expected_codes:)`: HTTP PATCH with response validation
- `delete(url, expected_codes:)`: HTTP DELETE with response validation (defaults to `204`)

**Private Methods:**

- `execute(method, url, body:, headers:, expected_codes:)`: Applies shared headers and the `OPEN_TIMEOUT` / `READ_TIMEOUT` bounds, dispatches through `with_retries`, and validates the response code. Passing `expected_codes: nil` skips the validation, for best-effort calls whose failure the caller downgrades to a warning
- `with_retries`: Retries up to `MAX_RETRIES` on retryable responses and on transient network errors (`RETRYABLE_ERRORS`: `Net::OpenTimeout`, `Net::ReadTimeout`, `Errno::ECONNRESET`, `Errno::ECONNREFUSED`, `SocketError`, `OpenSSL::SSL::SSLError`)
- `retryable_response?(response)`: Returns whether a response is a 5xx or rate-limited
- `rate_limited?(response)`: Detects rate limiting via HTTP 429, or HTTP 403 carrying `X-RateLimit-Remaining: 0` (primary limit), a `Retry-After` header, or a body mentioning `secondary rate limit` (secondary/abuse limits leave the primary quota untouched)
- `retry_wait(response, retries)` / `rate_limit_wait(response)`: Honors `Retry-After` and `X-RateLimit-Reset` for rate-limited responses (capped at `MAX_RETRY_WAIT`), otherwise falls back to linear backoff (1s, 2s, 3s)

**Constants:**

- `MAX_RETRIES`: Retry attempts per request (3)
- `RETRYABLE_ERRORS`: The transient network exceptions `with_retries` retries
- `MAX_RETRY_WAIT`: Cap on a single rate-limit backoff so a far-future `X-RateLimit-Reset` cannot hang CI (60s)
- `OPEN_TIMEOUT` / `READ_TIMEOUT`: Connection and read bounds (10s / 30s) so a stalled connection cannot hang the CLI and the timeout retry path can fire

**External Dependencies:**

- `httparty`
- `json`
- `openssl` (Ruby stdlib, for the `OpenSSL::SSL::SSLError` retry case)
- `socket` (Ruby stdlib, for the `SocketError` retry case)

### GHB::VariablesJobBuilder

**Purpose:** Builds the "Prepare Variables" job that sets up shared environment outputs for downstream jobs.

**Location:** `lib/ghb/variables_job_builder.rb`

**Key Components:**

- `initialize(context:)`: Accepts a `GHB::BuildContext`
- `build`: Creates the variables preparation job with outputs

### GHB::LinterJobBuilder

**Purpose:** Detects which linters should be enabled based on file patterns in the repository and creates corresponding linting workflow jobs.

**Location:** `lib/ghb/linter_job_builder.rb`

**Includes:** `GHB::FileScanner`, `GHB::LinterIgnoreRenderer`

**Key Components:**

- `initialize(context:)`: Accepts a `GHB::BuildContext`
- `build`: Loads linter config, parses `.gitmodules`, scans for matching files, and creates linter jobs with config file copying. When a linter declares `shebang_match`, extensionless matches must also carry a matching shebang on their first line, so a loose `pattern` that has to admit every extensionless file (the normal shape of a shell deliverable installed onto `PATH`) is narrowed back down to the intended language. When copying a bundled linter config that `GHB::LinterIgnoreRenderer` manages, regenerates its excluded-dirs block from `excluded_dirs_from_config` so every linter's ignore list stays aligned with `languages.yaml`. A `.gitmodules` path that is absolute or contains a `..` segment is ignored (`relative_in_repo?`), and a scripts-submodule config is symlinked only when it resolves inside the repository (`inside_repo?`). Each linter step's `github-token` (and `reviewdog-token` for reviewdog linters) is assigned `${{github.token}}` rather than defaulted, so workflows generated with the retired PAT are upgraded on regeneration
- `self.default_permissions(linter)`: Job-level `permissions:` for a linter job that has none on the existing workflow and no `permissions` entry in `linters.yaml` — `{ contents: read, pull-requests: write }` (`REVIEWDOG_PERMISSIONS`) when the linter reports through reviewdog, which posts review comments with the job's `GITHUB_TOKEN`, and `{ contents: read }` (`READ_ONLY_PERMISSIONS`) otherwise. Keeps `pull-requests: write` off the workflow level, so test, licenses and deploy jobs never receive it

**Internal Dependencies:**

- `GHB::LinterIgnoreRenderer`

**External Dependencies:**

- `fileutils` (Ruby stdlib)
- `json` (reads the `type` field of `package.json`)

### GHB::LicensesJobBuilder

**Purpose:** Builds the "Licenses Check" job in the workflow and determines unit test preconditions.

**Location:** `lib/ghb/licenses_job_builder.rb`

**Key Components:**

- `initialize(context:)`: Accepts a `GHB::BuildContext`
- `build`: Creates the licenses check job unless `--skip_license_check` is set or a `Podfile.lock` exists — in that case the licenses step runs inside the Swift unit test job (`LanguageJobBuilder#build_licenses_step`) and `unit_tests_conditions` also lets that job run when only tests are skipped

**Attributes:**

- `unit_tests_conditions`: Conditions string for unit test jobs (read-only)

### GHB::LanguageJobBuilder

**Purpose:** Detects programming languages based on file extensions and dependency files, then creates unit test workflow jobs with appropriate setup, package manager, and test framework steps. Sub-projects whose dependency files sit up to two directory levels below the repo root are detected by default and generate per-subdirectory steps.

**Location:** `lib/ghb/language_job_builder.rb`

**Includes:** `GHB::FileScanner`

**Key Components:**

- `initialize(context:, unit_tests_conditions:)`: Accepts a `GHB::BuildContext` plus the unit-test `if:` conditions collected by `LicensesJobBuilder`
- `build`: Detects languages, checks for database dependencies (MongoDB, MySQL, Redis, OpenSearch), validates versions, and creates test jobs. When one of the language's `failure_artifacts` markers matches at the repo root (`failure_artifact_paths`), adds an `Upload Failure Artifacts` step (`build_failure_artifacts_step`: `if: failure()`, `actions/upload-artifact`, the union of the matched entries' `paths`, artifact name suffixed with `${{strategy.job-index}}`) after the test step, so each leg of a hand-added matrix (e.g. Rails `test` / `test:system`) uploads its own screenshots or reports; its `if:` and `with:` are kept from the previous workflow and its action version is refreshed from `config/actions.yaml`. For Swift projects with Xcode Cloud (`ci_scripts` directory), builds the unit test job so its dependency steps are still collected (CodeDeploy pre-steps, `Podfile.lock` licenses step) and then deletes the job from the workflow
- `self.drop_injected_pat(env)`: Deletes a step's `GITHUB_TOKEN` entry only when its value is exactly the PAT reference this tool used to inject, so workflows generated before the fix self-heal on regeneration while a token the user set deliberately is left alone

**Private Methods:**

- `cache_setup_options(language, detected_dependencies)`: For a language that opted in via `cache_option`/`cache_dependency_path_option` in `config/languages.yaml`, derives the dependency-cache pair from the lockfiles actually found — the cache value from the detected package manager's `cache_name` (npm/yarn/pnpm), the dependency path from every lockfile path, root and sub-project alike. The two are always emitted together: a bare `cache:` makes the setup action look only at the repo root and fail with "Dependencies lock file is not found" in a repo whose lockfile sits in a sub-project. Caching is left off when no package manager is cacheable or when two are detected, since the setup actions accept only one. Unlike the other setup options, the cache pair is applied to the Setup step even when its `with:` was inherited non-empty from a previously generated workflow — otherwise the cache would stay dead in every existing repo
- `cache_skip_reason(cache_names)`: Returns the message printed when caching is left off (no cacheable package manager, or two detected)
- `detect_services(dependency, path)`: Returns the `GHB::DETECTABLE_SERVICES` whose marker string appears in a dependency file; shared by the repo-root and sub-project detection sites
- `find_subdir_dependencies(dependency, excluded_paths)`: Finds a dependency file in sub-project directories up to `SUBDIR_DEPENDENCY_SCAN_DEPTH` levels below the repo root
- `build_mono_dependency_steps(job, language, mono_dependency_locations)`: Emits the per-subdirectory install and test steps. A dependency marked `package_manager_once` in `languages.yaml` installs a system-wide tool rather than a sub-project's dependencies, so its install step is emitted once per job instead of once per detected directory
- `version_file_input(version_file)`: The Setup input that makes the ci-actions setup install a language from its version file, replacing the `<language>-version` input in a carried Setup step: `ruby-version: default` for `.ruby-version` (`ruby/setup-ruby` has no version-file input and reads the file on `default`), otherwise `<language>-version-file: <file>`. It is set after the defaults are applied, since the setup action installs only the languages named in its inputs unless its `detect-version-files` fallback is on
- `add_setup_options(setup_options, options, version_key, version_file)`: Routes each setup option to `reconcile_version_file` when a version file supplies it, otherwise to `merge_env_option`. `version_key` is the language short name or service the options belong to, looked up in `Options#strict_version_check_for?`
- `reconcile_unused_version_file(language)`: When a language's files are found but none of its dependency files is, still reconciles its first existing version file against the matching setup option, so a version file stays in step with the recommended version even though no unit-test job is generated
- `reconcile_version_file(option, version_file, version_key)`: Compares the version file against the recommended value. In strict mode it rewrites the file to the recommended version; otherwise it warns and moves the file only to the newest patch of its pinned minor (`latest_patch`), keeping it when there is none. `version_file_mismatch?` treats a version file pinning fewer segments (`8.5` against `8.5.11`) as matching
- `latest_patch(version_key, file_version)`: Returns the newer patch the language's `latest_patches` lists for the minor of an `X.Y.Z` version, or `nil`
- `validate_relaxed_version_keys(languages)`: Raises `ConfigError` when `--no_strict_version_check` names a key that is neither a language short name nor a service
- `sync_ruby_version_files(version)` / `sync_file_version(file, pattern, version)`: In strict mode, or when `.ruby-version` was moved to a newer patch, propagate the `.ruby-version` value into the `ruby` line of `Gemfile`, the `RUBY VERSION` block of `Gemfile.lock` and an `ARG RUBY_VERSION=` line of `Dockerfile`, so a pinned Ruby cannot drift from the version file
- `sync_formula_ruby_versions(version)`: Called by `sync_ruby_version_files`; in a Homebrew tap, moves every quoted `ruby@X.Y` in the formulae (`*.rb` and `Formula/**/*.rb` declaring a `Formula` subclass) to the major and minor of `.ruby-version`. An unversioned `ruby` is left alone
- `merge_env_option(setup_options, option, version_key)`: Stores a setup option as a workflow-level `env` value referenced from the Setup step; on a mismatch with the recommended value, strict mode updates only `*VERSION*` variables and otherwise the existing value is kept with a warning

**Constants:**

- `DEPENDENCY_STEP_TOKEN`: Token exposed to dependency-install steps — the ephemeral, repo-scoped run token `${{github.token}}` rather than the org-scoped `secrets.GH_PAT`, because install steps execute arbitrary third-party code (postinstall hooks, plugins). It is kept rather than dropped because Tuist's SwiftPM resolution reads it, and it raises the API rate limit to a per-repository budget instead of a shared org-wide one. The other package managers authenticate by other means (Composer github-oauth, Bundler `BUNDLE_GITHUB__COM`, npm/yarn/pnpm `NODE_AUTH_TOKEN`, Carthage `GITHUB_ACCESS_TOKEN`, private sibling repos over SSH)
- `INJECTED_PAT`: The `${{secrets.GH_PAT}}` reference formerly injected, retained so `drop_injected_pat` can recognise and strip it
- `FAILURE_ARTIFACTS_STEP_NAME`: Name of the generated `Upload Failure Artifacts` step
- `SUBDIR_DEPENDENCY_SCAN_DEPTH`: How many directory levels below the repo root a sub-project dependency file may sit and still be detected (2)
- `SWIFT_DEPLOY_CHECK_FLAGS`: Deploy flags (`DEPLOY_ON_BETA`, `DEPLOY_ON_RC`, `DEPLOY_ON_PROD`, `DEPLOY_MACOS`, `DEPLOY_TVOS`) that extend the Swift unit-test `if:` so the job also runs on deploy triggers
- `CODEDEPLOY_SETUP_LANGUAGES`: Languages (`go`, `php`) whose dependency steps are also staged as CodeDeploy pre-steps for `CodeDeployJobBuilder`

**Attributes:**

- `code_deploy_pre_steps`: Pre-deployment steps collected during language detection (read-only)

**Internal Dependencies:**

- `GHB::TestShards`

**External Dependencies:**

- `active_support/core_ext/object/deep_dup` (deep-clones dependency steps staged as CodeDeploy pre-steps)

### GHB::TestShards

**Purpose:** Splits a unit-test job into parallel shard jobs behind an aggregator job that keeps the original job id, name and matrix, so required status checks and every downstream `needs.<job>.result` stay unchanged.

**Location:** `lib/ghb/test_shards.rb`

**Key Components:**

- `self.parse(value)`: Parses the `--test_shards` value into `{ key => count }`; keys must be `test`, `test:system` or `jest`, counts a whole number from 1 to 32, otherwise raises `ConfigError`
- `self.shard_job?(job_id)`: True for generated shard job ids (`<lang>_unit_tests_shards`, `<lang>_unit_tests_<task>_shards`); `Application#collect_required_status_checks` skips them
- `carry_source(base_id)`: The old job a unit-test job carries from — the first old shard job when the job was sharded, since the test steps live there, otherwise the job itself
- `normalize(job, base_id, language)`: On a job carried from an old shard job, removes the generated shard lines, puts `${{matrix.task}}` back in the Rails command, drops the Jest `--shard` flag, restores the default failure-artifacts name and the old aggregator's strategy. Regeneration therefore always starts from the plain job, which keeps output idempotent and makes removing the flag restore the original job
- `apply(job, base_id, language)`: For a Ruby job with `test` / `test:system` keys (Rails app only: `bin/rails` and `test/`), one shard job per task with a `shard: [1..N]` matrix. The test step keeps its other lines, env and flags; only the task token on the `bin/rails` line is replaced by the shard's files. The files go to a separate `bin/rails test "${SHARD_FILES[@]}"` call after `&&`, repeating any env prefix, preceded by the line's other tasks plus `test:prepare` (`bin/rails db:test:prepare test:prepare && bin/rails test ...`): Rails reads arguments after another task as more commands, and `bin/rails test <files>` skips the `test:prepare` hook that the rake `test` task runs, which gems such as `tailwindcss-rails` use to build assets. Generated lines in front collect the sorted `find` list first (`test/system` excluded from `test`) and fail the step when it is empty or `find` fails, so a broken file list can never pass with zero tests; a shard then takes its files round-robin and exits 0 only when there are more shards than files. The generated `bundle exec rspec` default is replaced with `bin/rails db:test:prepare ${{matrix.task}}` first; any other command without a `bin/rails ... test` line raises `ConfigError`. For a Jest job with the `jest` key, one shard job whose `jest` lines get `--shard=${{matrix.shard}}/N` (replacing any existing `--shard`); no `jest` line raises `ConfigError`. Shard jobs copy the job's runner, services, env, condition and steps, and name failure artifacts `failure-artifacts-${{github.job}}-${{strategy.job-index}}` so uploads from different shard jobs cannot collide. When `Gemfile.lock` lists `simplecov`, each Rails shard test step also gets `SIMPLECOV_SHARD: ${{matrix.shard}}` and is followed by an `Upload Coverage` step (`actions/upload-artifact`, `coverage/.resultset.json`, `include-hidden-files: true`, artifact `coverage-${{github.job}}-${{strategy.job-index}}`, kept one day)
- `unused_keys`: Keys no job consumed; `LanguageJobBuilder#build` raises `ConfigError` for them

**Aggregator job:** Same id and name as the original job, `runs-on: ubuntu-latest`, `needs` the original needs plus the shard jobs, `if: ${{always() && (<original condition>)}}`. A Rails aggregator keeps the `task` matrix, and each leg checks only its own task's shard job result; a Jest aggregator has no matrix. A leg passes only on `success`, so skipped shards (for example after a failed `variables` job) fail the check instead of passing it silently. With SimpleCov, the aggregator also gets, on its first task leg only (`if: ${{matrix.task == '<first task>'}}`), copies of the job's steps before the test step (setup and dependencies), a `Download Coverage` step (`actions/download-artifact`, pattern `coverage-<job id>_*`, into `coverage-shards/`) and a `Merge Coverage` step that runs `SimpleCov.collate` on every downloaded result set. `require "simplecov"` loads the app's `.simplecov`, so its `minimum_coverage` applies once to the merged result; the aggregator timeout grows from 5 to 15 minutes for the setup. `normalize` removes `SIMPLECOV_SHARD` again, and the coverage steps are never carried, so regeneration stays idempotent and removing the flag drops them.

**External Dependencies:**

- `active_support/core_ext/object/deep_dup` (each shard job gets its own copy of the job properties)

### GHB::DockerBuildJobBuilder

**Purpose:** Builds the `Docker Build (amd64)` and `Docker Build (arm64)` jobs that verify a `.dockerhub` repository's image still builds on each architecture, on every pull request and push, without publishing it.

**Location:** `lib/ghb/docker_build_job_builder.rb`

**Key Components:**

- `initialize(context:)`: Accepts a `GHB::BuildContext`
- `build`: Returns unless `.dockerhub` exists; otherwise adds `docker_build_amd64` and `docker_build_arm64`. Each job needs `variables`, is skipped by the `#skip-tests` trigger (`SKIP_TESTS`), declares `contents: read`, and runs one `Docker Build` step calling `cloud-officer/ci-actions/docker` (pinned to `GHB::CI_ACTIONS_VERSION`) with `push: 'false'` and its single `linux/<architecture>` platform, so no registry secrets are involved and fork pull requests work. An existing job's runner, timeout and extra step inputs are preserved; name, permissions, needs, `if:`, `push` and `platforms` are always regenerated

**Constants:**

- `RUNNERS`: Architecture to runner image — `ubuntu-latest` for `amd64` and the native `ubuntu-24.04-arm` runner for `arm64`, so neither build runs under QEMU emulation

**Integration:** Runs before `collect_required_status_checks`, so both job names become required branch-protection checks. Deploy jobs built afterwards include them in their `needs:`, so a broken image also blocks a deploy.

### GHB::PrBodyJobBuilder

**Purpose:** Builds the `PR Body Check` job, which fails a pull request whose body leaves a section of the repository's PR template missing, empty or still a placeholder. The check itself is the `cloud-officer/ci-actions/pr-body` action; it uses no AI.

**Location:** `lib/ghb/pr_body_job_builder.rb`

**Key Components:**

- `initialize(context:)`: Accepts a `GHB::BuildContext`
- `build`: Returns unless a `pull_request_template.md` file exists in `.github/`, the repository root or `docs/` (filename matched case-insensitively, as GitHub does); otherwise adds `pr_body`. The job has no `needs`, so it runs at once and no skip trigger (`#skip-all`, `#skip-tests`) can bypass it; its `if:` limits it to `pull_request` events, and the build workflow already triggers on `edited`, so fixing the body reruns it without a new commit. It declares `contents: read` and `pull-requests: read` and runs one `PR Body` step calling `cloud-officer/ci-actions/pr-body` (pinned to `GHB::CI_ACTIONS_VERSION`) with `github-token`. An existing job's runner, permissions, timeout and step inputs are preserved

**Integration:** Runs before `collect_required_status_checks`, so `PR Body Check` becomes a required branch-protection check. On push events the job is skipped; deploy jobs only fail on a `failure` result, so a skipped job never blocks them.

### GHB::CodeDeployJobBuilder

**Purpose:** Builds AWS CodeDeploy jobs for deploying applications via S3 and CodeDeploy, including environment-specific deployment jobs.

**Location:** `lib/ghb/code_deploy_job_builder.rb`

**Key Components:**

- `initialize(context:, code_deploy_pre_steps:)`: Accepts a `GHB::BuildContext` and the collected pre-deployment steps
- `build`: Creates CodeDeploy packaging and per-environment deployment jobs
- `build_rollout_steps`: Appends one `<Tier> ASG Rollout (<environment>)` step running `cloud-officer/ci-actions/codedeploy/asg-rollout` with `GHB.secrets(:aws)`, the environment and `asg_rollout_instances` to the deploy job of each `--asg_rollout_environments` entry's tier; without the option the deploy jobs keep their single step

**Constants:**

- `TEST_ONLY_SETUP_INPUTS`: Setup inputs (`apt-packages` and the `mongodb-`, `mysql-`, `opensearch-`, `rabbitmq-` and `redis-` prefixes) removed from the Setup pre-step, since the unit tests need them but packaging a deploy bundle does not

### GHB::VercelJobBuilder

**Purpose:** Builds the Vercel `beta_deploy` / `rc_deploy` / `prod_deploy` jobs — the Vercel counterpart to `CodeDeployJobBuilder`. Triggered when a `vercel.json` marker is present or `package.json` declares a `"vercel"` / `"next"` dependency. CodeDeploy takes precedence: when `appspec.yml` exists these jobs are left to `CodeDeployJobBuilder` so the `*_deploy` job names do not collide.

**Location:** `lib/ghb/vercel_job_builder.rb`

**Key Components:**

- `initialize(context:)`: Accepts a `GHB::BuildContext`
- `build`: Creates the three per-environment Vercel CLI deploy jobs (`prod` publishes with `--prod`; `beta`/`rc` deploy a preview build and capture the URL). Generated steps are Setup, Install Vercel CLI, Pull Vercel Environment Information, and Deploy Project to Vercel; any other step on an existing `*_deploy` job (e.g. project-specific `vercel alias` steps) is preserved across regenerations. The Vercel token reaches the CLI through the job `env` (`VERCEL_TOKEN`, alongside `VERCEL_ORG_ID` / `VERCEL_PROJECT_ID`), never as a `--token` argument, so it stays out of the runner's process table; pull and deploy bodies that exactly match the earlier `--token=${{ secrets.VERCEL_TOKEN }}` form are rewritten on regeneration, and customized bodies are left untouched.

**Constants:**

- `DEPLOYS`: The generated deploy jobs, mapping each environment key to its display name and Vercel CLI target (`beta` → "Beta Deploy"/`preview`, `rc` → "RC Deploy"/`preview`, `prod` → "Prod Deploy"/`production`)
- `GENERATED_STEP_NAMES`: The step names this builder owns; every other step found on an existing `*_deploy` job is treated as a custom step to preserve
- `NODE_VERSION_FILES`: Version files (`.node-version`, `.nvmrc`) that pin the Node version; when one exists, a `node-version` carried over from a previous Setup step is replaced by `node-version-file: <file>` (mirrors `LanguageJobBuilder#build_setup_step`)
- `DEPLOY_JOB_TIMEOUT_MINUTES`: Timeout for the deploy jobs (60), double the `GHB::DEFAULT_JOB_TIMEOUT_MINUTES` used elsewhere, because a Vercel build runs inside the deploy step
- `VERCEL_TOKEN_ENV`: The `${{secrets.VERCEL_TOKEN}}` value added to each deploy job's `env` unless the job already sets `VERCEL_TOKEN`
- `LEGACY_TOKEN_FLAG`: The `--token=${{ secrets.VERCEL_TOKEN }}` argument earlier generated run bodies carried, matched exactly to migrate those bodies

### GHB::AwsJobBuilder

**Purpose:** Builds the "AWS" job for custom AWS deployment scripts.

**Location:** `lib/ghb/aws_job_builder.rb`

**Key Components:**

- `initialize(context:)`: Accepts a `GHB::BuildContext`
- `build`: Creates the AWS job if `.aws` file exists

### GHB::XcodeCloudJobBuilder

**Purpose:** Builds the "macOS Publish" job that publishes the notarized application Xcode Cloud built for a version tag.

**Location:** `lib/ghb/xcode_cloud_job_builder.rb`

**Key Components:**

- `initialize(context:)`: Accepts a `GHB::BuildContext`
- `build`: With `--xcode_cloud_publish`, creates the `macos_publish` job running `cloud-officer/ci-actions/xcode-cloud/publish` on macOS with `GHB.secrets(:aws)` and `PUBLISH_SETTINGS`
- `build_if_statement`: Runs the job on tags only, when `vars.XCODE_CLOUD_BUCKET` is set, the run was not cancelled and no needed job failed

**Constants:**

- `PUBLISH_SETTINGS`: App Store Connect secrets, Apple team and bucket passed to the action
- `JOB_TIMEOUT_MINUTES`: Job timeout (60), longer than the action's 45-minute wait for the Xcode Cloud build

### GHB::SlackJobBuilder

**Purpose:** Builds the "Publish Statuses" job for Slack build notifications.

**Location:** `lib/ghb/slack_job_builder.rb`

**Key Components:**

- `initialize(context:)`: Accepts a `GHB::BuildContext`
- `build`: Creates the Slack notification job if not skipped

### GHB::PhpPackagesBuilder

**Purpose:** Switches the PHP jobs from `shivammathur/setup-php` to Ubuntu apt packages when the repository has a `php-packages.txt`.

**Location:** `lib/ghb/php_packages_builder.rb`

**Key Components:**

- `PhpPackagesBuilder.parse(content)`: One apt package per word, `#` comments and blank lines dropped
- `ENV_KEY`: The `PHP-PACKAGES` workflow env key; public so `Application#generated_env_keys` can mark it as generator-owned for `Workflow#prune_env`
- `build`: No-op without `php-packages.txt`, so other repositories are untouched; raises `ConfigError` when the file lists no package. Runs after every job builder and before `Workflow#adopt_aws_role`, so it also reaches the CodeDeploy job's copy of the setup step. It stores the list in the `PHP-PACKAGES` env and, on every `cloud-officer/ci-actions/setup` step with `php-*` inputs and every `linters/phpstan` / `linters/phpcs` step, sets `php-packages: ${{env.PHP-PACKAGES}}` and merges `GHB.secrets(:aws)` when the step has no `aws-*` input, which makes `adopt_aws_role` grant the job `id-token: write`
- Runner: left unchanged; `ubuntu-latest` and the organization larger runners run Ubuntu 26.04

### GHB::AutoApproveManager

**Purpose:** Manages auto-approve workflow generation for code owners, providing automatic approval of pull requests authored by CODEOWNERS. The workflow only approves — it never merges — which is why it is named "Auto-approve".

**Location:** `lib/ghb/auto_approve_manager.rb`

**Key Components:**

- `initialize(auto_approve_workflow:)`: Accepts the auto-approve workflow object
- `save`: Configures the auto-approve workflow with CODEOWNERS detection and auto-approval, and writes `.github/workflows/auto-approve.yml` (removing the legacy `auto-merge.yml` if present). Both the CODEOWNERS membership check and the approval step use `GH_BOT_PAT`, so the bot identity satisfies the `require_code_owner_reviews` branch-protection rule. The approval step's head-commit lookup (the `#skip-*` trigger check) runs with the run's `${{github.token}}` instead, since `GH_BOT_PAT` has no contents read on the target repository
- `save` also declares a `contents: read` least-privilege token (used only for the base checkout and the head-commit lookup; team membership and approval authenticate via `GH_BOT_PAT`), a per-PR `concurrency` group cancelling superseded runs, and an `if:` guard that skips drafts and never runs the privileged `pull_request_target` token against a fork's head

**Constants:**

- `CODEOWNERS_CHECK_SCRIPT`: Bash resolving the CODEOWNERS file (`.github/CODEOWNERS`, `CODEOWNERS`, `docs/CODEOWNERS`), collecting `@handles` from the catch-all (`*`) line only, and setting the step output `is_owner`; a team handle is resolved through the org team membership API
- `APPROVE_SCRIPT`: Bash that leaves the PR for human review when the head commit subject carries a `#skip-all`, `#skip-licenses`, `#skip-linters` or `#skip-tests` trigger (required checks may have been skipped), and skips instead of failing when the approver resolves to the PR author (GitHub rejects self-approval, e.g. the dependency bot on its own PRs)

**External Dependencies:**

- `fileutils` (Ruby stdlib, for removing the legacy `auto-merge.yml`)

### GHB::DependabotManager

**Purpose:** Removes the dependabot config and the retired cron dependency workflows from the target repository. Generates nothing.

**Location:** `lib/ghb/dependabot_manager.rb`

**Key Components:**

- `save`: Removes `.github/dependabot.yml` if present (CVE alerts are handled by repository settings), then removes `.github/workflows/dependencies.yml` and `.github/workflows/soup.yml` unconditionally. The cron dependency workflow was retired because it wrote `secrets.GH_PAT` into `~/.gitconfig` in cleartext and then ran package-manager updates whose install scripts execute third-party code in the same job; dependency updates now run outside CI. Deleting both files on every run cleans up existing repositories instead of orphaning a workflow nothing maintains

**External Dependencies:**

- `fileutils`

### GHB::DockerhubManager

**Purpose:** Manages Docker Hub image publishing workflow generation.

**Location:** `lib/ghb/dockerhub_manager.rb`

**Key Components:**

- `initialize(dockerhub_workflow:)`: Accepts DockerHub workflow object
- `save`: Configures and writes `.github/workflows/docker.yml` if a `.dockerhub` file exists. The publish job's first step, `Verify Tag Is On Default Branch`, asks the GitHub compare API (`${{github.token}}`, no checkout) whether the tagged commit is identical to or behind the default branch and fails otherwise, so only a commit that already passed the default branch's required status checks can be published. The workflow declares a `contents: read` least-privilege default and the single publish job opts into the scopes `cloud-officer/ci-actions/docker` needs (`attestations: write`, `id-token: write` for build-provenance signing); Docker Hub itself authenticates via `DOCKER_USERNAME` / `DOCKER_PASSWORD`, so `packages: write` is deliberately not requested

### GHB::GitignoreManager

**Purpose:** Manages `.gitignore` file generation by detecting project types, fetching templates from gitignore.io, and applying project-specific modifications.

**Location:** `lib/ghb/gitignore_manager.rb`

**Includes:** `GHB::FileScanner`

**Key Components:**

- `initialize(context:, rules:)`: Accepts a `GHB::BuildContext` and an optional `GHB::GitignoreRules` (defaults to one built from the context)
- `update`: Returns immediately under `--skip_gitignore`. Otherwise detects templates, fetches from API with a 30-second timeout (a network error or non-200 response raises `ConfigError`), validates the response body with `GHB::GitignoreRules#validate_template!` before any transform or write (so a rejected body raises `ConfigError` and leaves `.gitignore` untouched), applies modifications, appends a single managed section — one `# BEGIN Managed patterns` / `# END Managed patterns` block whose body holds one blank-line-separated group per tool or credential set, built from `GHB::GitignoreRules#detect_custom_pattern_groups` — and writes `.gitignore`. The groups are flattened here into the pattern list handed to `GHB::GitignoreRules#preserve_custom_entries` for its "skip already-managed lines" comparison

**Internal Dependencies:**

- `GHB::GitignoreRules`

**External Dependencies:**

- `httparty`

### GHB::GitignoreRules

**Purpose:** Pure rule logic for `.gitignore` generation — template detection, excluded-path building, and content transforms. Extracted from `GitignoreManager` so the logic has a public, directly-testable API while `GitignoreManager` retains the I/O orchestration (HTTP fetch and file writes).

**Location:** `lib/ghb/gitignore_rules.rb`

**Includes:** `GHB::FileScanner`

**Key Components:**

- `initialize(context:)`: Accepts a `GHB::BuildContext`
- `detect_gitignore_templates(config)`: Returns the sorted list of detected gitignore templates, testing every configured extension against one scan of the tree
- `build_gitignore_excluded_paths`: Builds excluded paths from `languages.yaml` config, submodules, and `--excluded_folders`
- `uncomment_jetbrains_patterns(content)`: Uncomments JetBrains IDE patterns
- `comment_conflicting_patterns(content)`: Comments out directory patterns (`bin/`, `lib/`, `var/`) that conflict with common project directories
- `validate_template!(body)`: Raises `ConfigError` unless the gitignore.io body is at most 1 MB, valid UTF-8 without NUL/control characters (tab, CR and LF allowed), not HTML, framed by the `# Created by https://www.toptal.com/developers/gitignore/api/` header line and `# End of https://www.toptal.com/developers/gitignore/api/` footer line, and every non-blank, non-comment line is a sane pattern: not a bare `!`, at most 1024 characters, no trailing unescaped backslash, and not a non-negated catch-all (`*`, `**`, `*.*`, `**/*` after trimming surrounding slashes) that would ignore the whole repository
- `preserve_custom_entries(git_ignore, custom_patterns)`: Preserves custom entries from an existing `.gitignore`, dropping a hand-added copy of a now-managed pattern that sits outside the managed section (the legacy `# BEGIN AI Assistants` markers are still recognized, so older files migrate; exact line match only, so `docs/migration/keep.md` survives even though `docs/migration/` is managed) — the regenerated block is the single source of truth, and keeping the stray line would emit it twice
- `MANAGED_SECTION_BEGIN` / `MANAGED_SECTION_END`: The public `# BEGIN Managed patterns` / `# END Managed patterns` sentinel lines `GitignoreManager#update` writes around the managed section
- `detect_custom_pattern_groups(config)`: Returns the always-appended custom patterns grouped per tool (comment line plus that tool's ignore rules), regardless of whether the corresponding tool is detected, so they cannot be accidentally committed. Grouping keeps a tool contributing several rules (e.g. the Claude Code skill review artifacts) rendered as one commented block instead of being split into arbitrary pairs

### GHB::RepositoryConfigurator

**Purpose:** Configures GitHub repository settings including the default-branch protection ruleset, security features (vulnerability alerts, secret scanning, CodeQL), repository options, and the default GitHub Actions workflow token permissions via the GitHub REST API.

**Location:** `lib/ghb/repository_configurator.rb`

**Key Components:**

- `initialize(options:, required_status_checks:, default_branch:)`: Accepts options, collected status checks, and default branch
- `configure`: Returns immediately under `--skip_repository_settings`. Otherwise validates GITHUB_TOKEN, retrieves repo info, adopts the default branch GitHub reports, and configures the branch protection ruleset, security features, and repository options. Ends with a success line or the count of non-fatal warnings

**Private Methods:**

- `adopt_repository_default_branch(repository_default_branch)`: Switches to the default branch the repository API reports when it differs from the one detected locally via git, with a warning
- `configure_branch_protection(github_client, repo_url)`: Reads the current state from the `github-build` ruleset, or from the classic branch protection rule when no ruleset exists yet (first run after the migration), assembles the expected check list (generated jobs, augmented checks, Xcode Cloud checks), validates it, applies the ruleset, and only then deletes the classic rule
- `fetch_ruleset(github_client, repo_url)`: Finds the repository-level branch ruleset named `RULESET_NAME` (organization rulesets with the same name are ignored) and fetches it in full, since the list endpoint omits the rules
- `fetch_classic_protection(github_client, repo_url)`: Reads the classic branch protection rule of the default branch, or `nil` on 404
- `ruleset_state(ruleset)` / `classic_state(protection)`: Normalize either source into the required checks (context plus optional `integration_id`), the bypass actors, and the review dismissal restriction. Classic `bypass_pull_request_allowances` users, teams and apps become `pull_request`-mode bypass actors, and classic `dismissal_restrictions` users and teams become the `pull_request` rule's `dismissal_restriction`
- `classic_actors(allowances, actor_types)`: Maps classic users/teams/apps to `{ id:, type: }` actors, dropping entries without an `id` (GitHub rejects a null actor id with 422)
- `apply_ruleset(github_client, repo_url, ruleset, payload)`: Creates the ruleset (`POST`, 201) or updates it in place (`PUT`), then verifies the response
- `verify_ruleset(applied, payload)`: Raises unless GitHub reports the ruleset as `active` with every requested rule type, so a ruleset that did not take effect never leads to the classic rule being deleted
- `delete_classic_protection(github_client, repo_url)`: Deletes the classic branch protection rule of the default branch; a failure is a counted warning, since the ruleset already protects the branch
- `augment_required_status_checks`: Adds integration-derived checks to the collected list — a `Vercel` check when `GHB.vercel?` is true (a `vercel.json` marker, or a `"vercel"` / `"next"` dependency in `package.json`), plus the check names of a hand-maintained `.github/workflows/smoke.yml` (read dynamically with `Psych.safe_load` and YAML aliases enabled, since that workflow is intentionally not generated, and expanded through `GHB::CheckNames.for_job` so matrix jobs require the names GitHub reports; an unresolvable job is a counted warning). CodeQL checks are deliberately excluded: default setup runs in "smart mode" and only on relevant file changes, so it blocks PRs through code scanning alerts rather than a required check
- `log_codeql_languages(github_client, repo_url)`: Reports the languages CodeQL default setup covers (filtering the redundant `javascript-typescript` / `typescript` entries the API returns alongside `javascript`); informational only — it contributes no required checks
- `discover_xcode_cloud_checks(github_client, repo_url, actual_checks, expected_checks, protection_exists)`: Returns Xcode Cloud checks when a `ci_scripts` directory exists, dispatching to the protection-based or commit-status-based discovery below
- `sync_required_checks?(expected_checks, actual_checks, protection_exists)`: Returns whether to overwrite the remote check list. When checks are only missing (new jobs), it prints them as added and syncs without asking, since that only tightens protection. When the remote list has extra checks (renamed or removed jobs, or checks added by hand), it prints the missing and extra checks and syncs only when `--sync_required_status_checks` is set or, when stdin is a terminal, when the user answers `y`/`yes` to a `[y/N]` prompt; otherwise it raises
- `sync_confirmed?`: The confirmation behind `sync_required_checks?` — `true` under `--sync_required_status_checks`, `false` without a terminal on stdin, otherwise the answer to the prompt
- `build_ruleset_payload(current, expected_checks, sync_required_status_checks)`: Builds the ruleset body targeting `~DEFAULT_BRANCH` (so a default-branch rename needs no change) with the `deletion`, `non_fast_forward`, `required_signatures`, `pull_request` and `required_status_checks` rules, keeping the current bypass actors
- `pull_request_parameters(current)`: One approval, code-owner review, last-push approval, stale-review dismissal, required conversation resolution, squash/rebase merges, plus the current dismissal restriction when there is one
- `ruleset_status_checks(current, expected_checks, sync_required_status_checks)`: Reuses the current check list unless syncing, preserving `integration_id` values when syncing so integration checks such as Xcode Cloud are not clobbered
- `report_xcode_cloud_checks(xcode_checks, source)`: Prints the discovered Xcode Cloud checks and where they were found; finding none is a counted warning
- `discover_xcode_cloud_checks_from_protection(actual_checks, expected_checks)`: Extracts Xcode Cloud checks from the existing ruleset or classic rule by finding checks not in the expected set
- `discover_xcode_cloud_checks_from_statuses(github_client, repo_url)`: Discovers Xcode Cloud checks from commit statuses on the default branch for new repos without existing protection
- `configure_repository_options(github_client, repo_url)`: Applies merge strategy, wiki/projects, and delete-branch-on-merge settings, then sets the repository's default workflow `GITHUB_TOKEN` permissions to `WORKFLOW_TOKEN_PERMISSIONS`
- `enable_security_features` / `disable_security_features` / `set_security_features(github_client, repo_url, state, **)`: Toggle the `SECRET_SCANNING_SETTINGS` by repository visibility through a single shared PATCH
- `enable_codeql_default_setup` / `disable_codeql_default_setup`: Toggles CodeQL default setup by repository visibility
- `disable_code_quality_default_setup`: Sets Code Quality default setup to `not-configured` on a private repository (Code Quality is billed per active committer on private repos); public repos are left untouched
- `warn_unless_successful(response, action)`: Downgrades a non-2xx response on a best-effort call (reading CodeQL default setup, disabling Advanced Security, CodeQL or Code Quality on a private repository) to a counted warning carrying the status and a truncated body, instead of failing the run

**Constants:**

- `RULESET_NAME`: `github-build`, the name of the repository ruleset this tool owns
- `CLASSIC_BYPASS_ACTOR_TYPES` / `CLASSIC_DISMISSAL_ACTOR_TYPES`: How classic allowance lists map to ruleset actor types
- `SECRET_SCANNING_SETTINGS`: The secret-scanning toggles flipped together by repository visibility
- `WORKFLOW_TOKEN_PERMISSIONS`: The repository Actions workflow defaults applied on every run — `default_workflow_permissions: read` so a workflow without its own `permissions:` block gets a read-only `GITHUB_TOKEN`, and `can_approve_pull_request_reviews: false` since the generated auto-approve workflow approves with `GH_BOT_PAT`, not the run token

**Errors:** Raises `GHB::ConfigError` when `GITHUB_TOKEN` is missing or `.github/workflows/smoke.yml` cannot be loaded as YAML (the message names the file), and `GHB::RepositorySettingsError` when the remote check list has extra checks and the mismatch is neither synced by `--sync_required_status_checks` nor confirmed at the prompt, and when GitHub does not apply the ruleset as requested.

**Internal Dependencies:**

- `GHB::CheckNames`
- `GHB::GitHubAPIClient`

**External Dependencies:**

- `json`
- `psych`
- `uri`

### GHB::Workflow

**Purpose:** Models a GitHub Actions workflow with serialization to/from YAML.

**Location:** `lib/ghb/workflow/workflow.rb`

**Key Components:**

- `initialize(name)`: Creates workflow with name
- `read(file)`: Parses existing workflow YAML file with `Psych.safe_load` and YAML aliases enabled (anchors are expanded, so the rewritten file has none), normalizing `github_token:` keys to `github-token:`. Raises `ConfigError` naming the file on any YAML load failure (syntax error or a type `safe_load` disallows, such as an unquoted date), a document root that is not a mapping, a job or step that is not a mapping, or a workflow or job `permissions:` value that is neither a mapping nor `read-all` / `write-all` (`validate_permissions`)
- `adopt_aws_role`: Moves every step whose `with:` still carries exactly `GHB::LEGACY_AWS_CREDENTIALS` onto the current `:aws` bundle (other inputs, the region included, are kept; customised keys are left alone), because `Step#default_with` would otherwise copy the key-only references forward on every regeneration. Then grants `id-token: write` to each job with an `aws-role-to-assume` step, without which the runner issues no OIDC token: a job with no permissions of its own first inherits the workflow's (or `contents: read`), since a job-level block replaces them entirely. Scalar permissions are handled by `with_id_token`: `write-all` is kept and `read-all` is expanded to `READ_ALL_PERMISSIONS` plus `id-token: write`. Idempotent
- `write(file, header:)`: Writes workflow to YAML file, rewriting `${GITHUB_*}` references to `${{github.*}}` in YAML values via `rewrite_github_refs` while preserving them in shell `run:` bodies (where they are runner-exported env vars). `${{secrets.GITHUB_TOKEN}}` is deliberately **not** rewritten to `${{secrets.GH_PAT}}`: the former blanket rewrite put a long-lived org-scoped PAT into every step's environment and silently overrode a `GITHUB_TOKEN` a user had set on purpose in a preserved job. The rewrite that does run goes the other way — `rewrite_retired_secrets` replaces every `GHB::RETIRED_SECRETS` reference (`${{secrets.GH_PAT}}`) with `${{github.token}}`, `run:` bodies included, since a retired secret is dead in every position it can appear. A step needing more than the run token names an explicit, still-live secret
- `prune_env(keys)`: Deletes each of the given workflow-level env keys that nothing outside the `env:` block references as `env.KEY` or `env['KEY']`, so env values left by a generator option that no longer applies do not accumulate across regenerations. Keys outside the given list are never touched, and nothing is pruned when the workflow indexes `env[...]` with a dynamic expression, since any key could then be in use
- `do_job(id, &block)`: DSL method to define jobs. A block taking one parameter is yielded the `GHB::Job`, so builders call its DSL on an explicit receiver; a zero-arity block is `instance_eval`ed against the job for the older implicit-receiver form
- `carry_job(id, from:, source_id:, &block)`: Like `do_job`, but first carries the properties of the job `source_id` (default `id`) of the `from` workflow over through `Job#carry_over`, so hand-made edits survive regeneration
- `do_name`, `do_run_name`, `do_on`, `do_permissions`, `do_env`, `do_defaults`, `do_concurrency`: DSL setters for the top-level workflow keys
- `deploy_needs`: Returns the job ids a deploy job must wait on — every job defined at the moment it is called, so the first deploy builder to run gets the variables, linter, licenses, unit-test, Docker build and PR body jobs
- `deploy_if_statement`: Returns the shared `if:` guard applied to deploy jobs
- `to_h`: Converts workflow to hash for YAML serialization

**Attributes:**

- `name`, `run_name`, `on`, `permissions`, `env`, `defaults`, `concurrency`, `jobs`

**Constants:**

- `GITHUB_ENV_VAR_REGEX`: Matches the `${GITHUB_*}` shell-style references that `rewrite_github_refs` converts to `${{github.*}}` in YAML values
- `SCALAR_PERMISSIONS`: The non-mapping `permissions:` values GitHub accepts (`read-all`, `write-all`)
- `READ_ALL_PERMISSIONS`: The per-scope read mapping equivalent to `read-all`, used when `id-token: write` must be added to it

**External Dependencies:**

- `active_support/core_ext/hash/keys`
- `fileutils` (Ruby stdlib)
- `psych`

### GHB::CopyableProperties (Module)

**Purpose:** Shared `copy_properties` implementation for the workflow data models, so `Job` and `Step` carry hand-made edits over from a previously generated workflow through one implementation instead of two. Each including class declares its own `COPYABLE_PROPERTIES`.

**Location:** `lib/ghb/workflow/copyable_properties.rb`

**Key Components:**

- `copy_properties(object, properties = self.class::COPYABLE_PROPERTIES)`: Copies each listed property from `object` onto the receiver, returning early on a `nil` source and raising `ArgumentError` when the source does not respond to a requested property

**Included By:**

- `GHB::Job`, `GHB::Step`

### GHB::Job

**Purpose:** Models a GitHub Actions job with steps and configuration.

**Location:** `lib/ghb/workflow/job.rb`

**Key Components:**

- `initialize(id)`: Creates job with identifier
- `copy_properties(object, properties)`: Copies properties from another job, defaulting to `COPYABLE_PROPERTIES` (provided by `GHB::CopyableProperties`)
- `do_step(name, options, &block)`: DSL method to define steps. Like `Workflow#do_job`, a one-parameter block is yielded the `GHB::Step` while a zero-arity block is `instance_eval`ed against it
- `carry_over(old_job)`: Copies the properties of a previously generated job and records it as `carried_from`
- `carry_step(name, from:, &block)`: Like `do_step`, but first copies the properties of the step with the same name in `from` (default `carried_from`)
- `self.evaluate(target, block)`: Runs a DSL block against a job or step, by yielding or by `instance_eval` depending on its arity
- `do_name`, `do_permissions`, `do_needs`, `do_if`, `do_runs_on`, `do_environment`, `do_concurrency`, `do_outputs`, `do_env`, `do_defaults`, `do_timeout_minutes`, `do_strategy`, `do_continue_on_error`, `do_container`, `do_services`, `do_uses`, `do_with`, `do_secrets`: DSL setters for the job keys
- `to_h`: Converts job to hash for YAML serialization, emitting `timeout-minutes` as `GHB::DEFAULT_JOB_TIMEOUT_MINUTES` when the job sets none

**Constants:**

- `COPYABLE_PROPERTIES`: Job keys carried over from a previously generated workflow so hand-made edits survive regeneration (every attribute except `id` and `steps`)

**Attributes:**

- `id`, `name`, `permissions`, `needs`, `if`, `runs_on`, `environment`
- `concurrency`, `outputs`, `env`, `defaults`, `steps`, `timeout_minutes`, `strategy`
- `continue_on_error`, `container`, `services`, `uses`, `with`, `secrets`
- `carried_from` (read-only): the previously generated job this one was carried from, if any

### GHB::Step

**Purpose:** Models a single step within a GitHub Actions job.

**Location:** `lib/ghb/workflow/step.rb`

**Key Components:**

- `initialize(name, options)`: Creates step with name and optional configuration
- `copy_properties(object, properties)`: Copies properties from another step, defaulting to `COPYABLE_PROPERTIES` (provided by `GHB::CopyableProperties`)
- `do_id`, `do_if`, `do_name`, `do_uses`, `do_run`, `do_shell`, `do_with`, `do_env`, `do_continue_on_error`, `do_timeout_minutes`: DSL setters for the step keys
- `find_step(steps, step_name)`: Finds a step by name in a list
- `default_with(defaults)`: Sets `with:` only when the step has none, so inputs carried over from the previous workflow (hand edits included) win over generator defaults
- `to_h`: Converts step to hash for YAML serialization
- `initialize_copy(source)`: Deep-copies `with` and `env` so `dup`/`deep_dup` yield a step independent of its source

**Constants:**

- `COPYABLE_PROPERTIES`: Step keys carried over from a previously generated workflow (every attribute except `name`, which is the lookup key)

**Attributes:**

- `id`, `if`, `name`, `uses`, `run`, `shell`, `with`, `env`
- `continue_on_error`, `timeout_minutes`

**External Dependencies:**

- `active_support/core_ext/object/deep_dup`

### Configuration Files

**Purpose:** YAML configuration files defining linters, languages, and options.

**Locations:**

- `config/linters.yaml`: Linter definitions with patterns and configurations
- `config/languages.yaml`: Language definitions with setup options, dependencies (including `install_dirs` for exclusion), and top-level `excluded_dirs` for non-package-manager directories
- `config/gitignore.yaml`: Gitignore template detection rules
- `config/actions.yaml`: Pinned versions for external (third-party) GitHub Actions emitted into generated workflows; single source of truth read via `GHB.external_action` and bumped by the external-actions cron
- `config/options/apt.yaml`: APT package configuration
- `config/options/mongodb.yaml`: MongoDB service version and settings
- `config/options/mysql.yaml`: MySQL service version and settings
- `config/options/redis.yaml`: Redis service version and settings
- `config/options/opensearch.yaml`: OpenSearch service version and settings
- `config/linters/`: Bundled linter config templates copied or symlinked into target repositories by `GHB::LinterJobBuilder` (`.rubocop.yml`, `.eslintrc.json`, `.flake8`, `.bandit`, `.yamllint.yml`, `.pmd.xml`, `.semgrepignore`, `.cfnlintrc`, `.swiftlint.yml`, `trivy.yaml`, `.trivyignore`, `.golangci.yml`, `.hadolint.yaml`, `.protolint.yaml`, `.markdownlint-cli2.yaml`, `.shellcheckrc`, `.editorconfig`, and `config/brakeman.yml` for Brakeman, which is written into the Rails app's own `config/` directory). The subset listed in `GHB::LinterIgnoreRenderer::FORMATS` has its excluded-dirs block regenerated on copy
- `config/linters/.trivyignore`: Shared baseline of Trivy IDs (CVE, secret and misconfiguration check IDs are all accepted) suppressed in every repository, each annotated with the reason it is wrong or unfixable everywhere. Unlike `trivy.yaml` it is not merge-managed: it is symlinked from the scripts submodule's or a local `linters/` directory when present, otherwise copied fresh from the bundled template on each run, so repo-local additions to it do not survive a rebuild. Repo-specific exclusions belong in that repo's `trivy.yaml`, outside the managed `ghb:excluded-dirs` block

### bin/update_versions.sh

**Purpose:** Shell script to update language and service versions in configuration files.

**Location:** `bin/update_versions.sh`

**Key Components:**

- Fetches latest versions from official sources (go.dev, nodejs.org, etc.); Python and Ruby come from `mise ls-remote`, keeping only stable `X.Y.Z` releases
- Tracks LTS lines where the upstream distinguishes them: Node.js takes the newest `nodejs.org/dist/index.json` entry whose `lts` field is set (skipping Current releases), and Java takes Adoptium's `most_recent_lts`
- Updates `config/languages.yaml` with latest language versions
- Updates `config/options/*.yaml` with latest service versions
- Uses `yq` for YAML manipulation (always invoked as `yq e --indent=2 ... -i <file>`)
- `require_version(name, value, min_major)`: Aborts with `::error::could not resolve the latest <name> version` when a lookup resolves to an empty or `null` value, so a failed upstream fetch can never write an empty version into a config file. With the optional `min_major`, also aborts when the resolved major version is below it — used for MongoDB, whose committed major is passed so a bad lookup cannot downgrade it
- `write_patches(name, language, product)`: Writes the `latest_patches` list of Go, Node.js, PHP, Python and Ruby in `config/languages.yaml` from the release lines endoflife.date lists as not yet end of life, and aborts when none can be resolved

**Behavior:** Runs under `set -euo pipefail`; because the filter stages (`jq`, `grep`, `sort`, `tail`) exit 0 on empty input, each lookup pipeline ends with `|| true` and is validated by `require_version`. The AWS-first service lookups (Aurora MySQL, ElastiCache Valkey, OpenSearch) still degrade to their public fallback when the AWS CLI is unavailable; MongoDB is resolved from the upstream `mongodb/mongo` tags only, since DocumentDB engine versions are not MongoDB server releases, and an unresolved or unsupported Valkey version degrades to the `latest` tag. Covered by `tests/update_versions.bats`, which stubs `curl`/`aws`/`mise` and runs against a throwaway copy of `config/`.

### bump-actions/bump-actions.sh

**Purpose:** Resolves each external GitHub Action in `config/actions.yaml` to its latest upstream version and (with `--apply`) rewrites the pinned versions in place. Powers the weekly `external-actions-bump.yml` cron, which opens a review PR with the bumps. Because the Ruby builders read the same manifest via `GHB.external_action`, bumping it propagates the new version to every generated workflow.

**Location:** `bump-actions/bump-actions.sh`

**Key Components:**

- `main`: Parses `--apply` / `--pr-body-file`, reads the manifest, resolves bumps, and optionally rewrites the manifest and emits a PR body with a bumps table and truncated upstream release notes
- `resolve_bump(org/repo, version)`: Determines the new version for a ref — floating major tags (`vN`) bump only when the upstream major increases; exact semver pins bump to the latest strictly-newer release; SHA pins and branch pins are skipped
- `manifest_entries`, `latest_version`, `tag_exists`, `version_gt`, `apply_bump`: Individually-testable helpers (covered by `tests/bump-actions.bats`)
- `is_valid_version`: Accepts only plain numeric versions with an optional leading `v`; `latest_version` ignores any other upstream release tag and `apply_bump` refuses to write one, since upstream tag names are untrusted input to `sed`

**Behavior:** Skips `cloud-officer/*` actions (versioned separately via `CI_ACTIONS_VERSION`); honors `BUMP_MANIFEST` to override the manifest path for testing; requires an authenticated `gh` on `PATH`.

## Software of Unknown Provenance

See [soup.md](soup.md) for the complete list of third-party dependencies.

This project uses Ruby gems for:

- **Core functionality:** activesupport (hash manipulation and deep cloning), httparty (HTTP client), psych (YAML parsing), optparse (CLI arguments)
- **Development:** rubocop and extensions (code linting), rspec (testing), webmock (HTTP stubbing), simplecov (coverage reporting)

All dependencies are managed via Bundler with versions locked in `Gemfile.lock`. `.soup.json` at the repository root is the source of truth for the hand-authored fields below; `docs/soup.md` is generated from it by the `cloud-officer/ci-actions/soup` step in the build workflow and is never edited by hand.

Each entry carries three reviewed fields:

- **Risk Level** (per IEC 62304): *Low* — a failure cannot lead to harm; *Medium* — a failure can lead to reversible harm; *High* — a failure can lead to irreversible harm. `httparty` is the only High entry, since it carries every GitHub REST call that rewrites branch protection and repository security settings.
- **Requirements** — why this project needs the library, in terms of its actual usage sites. Transitive packages pulled in only by another gem are recorded as `Dependency`.
- **Verification Reasoning** — why this library rather than an alternative (official/vendor-maintained, sole provider of a capability, or the reference implementation for a tool the project already targets). Transitive packages are recorded as `Dependency`.

The list is validated on every architecture review for accuracy (Requirements match real usage), completeness (every `Gemfile.lock` package is present), staleness (removed packages are dropped), and Risk Level appropriateness.

## Critical algorithms

### Linter Detection Algorithm

**Purpose:** Automatically detects which linters should be enabled based on file patterns.

**Location:** `lib/ghb/linter_job_builder.rb` in `GHB::LinterJobBuilder#build`

**Implementation:**

1. Loads linter configuration from `config/linters.yaml`
2. Parses `.gitmodules` for submodule paths to exclude, ignoring a path that is absolute or contains a `..` segment so a crafted entry cannot steer scanning or symlinks outside the repository
3. Skips any linter disabled on the command line — a key listed in `--ignored_linters`, or Semgrep under `--skip_semgrep` — deleting its config files first so a disabled linter leaves nothing behind
4. For each remaining linter, uses pure Ruby `find_files_matching` with regex pattern matching to search for files
5. Excludes specified folders, submodules, config-driven directories, and gitignored paths from search
6. If a `content_match` string is configured, further filters matched files by checking file contents via `file_contains?`. When `content_match_pattern` is also set, only files whose path matches that sub-pattern require the content check; other files pass through unconditionally
7. If a `shebang_match` regex is configured, keeps every file matched by extension as-is and requires the extensionless ones to carry a matching shebang on their first line (via `file_shebang_matches?`), so ShellCheck picks up extensionless shell deliverables without being handed a Ruby or Python script it would fail on with SC1071
8. If matching files remain, enables the linter and resolves each of its configuration files via a priority chain. A linter's `config` may be a single file name or a list (e.g., Trivy ships `["trivy.yaml", ".trivyignore"]`); `configs_for` normalizes it and each entry is resolved independently: cleans up deprecated config files that were renamed (tracked via `RENAMED_CONFIGS` constant, e.g., `.markdownlint.yml` → `.markdownlint-cli2.yaml`), preserves existing project-specific configs (when `preserve_config` is set and a non-symlink file exists, e.g., KTLint's `.editorconfig`), creates symlinks to a scripts submodule `linters/` directory, creates symlinks to a local `linters/` directory (via `link_config`, which creates the config's parent directory and rebases the link target onto it, so a nested config such as Brakeman's `config/brakeman.yml` links to `../linters/config/brakeman.yml` rather than a dangling path; both skipped for `.editorconfig`, which is always written as a real file rather than a symlink, and for a *project-owned* config — see `project_owned_config?`: a merge-managed config the project has deliberately turned from a symlink into a real file carrying the sentinel block, which re-symlinking would silently discard), or falls back to `atomic_copy_config` to safely copy bundled configs with optional transformation (e.g., regenerating the excluded-dirs block via `GHB::LinterIgnoreRenderer` for managed configs, switching `.eslintrc.json`'s default `sourceType` from `commonjs` to `module` when `package.json` sets `"type": "module"` (`esm_package?`, mirroring how Node decides whether `.js` is an ES module), or uncommenting Rails rules in `.rubocop.yml`). For merge-managed configs (`trivy.yaml`), `config_source` points `atomic_copy_config` at the project's own existing file when it already carries the sentinel block, so the managed `scan.skip-dirs` block is regenerated while project-added entries outside it (extra skip-dirs, or a repo-local `scan.skip-files`) are preserved. This is what lets a repo whose shared configs come from a scripts submodule carry an exclusion that must not leak into the other repos sharing that submodule
9. Creates workflow job with appropriate steps for each enabled linter

**Complexity:** O(n * m) where n = number of linters, m = files in repository

### Language Detection Algorithm

**Purpose:** Detects programming languages and their dependencies to configure build jobs.

**Location:** `lib/ghb/language_job_builder.rb` in `GHB::LanguageJobBuilder#build`

**Implementation:**

1. Loads language and options configurations from YAML files
2. For each language entry (skipping non-Hash values like `excluded_dirs`), uses pure Ruby `find_files_matching` to search for files matching the language's file extension
3. Verifies dependency files exist (e.g., `go.mod`, `package.json`); when none is found, the language's version file is still reconciled against the recommended version (`reconcile_unused_version_file`) and no job is generated
4. Scans up to two directory levels below the repo root for sub-project dependency files (excluding vendored/ignored directories) and generates per-subdirectory package manager and test steps
5. Checks dependency files (including sub-project files) for database dependencies (MongoDB, MySQL, Redis, OpenSearch) using `file_contains?`
6. Detects version files (`.ruby-version`, `.nvmrc`, etc.) and validates against recommended versions
7. Merges setup options with version validation (strict mode auto-updates version files and env vars to recommended values, non-strict warns, keeps env vars and moves an `X.Y.Z` version file only to the newest patch of its minor). A version file pinning fewer segments than the recommendation is not a mismatch, and in strict mode, or after such a patch update, the `.ruby-version` value is also written into `Gemfile`, `Gemfile.lock`, a `Dockerfile` `ARG RUBY_VERSION=` line and the `ruby@X.Y` names of Homebrew formulae
8. Creates unit test workflow job with appropriate setup, package manager, and test steps
9. For Swift projects with Xcode Cloud (`ci_scripts` directory), builds the unit test job so its dependency steps are still collected (CodeDeploy pre-steps, `Podfile.lock` licenses step), then deletes the job from the workflow

**Complexity:** O(n * m) where n = number of languages, m = files in repository

### Required Status Check Collection and Matrix Expansion

**Purpose:** Turns the generated workflow jobs into the exact check-run names GitHub will report, so branch protection requires checks that actually exist.

**Location:** `lib/ghb/check_names.rb` (`GHB::CheckNames.for_job`, `name_for`, `matrix_combinations` and its helpers), called from `GHB::Application#collect_required_status_checks` and `GHB::RepositoryConfigurator#augment_required_status_checks`

**Implementation:**

1. Walks the generated jobs and the jobs of a hand-maintained `smoke.yml`, skipping test shard jobs (`TestShards.shard_job?`) because their aggregator job carries the check names; a job without a `strategy.matrix` contributes its name verbatim, unless the name holds a `${{ }}` expression
2. Normalizes the matrix: keys are symbolized, `include:` / `exclude:` rows are separated from the axes, and the whole matrix is rejected (returning `nil`) when any axis or control-row value is dynamic or non-scalar — a Hash, an Array, `nil`, an empty axis, or an expression GitHub resolves at run time
3. Expands the axes as a Cartesian product with the first axis varying slowest, matching the order GitHub creates jobs in; an include-only matrix starts from no base combination
4. Drops every combination matched by an `exclude:` row, then merges each `include:` row into the combinations it does not contradict on an axis key — rows that match nothing become their own combination. This exclude-then-include order is GitHub's documented expansion order and reversing it produces check names that never appear
5. Emits one check name per combination in GitHub's format: `${{ matrix.<key> }}` references in the name are substituted (`Setup action (${{ matrix.os }})` becomes `Setup action (ubuntu-latest)`) and nothing is appended; a name without them gets the values appended, `Job (ubuntu-latest, 3.3)`
6. A job whose names cannot be resolved statically (dynamic matrix, unknown `matrix.<key>`, any other expression) is warned about on stderr and skipped rather than guessed at, so it simply is not required — a smoke job warning also counts toward the repository settings warning summary

**Complexity:** O(product of axis lengths) per job, times the `include:`/`exclude:` row counts for the filtering passes

**Security Considerations:**

- Called from `execute` immediately after `LanguageJobBuilder`, `DockerBuildJobBuilder` and `PrBodyJobBuilder` and *before* `CodeDeployJobBuilder`, `VercelJobBuilder`, `AwsJobBuilder`, `XcodeCloudJobBuilder` and `SlackJobBuilder`, so only the variables, linter, licenses, unit-test, Docker build and PR body jobs become required checks — deploy and notification jobs are gated by `deploy_if_statement` and must never block a merge
- A wrong expansion is a merge-gate defect in both directions: a name GitHub never reports blocks every PR, and a missing name lets unverified code merge

### Repository Settings Configuration

**Purpose:** Configures GitHub repository settings including the default-branch protection ruleset.

**Location:** `lib/ghb/repository_configurator.rb` in `GHB::RepositoryConfigurator#configure`

**Implementation:**

1. Validates `GITHUB_TOKEN` environment variable is present
2. Retrieves current repository info via `GitHubAPIClient` to check visibility (public/private) and to adopt the default branch GitHub reports when it differs from the locally detected one
3. Reads the `github-build` repository ruleset, and the classic branch protection rule of the default branch (404 when absent); the ruleset is the source of truth, the classic rule is only used to carry checks and allowances over on the first run after the migration
4. Augments the checks collected from generated workflow jobs (the variables, linter, licenses, unit-test, Docker build and PR body jobs only — deploy and notification jobs are built after collection and are deliberately not required; matrix jobs already expanded into their per-combination check names by `GHB::Application#collect_required_status_checks`) with a `Vercel` check (when `GHB.vercel?` is true) and the job names of a hand-maintained `.github/workflows/smoke.yml`. CodeQL languages are logged for visibility only — CodeQL default setup runs in "smart mode" and is intentionally not made a required check
5. Discovers Xcode Cloud checks dynamically when `ci_scripts` directory exists: extracts from the existing ruleset or classic rule, or from commit statuses on the default branch for new repos; finding none is a counted warning
6. Compares existing checks with expected checks (only for existing protection). Checks that are only missing are added automatically, since that only tightens protection. When the remote list has extra checks (a renamed or removed job, or a check added by hand), it raises an error unless `--sync_required_status_checks` is set or the user confirms at the interactive prompt (offered only when stdin is a terminal). Either way, when syncing the remote check list is rebuilt from `expected_checks` while preserving `integration_id` values for existing entries (so integration-specific configurations such as Xcode Cloud checks are not clobbered)
7. Builds the ruleset targeting `~DEFAULT_BRANCH`: no deletion, no force pushes (`non_fast_forward`), required signatures, a `pull_request` rule (one approval, code-owner review, last-push approval, stale-review dismissal, conversation resolution, squash/rebase merges) and the required status checks. Bypass actors and the review dismissal restriction are kept from the current state; classic bypass allowances become `pull_request`-mode bypass actors, so they can merge a pull request without meeting the rules but cannot push to the branch directly
8. Creates or updates the `github-build` ruleset and verifies GitHub reports it `active` with every rule, raising otherwise
9. Deletes the classic branch protection rule only after that verification, so the branch is never unprotected; a failed delete is a counted warning
10. Configures repository options: enables vulnerability alerts and automated security fixes, disables wiki and projects, configures merge strategies, enables delete branch on merge, and restricts the default workflow `GITHUB_TOKEN` to read-only without the right to approve pull requests
11. Enables secret scanning features (push protection, validity checks, non-provider patterns, AI detection) for public repos; disables them for private repos (GHAS cost avoidance)
12. Enables CodeQL default setup for public repos; disables it for private repos (GHAS cost avoidance)
13. Disables Code Quality default setup for private repos (per-committer billing); public repos are left as configured. The three private-repo disable calls are best-effort: a non-2xx response is reported as a warning and counted in the final summary rather than failing the run

**Security Considerations:**

- Uses GITHUB_TOKEN for API authentication via `GitHubAPIClient`
- Validates branch protection before modification
- Preserves existing dismissal restrictions and bypass actors
- Ruleset bypass is explicit, so there is no hidden force-push allowlist to clear, unlike the classic branch protection rule
- Deletes the classic rule only after the ruleset is verified active
- Handles new repositories without existing branch protection gracefully

### Gitignore Template Detection

**Purpose:** Detects project types to generate comprehensive .gitignore files.

**Location:** `lib/ghb/gitignore_manager.rb` in `GHB::GitignoreManager#update`; rule logic in `lib/ghb/gitignore_rules.rb` in `GHB::GitignoreRules#detect_gitignore_templates` and `GHB::GitignoreRules#detect_custom_pattern_groups`

**Implementation:**

1. Loads detection rules from `config/gitignore.yaml`
2. Adds always-enabled templates (OS, IDEs)
3. For each extension detection entry, checks file extensions against one `find_files_matching` scan (with excluded paths combining config-driven directories from `languages.yaml`, submodules, the `--excluded_folders` option, and gitignored paths), specific files that indicate the technology, and package dependencies in manifest files using pure Ruby regex. The extension scan is limited to five directory levels
4. Fetches templates from gitignore.io API via HTTParty with a 30-second timeout, raising `ConfigError` on a network error or non-200 response, then validates the body with `validate_template!` before anything is written
5. Applies project-specific modifications (uncomment JetBrains patterns, comment out conflicting directory patterns like `bin/`, `lib/`, `var/`)
6. Always appends AI assistant ignore patterns (Claude Code, Claude Code skill review artifacts, Cursor, Copilot, OpenAI Codex) and credential-file patterns (`.env*`, `.envrc`, `.npmrc`, private keys, signing certificates and keystores, with `!` exceptions for committable files like `.env.example` and AWS RDS CA bundles) via `detect_custom_pattern_groups` to prevent accidental commits even if the tool isn't actively used, writing them into one sentinel-delimited section (`# BEGIN Managed patterns` / `# END Managed patterns`) whose body carries one blank-line-separated group per tool, so a tool with several ignore rules stays a single commented block
7. Preserves custom entries from existing .gitignore, dropping stray hand-added copies of the now-managed patterns so they are not emitted twice

## Risk controls

### Security Measures

**Authentication:**

- GitHub API calls use personal access tokens where cross-repository or PR-creation rights are genuinely required (`GH_BOT_PAT` for auto-approve approvals, so the bot identity satisfies the code-owner review rule, and for the hand-maintained `external-actions-bump.yml`, which pushes its bump branch and opens a PR). Each such step requests the secret explicitly — there is no blanket token rewrite at workflow-write time
- Dependency-install steps receive the ephemeral, repo-scoped run token `${{github.token}}` (`GHB::LanguageJobBuilder::DEPENDENCY_STEP_TOKEN`) rather than the org-scoped PAT, since those steps run arbitrary third-party code; unit-test steps receive no token at all. The generator spells the run token through the `github` context everywhere: it is the same value as `secrets.GITHUB_TOKEN`, but the `github` context is available in places the `secrets` context is not — inside a composite action above all, which is what every `cloud-officer/ci-actions` step is
- Repository configuration uses `GITHUB_TOKEN` from the runtime environment
- SSH keys used for repository checkout (`SSH_KEY` secret)
- AWS steps authenticate through the `:aws` secret bundle: the GitHub OIDC role named by the `AWS_ROLE_TO_ASSUME` variable when it is set, otherwise the `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` secrets. `GHB::Workflow#adopt_aws_role` grants `id-token: write` only to the jobs that carry such a step

**Authorization:**

- Repository settings only modifiable with appropriate token permissions
- The branch protection ruleset enforces code review requirements, including code-owner reviews
- Required status checks prevent merging broken code

**Input Validation:**

- Command-line arguments validated via optparse
- YAML configuration parsed with safe_load (no arbitrary code execution)
- Submodule paths read from `.gitmodules` are confined to the repository (`GHB::LinterJobBuilder#relative_in_repo?` / `inside_repo?`) before they are scanned or symlinked
- Exclusion entries are regexp-escaped and matched as whole path segments (`GHB::FileScanner#excluded_paths_pattern`)
- The gitignore.io response is validated by `GHB::GitignoreRules#validate_template!` before `.gitignore` is touched
- An existing workflow file must parse to a mapping of job and step mappings with valid `permissions:` values (`GHB::Workflow#read`)
- Upstream release tags are checked by `is_valid_version` in `bump-actions/bump-actions.sh` before they are written to `config/actions.yaml`

**Secrets Management:**

- Secrets referenced via GitHub Actions secret syntax
- No secrets stored in generated files
- Token permissions scoped appropriately in workflow files
- The generator emits no long-lived organization PAT at all: `GHB::DependabotManager#save` deletes the retired cron dependency workflow, which wrote `secrets.GH_PAT` into `~/.gitconfig` before running package-manager updates in the same job, and `GHB::Workflow#write` rewrites every surviving `GHB::RETIRED_SECRETS` reference to `${{github.token}}`, so a workflow generated before the retirement stops carrying the PAT on its next regeneration
- `GHB::Options::EPHEMERAL_FLAGS` keeps one-shot flags out of the argument comment persisted in the generated workflow header
- Regeneration strips the previously injected `${{secrets.GH_PAT}}` from unit-test step environments via `GHB::LanguageJobBuilder.drop_injected_pat`, so repos whose `build.yml` predates the fix stop carrying the PAT once rebuilt

### Error Handling

- `GHB::ConfigError` raised for configuration validation failures (missing or malformed YAML, an external action absent from `config/actions.yaml`, an unknown command-line option or invalid option value, a malformed existing workflow, a missing `GITHUB_TOKEN`, or a gitignore.io fetch that failed or returned a rejected body)
- `GHB::GitHubAPIError` raised by `GHB::GitHubAPIClient` for unexpected REST response codes, carrying the method, URL, status, and a truncated response body for diagnosis
- `GHB::RepositorySettingsError` raised by `GHB::RepositoryConfigurator` when repository settings could not be applied (required-status-check mismatch, or a ruleset GitHub did not apply as requested)
- All three are rescued by the top-level `StandardError` handler in `bin/github-build.rb`, which also prints the `cause` chain, with backtrace output DEBUG-only via `ENV['DEBUG']`
- Exit codes via `GHB::Status` indicate success (0) or error (1)
- Transient API failures (5xx, rate limiting, connection timeouts/resets) are retried by `GHB::GitHubAPIClient` before surfacing
- File operations in `GHB::FileScanner` rescue `Errno::ENOENT` and `Errno::EACCES` for graceful degradation; `file_shebang_matches?` also rescues `ArgumentError` so a binary first line that is not valid UTF-8 is treated as "no shebang" instead of aborting the scan
- `GHB::FileScanner#gitignored_paths` returns an empty set when git is unavailable or the cwd is not a repository, leaving scanning unfiltered rather than failing

### Logging and Monitoring

- Progress output to stdout during execution
- Warnings for version mismatches highlighted with color
- Errors include context for debugging
- Generated workflow files include argument comment for reproducibility

### Failure Modes

| Failure Mode                | Impact                      | Mitigation                                         |
|-----------------------------|-----------------------------|----------------------------------------------------|
| GitHub API unavailable      | Cannot configure repository | Exit with error, manual configuration possible     |
| Invalid configuration YAML  | Application crash           | Validate YAML structure, use safe_load             |
| Missing linter config files | Linter step may fail        | Copy default configs, symlink to scripts submodule |
| File permission errors      | Cannot write output         | Check permissions, exit with error                 |
| Network timeout             | API calls fail              | Bounded open/read timeouts, up to 3 retries        |
| gitignore.io fetch fails    | `.gitignore` not updated    | ConfigError before any write, file left untouched  |
| GitHub API rate limiting    | API calls rejected          | Retry honoring Retry-After / X-RateLimit-Reset     |
| Version mismatch detected   | Warning or error            | Configurable strict mode for version checking      |
| Extra required status check | Protection update fails     | Error unless `--sync_required_status_checks`       |
| git unavailable in cwd      | Ignored files scanned       | Scanning proceeds unfiltered instead of failing    |
