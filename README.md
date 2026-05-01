# hermes-agent-virtual-machine

## Current Layout

The current active repo layout is intentionally small:

- `configs/` stores application configs grouped by OS scope.
- `libs/shared/` stores shell helpers shared by macOS and Linux scripts.
- `scripts/` stores runnable scripts grouped by OS scope and application.
- `tests/shared/` stores shared shell tests grouped by application.
- `logs/` is reserved for runtime output and is gitignored.

Path conventions follow:

- `scripts/<os>/<app>/...`
- `configs/<os>/<app>/...`
- `tests/shared/<app>/...`

OS scope tokens mean:

- `shared` works on both macOS and Linux.
- `macos` works only on macOS.
- `linux` works only on Linux.

The current active application family is `multipass`.

All external runtime values must live under `configs/`.
Missing required runtime config files are hard failures.
Test fixtures may remain inline in tests.

## Active Files

The current active implementation surface is:

- `configs/shared/multipass/multipass-shared.conf`
- `libs/shared/shared/common.sh`
- `scripts/shared/multipass/hermes-agent-vm-create`
- `scripts/shared/multipass/hermes-agent-vm-install`
- `scripts/shared/multipass/hermes-agent-vm-bootstrap`
- `scripts/shared/multipass/hermes-agent-vm-run`
- `scripts/shared/multipass/hermes-agent-vm-shell`
- `tests/shared/multipass/test-hermes-agent-vm-create.sh`
- `tests/shared/multipass/test-hermes-agent-vm-install.sh`
- `tests/shared/multipass/test-hermes-agent-vm-bootstrap.sh`
- `tests/shared/multipass/test-hermes-agent-vm-run.sh`
- `tests/shared/multipass/test-hermes-agent-vm-shell.sh`
- `AGENTS.md`
- `README.md`

These files are the current source of truth for the repo contract.

## Shared Config

`configs/shared/multipass/multipass-shared.conf` is the required shared app config
for the current Multipass workflows.

It currently owns:

- pinned Hermes semver and release tag
- pinned Ubuntu release
- default CPU, memory, and disk sizing
- shared workspace base directory
- shared mount subdirectory and guest mount path
- VM username and home path
- Hermes home path
- Hermes repo checkout path
- Hermes sessions state path
- dashboard base port and workspace dashboard offsets
- apt prerequisite packages
- optional Brew-managed packages
- upstream install URLs for Hermes and Homebrew
- best-effort upstream release-check URLs and timeouts

The current pinned values are:

| Key | Value |
|---|---|
| `HERMES_AGENT_VERSION` | `0.11.0` |
| `HERMES_AGENT_RELEASE_TAG` | `v2026.4.23` |
| `UBUNTU_RELEASE` | `24.04` |
| `VM_CPUS` | `1` |
| `VM_MEMORY` | `1G` |
| `VM_DISK` | `5G` |
<!-- | `VM_MOUNT_SUBDIR` | `hermes-agent-home` | -->
<!-- | `VM_GUEST_MOUNT_PATH` | `/home/ubuntu/.hermes` | -->
| `VM_DOCUMENTS_MOUNT_SUBDIR` | `hermes-agent-documents` |
| `VM_DOCUMENTS_GUEST_MOUNT_PATH` | `/home/ubuntu/documents` |
| `HERMES_REPO_DIR` | `/home/ubuntu/hermes-agent` |
| `VM_EXEC_READY_MAX_ATTEMPTS` | `12` |
| `VM_EXEC_READY_SLEEP_SECONDS` | `5` |
| `VM_APT_PREREQUISITES` | `git curl ca-certificates` |
| `VM_BREW_PACKAGES` | `nushell` |
| `HERMES_DASHBOARD_PORT` | `9119` |
| `VM_WORKSPACE_DASHBOARD_OFFSETS` | `ezirius:10000 nala:20000` |

## `scripts/shared/multipass/hermes-agent-vm-create`

This script creates a new Hermes agent virtual machine only.

Usage:

```text
Usage: hermes-agent-vm-create [workspace]
```

Supported forms:

- `hermes-agent-vm-create`
- `hermes-agent-vm-create <workspace>`
- `hermes-agent-vm-create --help`

Rejected forms:

- `hermes-agent-vm-create -h`
- unknown flags
- more than one positional argument

Invalid usage fails with:

```text
ERROR: hermes-agent-vm-create takes either no arguments, one workspace argument, or --help.
```

Behavior:

