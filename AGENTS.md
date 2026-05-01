# AGENTS

## Standing Reminders

- Always use British English.
- Always use the metric system.
- If imperial units are the standard for a measurement type, use metric first and imperial in parentheses.
- Always be concise.
- Always present responses in a very clear and easy to read format.
- Use tables where appropriate.
- Always keep all code as simple as possible.
- Keep external values in config files for all scripts and shared libraries.
- Do not make scripts or shared libraries declarative with embedded external values.
- Test files are the exception and may keep test-specific values inline.
- Always keep all scripts, code, libraries, tests, and configs well documented.

## Purpose

This repository manages Hermes agent virtual machines through a small shared
shell workflow.

The current active focus is Multipass VM creation and in-VM installation for
pinned Hermes agent and Ubuntu releases.

## Current Active Layout

- `configs/` stores application configs grouped by OS scope.
- `libs/shared/` stores shell helpers shared by macOS and Linux scripts.
- `scripts/` stores runnable scripts grouped by OS scope and application.
- `tests/shared/` stores shared shell tests grouped by application.
- `logs/` stores runtime activity logs and is gitignored.

### Active Files

The current active implementation surface is:

- `configs/shared/multipass/multipass-shared.conf`
- `libs/shared/shared/common.sh`
- `scripts/shared/multipass/hermes-agent-vm-bootstrap`
- `scripts/shared/multipass/hermes-agent-vm-create`
- `scripts/shared/multipass/hermes-agent-vm-install`
- `scripts/shared/multipass/hermes-agent-vm-run`
- `scripts/shared/multipass/hermes-agent-vm-shell`
- `tests/shared/multipass/test-hermes-agent-vm-bootstrap.sh`
- `tests/shared/multipass/test-hermes-agent-vm-create.sh`
- `tests/shared/multipass/test-hermes-agent-vm-install.sh`
- `tests/shared/multipass/test-hermes-agent-vm-run.sh`
- `tests/shared/multipass/test-hermes-agent-vm-shell.sh`

Keep rules, documentation, and behavior aligned with these files.

## Naming Rules

### OS Scope

- `shared` means the workflow applies to both macOS and Linux.
- `macos` means the workflow applies only to macOS.
- `linux` means the workflow applies only to Linux.

### Paths

Scripts follow:

```text
scripts/<os>/<application>/...
```

Configs follow:

```text
configs/<os>/<application>/...
```

Tests follow:

```text
tests/shared/<application>/...
```

The current active application family is `multipass`.

## Current Workflow Behavior

### `scripts/shared/multipass/hermes-agent-vm-create`

This script currently:

1. detects repo root from the script path
2. requires `configs/shared/multipass/multipass-shared.conf`
3. fails clearly when the shared config file is missing
4. fails clearly when a required config value is missing or empty
5. reads workspaces from the immediate child directories under `VM_BASE_DIR`
6. accepts either no arguments, one workspace argument, or `--help`
7. rejects `-h`, unknown flags, and extra positional arguments
8. validates a passed workspace against the discovered immediate child names
9. checks the latest Ubuntu LTS release best-effort and warns when the pinned release is stale
10. prompts for workspace selection when no workspace argument is provided
11. re-prompts after invalid interactive selection
12. exits cleanly when the user selects `q`
13. exits cleanly on EOF with a warning
<!-- 14. creates `<workspace>/<VM_MOUNT_SUBDIR>` when it is missing -->
15. creates `<workspace>/<VM_DOCUMENTS_MOUNT_SUBDIR>` when it is missing
16. names the instance as `hermes-agent-<normalized-semver>-<date>-<time>-<workspace>`
17. launches Multipass with the pinned Ubuntu release, CPU, memory, and disk
18. stops the new VM before attaching the workspace mounts
<!-- 19. attaches both configured workspace mount paths with explicit native Multipass mounts -->
19. attaches the configured workspace documents mount path with an explicit native Multipass mount
20. starts the VM again after the native mounts are in place

### `scripts/shared/multipass/hermes-agent-vm-install`

This script currently:

1. detects repo root from the script path
2. requires `configs/shared/multipass/multipass-shared.conf`
3. accepts either no arguments, one full VM name argument, or `--help`
4. rejects `-h`, unknown flags, and extra positional arguments
5. discovers only Hermes agent virtual machines from `multipass list --format csv`
6. groups discovered VMs by workspace suffix in the VM name in workspace alphabetical order
7. sorts virtual machines newest to oldest within each workspace
8. shows global numeric selection with `|`-separated state labels
9. checks the latest Hermes Agent release best-effort and warns when the pinned version is stale
10. starts a selected stopped or suspended VM automatically
<!-- 11. validates that the selected VM mount target matches `VM_GUEST_MOUNT_PATH` -->
11. the previous VM mount-target validation is intentionally disabled for now
12. ensures `~/.hermes` exists as a directory inside the VM
13. uses the mounted `~/.hermes` path directly as the Hermes home
14. waits for exec readiness with bounded retries and per-attempt output
15. checks each configured apt prerequisite individually and installs only missing packages whose dpkg status is not `install ok installed`
16. installs Homebrew only when Brew packages are configured and Brew is missing
17. checks each configured Brew package individually and installs only missing packages
18. validates that `HERMES_INSTALL_URL`, `HERMES_AGENT_VERSION`, and `HERMES_AGENT_RELEASE_TAG` describe the same target, with `main` allowed only when all three values are explicitly in main mode
19. passes `HERMES_HOME_DIR` as Hermes home state and `HERMES_REPO_DIR` as the cloned checkout path, rejecting any checkout path under `HERMES_HOME_DIR`
20. removes any existing Hermes gateway user service, installs the Hermes gateway system service, and ensures the system service is running
21. installs Hermes Agent only when `command -v hermes` and `hermes --help` do not both succeed, using the configured installer URL and matching branch for the cloned checkout
22. verifies that Hermes dashboard support is available after the install completes and fails clearly if the installed environment lacks the required dashboard dependencies
23. delegates to the upstream Hermes installer as-is

### `scripts/shared/multipass/hermes-agent-vm-bootstrap`

This script currently:

1. detects repo root from the script path
2. requires `configs/shared/multipass/multipass-shared.conf`
3. accepts either no arguments, one workspace argument, or `--help`
4. rejects `-h`, unknown flags, and extra positional arguments
5. discovers workspaces from the immediate child directories under `VM_BASE_DIR`
6. validates a passed workspace against the discovered immediate child names
7. prompts for workspace selection when no workspace argument is provided
8. re-prompts after invalid interactive selection
9. exits cleanly when the user selects `q`
10. exits cleanly on EOF with a warning
11. runs the create workflow for the selected workspace
12. resolves the newest Hermes agent virtual machine for that workspace
13. runs the install workflow against the resolved virtual machine
14. runs the run workflow against the same resolved virtual machine

### `scripts/shared/multipass/hermes-agent-vm-run`

This script currently:

1. detects repo root from the script path
2. requires `configs/shared/multipass/multipass-shared.conf`
3. accepts either no arguments, one full VM name argument, or `--help`
4. rejects `-h`, unknown flags, and extra positional arguments
5. discovers only Hermes agent virtual machines from `multipass list --format csv`
6. groups discovered VMs by workspace suffix in the VM name in workspace alphabetical order
7. shows global numeric selection with `|`-separated state labels
8. starts a selected stopped or suspended VM automatically
9. waits for exec readiness with bounded retries and per-attempt output
<!-- 10. validates that the selected VM mount target matches `VM_GUEST_MOUNT_PATH` -->
10. the previous VM mount-target validation is intentionally disabled for now
11. checks the Hermes gateway system service with `hermes gateway status --system` and parses the real gateway state from the status output
12. starts the Hermes gateway system service only when it is installed but stopped, and fails clearly when the VM still has only the user service or no system service
13. derives the dashboard port from the base port plus the configured workspace offset
14. verifies that Hermes dashboard support is available before attempting to start the dashboard
15. treats the dashboard as running only when the Hermes dashboard HTTP status endpoint responds on the derived port
16. tracks the background dashboard process with a PID file and waits for an already-starting dashboard before deciding to restart it
17. fails with the real dashboard startup error when the dashboard process exits or the HTTP status endpoint never becomes ready
18. prints the dashboard URL and opens it in the default browser on every successful run once the dashboard is healthy
19. opens a fresh Hermes TUI session on the VM every time the workflow runs