1. Detects the repo root from the script location.
2. Requires `configs/shared/multipass/multipass-shared.conf`.
3. Fails clearly if the config file is missing.
4. Fails clearly if a required config value is missing or empty.
5. Reads workspaces from the immediate child directories under `VM_BASE_DIR`.
6. Validates a passed workspace strictly against those immediate child names.
7. Checks the latest Ubuntu LTS release best-effort and warns when the pinned release is stale.
8. Continues even when the Ubuntu LTS lookup fails or cannot be parsed.
9. Prompts for interactive selection when no workspace argument is provided.
<!-- 10. Creates `<workspace>/hermes-agent-home` if it is missing. -->
11. Creates `<workspace>/hermes-agent-documents` if it is missing.
12. Builds the instance name from the pinned Hermes semver, South Africa date,
    South Africa time, and workspace.
13. Runs `multipass launch` with the pinned Ubuntu release, CPU, memory, and disk.
14. Stops the new VM before attaching the workspace mounts.
<!-- 15. Attaches the Hermes persistence and documents paths with explicit native Multipass mounts. -->
15. Attaches the documents path with an explicit native Multipass mount.
16. Starts the VM again after the native mounts are in place.

The current VM naming format is:

```text
hermes-agent-<normalized-semver>-<YYYYMMDD>-<HHMMSS>-<workspace>
```

Example:

```text
hermes-agent-0-11-0-20260428-181134-ezirius
```

The current create workflow mounts these host paths into the VM:

| Host path | VM path | Purpose |
|---|---|---|
<!-- | `<workspace>/hermes-agent-home` | `/home/ubuntu/.hermes` | Hermes home mount | -->
| `<workspace>/hermes-agent-documents` | `/home/ubuntu/documents` | documents mount |

## `scripts/shared/multipass/hermes-agent-vm-install`

This script installs configured software into an existing Hermes agent virtual
machine by delegating to the pinned upstream Hermes installer release.

Usage:

```text
Usage: hermes-agent-vm-install [vm-name]
```

Supported forms:

- `hermes-agent-vm-install`
- `hermes-agent-vm-install <full-vm-name>`
- `hermes-agent-vm-install --help`

Rejected forms:

- `hermes-agent-vm-install -h`
- unknown flags
- more than one positional argument

Invalid usage fails with:

```text
ERROR: hermes-agent-vm-install takes either no arguments, one virtual machine name argument, or --help.
```

Behavior:

1. Detects the repo root from the script location.
2. Requires `configs/shared/multipass/multipass-shared.conf`.
3. Accepts either an explicit full VM name or no VM name.
4. When no VM name is passed, lists only matching Hermes agent virtual machines.
5. Groups the list by workspace in alphabetical order and sorts newest to oldest within each workspace.
6. Uses one global numeric selection map and shows `|`-separated state labels.
7. Checks the latest Hermes Agent release best-effort and warns when the pinned version is stale.
8. Continues even when the Hermes release lookup fails or cannot be parsed.
9. Starts a selected stopped or suspended VM automatically.
<!-- 10. Validates that the selected VM uses the Hermes persistence mount target from config. -->
10. The previous Hermes persistence mount-target validation is intentionally disabled for now.
11. Waits for `multipass exec` readiness with bounded retries and prints each attempt.
12. Prints a success line when the selected VM becomes exec-ready.
13. Ensures `/home/ubuntu/.hermes` exists as a directory inside the VM.
14. Uses `/home/ubuntu/.hermes` as the Hermes home path.
15. Rejects any `HERMES_REPO_DIR` that equals or lives under `HERMES_HOME_DIR`.
16. Checks each configured apt prerequisite individually and installs only missing packages whose dpkg status is not `install ok installed`.
17. Installs Homebrew only when `VM_BREW_PACKAGES` is non-empty and Brew is missing.
18. Checks each configured Brew package individually and installs only missing packages.
19. Installs Hermes Agent only when `command -v hermes` and `hermes --help` do not both succeed, using the configured installer URL, matching branch, Hermes home, and explicit repo checkout path.
20. Requires `main` mode to set `HERMES_INSTALL_URL`, `HERMES_AGENT_VERSION`, and `HERMES_AGENT_RELEASE_TAG` all to `main`, and otherwise requires the tagged installer URL to match `HERMES_AGENT_RELEASE_TAG`.
21. Removes any existing Hermes gateway user service, installs the Hermes gateway system service, and ensures the system service is running.
22. Verifies that Hermes dashboard support is available after the install completes and fails clearly if the installed environment lacks the required dashboard dependencies.
23. Delegates to the upstream Hermes installer as-is.

## `scripts/shared/multipass/hermes-agent-vm-run`

This script ensures one installed Hermes agent virtual machine is ready for interactive use.

Usage:

```text
Usage: hermes-agent-vm-run [vm-name]
```

Supported forms:

- `hermes-agent-vm-run`
- `hermes-agent-vm-run <full-vm-name>`
- `hermes-agent-vm-run --help`