### `scripts/shared/multipass/hermes-agent-vm-shell`

This script currently:

1. detects repo root from the script path
2. requires `configs/shared/multipass/multipass-shared.conf`
3. accepts either no arguments, a full VM name argument, or a command with optional arguments
4. treats the first argument as the VM name only when it matches a known Hermes agent virtual machine
5. treats an invalid first VM argument as the command and then prompts for VM selection
6. groups discovered VMs by workspace suffix in the VM name in workspace alphabetical order
7. sorts virtual machines newest to oldest within each workspace
8. starts a selected stopped or suspended VM automatically
9. waits for exec readiness with bounded retries and per-attempt output
<!-- 10. validates that the selected VM mount target matches `VM_GUEST_MOUNT_PATH` -->
10. the previous VM mount-target validation is intentionally disabled for now
11. opens `nu` when no command is provided, falling back to Brew shellenv when Nushell is installed but not already on `PATH`
12. runs one explicit command plus all remaining arguments inside the selected VM when a command is provided

## Shared Config Rules

`configs/shared/multipass/multipass-shared.conf` is the current shared app
config for Multipass workflows.

It is the right place for:

- pinned Hermes agent semver and release tag
- pinned Ubuntu release
- default CPU, memory, and disk sizing
- shared workspace base directory
- shared mount subdirectory and guest mount path
- VM username and home path
-- Hermes home-state and repo-checkout paths
- dashboard base port and workspace dashboard offsets
- apt prerequisite packages
- optional Brew-managed packages
- upstream install URLs
- best-effort upstream release-check URLs and timeouts

It must be treated as required by active Multipass scripts.

Do not embed fallback defaults in scripts when the config is missing.

## Shared Code Rules

- Put reusable shell helpers in `libs/shared/`.
- Keep script-specific orchestration in `scripts/<os>/<application>/`.
- If code is shared by both macOS and Linux, prefer `libs/shared/shared/common.sh`
  first unless there is already a better-focused shared file.
- Do not move Multipass-specific business rules into
  `libs/shared/shared/common.sh` unless they are clearly reused.

## Output Rules

Use:

- green for success and active selections
- amber for warnings and skips
- red for errors

Keep non-interactive output plain text.

For interactive selection prompts, keep the contract simple:

- numbered flat list
- inline prompt ending with `: `
- `ERROR: Invalid selection.` on invalid input
- `WARNING: No selection received. Exiting.` on EOF

## Implementation Rules

- Prefer the smallest practical change.
- Always use superpowers and TDD for all tasks.
- Use TDD for behavioral changes and refactors that can affect behavior.
- Treat all installation workflows as idempotent. If software, package-manager state, or installed files already exist and are valid, do not reinstall or recreate them. This applies to Brew itself, Brew-managed packages and files, Hermes Agent, and all other install-managed software or artefacts.
- Keep shell code compatible with the current macOS Bash environment.
- Prefer simple portable shell patterns over newer Bash-only features when a
  compatible alternative exists.
- Shared entrypoint scripts should accept only the documented arguments.
- Any unsupported argument pattern should fail clearly and direct the user to
  `--help`.

## Testing Rules

- Update or add tests before changing behavior.
- Keep `tests/shared/multipass/test-hermes-agent-vm-bootstrap.sh` green.
- Keep `tests/shared/multipass/test-hermes-agent-vm-create.sh` green.
- Keep `tests/shared/multipass/test-hermes-agent-vm-install.sh` green.
- Keep `tests/shared/multipass/test-hermes-agent-vm-run.sh` green.
- Keep `tests/shared/multipass/test-hermes-agent-vm-shell.sh` green.
- Prefer fake repo tests with stubbed system commands for shared script behavior.
- Cover interactive selection behavior, invalid input retries, EOF handling, and
  final command construction.
- Run shell syntax checks on changed scripts and libraries.

## Documentation Rules

- Every active script, config, shared library, test file, and doc must be well documented.
- Add short header comments to active scripts and config files when the contract
  is not obvious from the filename alone.
- Add a short header comment to each active test file describing covered
  behaviors and the isolation approach when it is not obvious from the filename.
- Keep active docs precise and aligned with the current file layout and behavior.