Behavior:

1. Detects the repo root from the script location.
2. Requires `configs/shared/multipass/multipass-shared.conf`.
3. Accepts either an explicit full VM name or no VM name.
4. When no VM name is passed, lists only matching Hermes agent virtual machines.
5. Groups the list by workspace in alphabetical order and sorts newest to oldest within each workspace.
6. Starts a selected stopped or suspended VM automatically.
7. Waits for `multipass exec` readiness with bounded retries.
<!-- 8. Validates that the selected VM uses the configured Hermes mount target. -->
8. The previous Hermes mount-target validation is intentionally disabled for now.
9. Checks the gateway with `hermes gateway status --system`, parses the real gateway state from the status output, and starts it when needed.
10. Derives the dashboard port from the official base port `9119` plus the configured workspace offset.
11. Uses port `19119` for `ezirius` and `29119` for `nala`.
12. Starts the Hermes gateway system service only when it is installed but stopped, and fails clearly when the VM still has only the user service or no system service.
13. Verifies that Hermes dashboard support is available before attempting to start the dashboard.
14. Treats the dashboard as running only when the Hermes dashboard HTTP status endpoint responds on the derived port.
15. Tracks the background dashboard process with a PID file and waits for an already-starting dashboard before deciding to restart it.
16. Fails with the real dashboard startup error when the dashboard process exits or the HTTP status endpoint never becomes ready.
17. Prints the dashboard URL and opens it in the default browser on every successful run once the dashboard is healthy.
18. Opens a fresh Hermes TUI session on the VM every time the workflow runs.

## `scripts/shared/multipass/hermes-agent-vm-shell`

This script opens Nushell or runs one explicit command inside one Hermes agent virtual machine.

Usage:

```text
Usage: hermes-agent-vm-shell [vm-name] [command] [args...]
```

Supported forms:

- `hermes-agent-vm-shell`
- `hermes-agent-vm-shell <full-vm-name>`
- `hermes-agent-vm-shell <full-vm-name> <command> [args...]`
- `hermes-agent-vm-shell <command> [args...]` when the first argument is not a valid VM name
- `hermes-agent-vm-shell --help`

Behavior:

1. Detects the repo root from the script location.
2. Requires `configs/shared/multipass/multipass-shared.conf`.
3. Accepts either no arguments, a VM name, or a command with optional arguments.
4. Treats the first argument as the VM name only when it matches a known Hermes agent virtual machine.
5. When the first argument is not a valid VM name, treats it as the command and prompts for VM selection.
6. Groups the list by workspace in alphabetical order and sorts newest to oldest within each workspace.
7. Starts a selected stopped or suspended VM automatically.
8. Waits for `multipass exec` readiness with bounded retries.
<!-- 9. Validates that the selected VM uses the configured Hermes mount target. -->
9. The previous Hermes mount-target validation is intentionally disabled for now.
10. Opens `nu` interactively when no command is provided, falling back to Brew shellenv when Nushell is installed but not already on `PATH`.
11. Runs one explicit command plus all remaining arguments inside the selected VM when a command is provided.

Selection output shape:

```text
Available Hermes agent virtual machines

ezirius
1. hermes-agent-0-11-0-20260428-181134-ezirius | Running
2. hermes-agent-0-11-0-20260427-221500-ezirius | Stopped

nala
3. hermes-agent-0-11-0-20260426-101010-nala | Suspended

Select a virtual machine, or q to quit: 
```

## Shared Helpers

`libs/shared/shared/common.sh` owns only generic helpers such as:

- color and error output
- help output helper
- repo-root resolution from a script path
- required config loading and validation helpers
- OS, host, and username detection
- normalized token generation
- South Africa date and time helpers

Workflow-specific Multipass logic stays in `scripts/shared/multipass/`.

## Tests

The active workflows are covered by:

- `tests/shared/multipass/test-hermes-agent-vm-create.sh`
- `tests/shared/multipass/test-hermes-agent-vm-install.sh`
- `tests/shared/multipass/test-hermes-agent-vm-bootstrap.sh`
- `tests/shared/multipass/test-hermes-agent-vm-run.sh`
- `tests/shared/multipass/test-hermes-agent-vm-shell.sh`

Run them with:

```bash
bash tests/shared/multipass/test-hermes-agent-vm-create.sh
bash tests/shared/multipass/test-hermes-agent-vm-install.sh
bash tests/shared/multipass/test-hermes-agent-vm-bootstrap.sh
bash tests/shared/multipass/test-hermes-agent-vm-run.sh
bash tests/shared/multipass/test-hermes-agent-vm-shell.sh
```

All active tests are fake-repo characterization tests with stubbed system commands.
