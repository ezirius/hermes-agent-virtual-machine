#!/usr/bin/env bash
# Shared characterization test for the active Hermes agent VM run workflow.
#
# This test covers:
# - help output and argument validation
# - VM selection by direct argument or interactive selector
# - stopped VM auto-start and exec readiness checks
# - gateway start when missing
# - dashboard start on the derived workspace port when missing
# - host default browser open only when dashboard was started by the script
# - opening the Hermes CLI on the VM every time the run workflow completes
# - documentation headers for the active run script and test file
#
# It uses a temporary fake repo plus stubbed system commands so behaviour can be
# verified without mutating the real machine.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
SCRIPT_SOURCE="$ROOT/scripts/shared/multipass/hermes-agent-run"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

assert_contains() {
  local file_path="$1"
  local expected="$2"
  local message="$3"

  if ! grep -Fq -- "$expected" "$file_path"; then
    printf 'Expected to find: %s\n' "$expected" >&2
    fail "$message"
  fi
}

assert_not_contains() {
  local file_path="$1"
  local unexpected="$2"
  local message="$3"

  if grep -Fq -- "$unexpected" "$file_path"; then
    printf 'Did not expect to find: %s\n' "$unexpected" >&2
    fail "$message"
  fi
}

assert_starts_with_comment() {
  local file_path="$1"
  local message="$2"
  local first_non_shebang

  first_non_shebang="$(grep -v '^#!' "$file_path" | grep -v '^[[:space:]]*$' | sed -n '1p')"
  case "$first_non_shebang" in
    \#*|\\#*) return 0 ;;
  esac
  fail "$message"
}

make_fake_repo() {
  local temp_dir="$1"

  mkdir -p \
    "$temp_dir/scripts/shared/multipass" \
    "$temp_dir/configs/shared/multipass" \
    "$temp_dir/libs/shared/shared" \
    "$temp_dir/fake-bin"
  cp "$SCRIPT_SOURCE" "$temp_dir/scripts/shared/multipass/hermes-agent-run"
  cp "$ROOT/libs/shared/shared/common.sh" "$temp_dir/libs/shared/shared/common.sh"
  chmod +x "$temp_dir/scripts/shared/multipass/hermes-agent-run"
}

write_command_stub() {
  local path="$1"
  local body="$2"

  printf '%s\n' "$body" > "$path"
  chmod +x "$path"
}

setup_common_stubs() {
  local temp_dir="$1"
  local fake_bin="$temp_dir/fake-bin"

  write_command_stub "$fake_bin/uname" '#!/usr/bin/env bash
printf "%s\n" "${TEST_UNAME:-Darwin}"'

  write_command_stub "$fake_bin/open" '#!/usr/bin/env bash
printf "%s\n" "$*" >> "${TEST_BROWSER_LOG:?}"'

  write_command_stub "$fake_bin/xdg-open" '#!/usr/bin/env bash
printf "%s\n" "$*" >> "${TEST_BROWSER_LOG:?}"'

  cat > "$fake_bin/multipass" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

STATE_DIR="${TEST_STATE_DIR:?}"

log_call() {
  printf "%s\n" "$*" >> "$STATE_DIR/multipass.log"
}

record_vm_state() {
  local vm_name="$1"
  local vm_state="$2"
  printf '%s\n' "$vm_state" > "$STATE_DIR/vm-state-$vm_name"
}

current_vm_state() {
  local vm_name="$1"
  if [[ -f "$STATE_DIR/vm-state-$vm_name" ]]; then
    cat "$STATE_DIR/vm-state-$vm_name"
  else
    printf 'Running\n'
  fi
}

current_vm_ip() {
  local vm_name="$1"
  if [[ -f "$STATE_DIR/vm-ip-$vm_name" ]]; then
    cat "$STATE_DIR/vm-ip-$vm_name"
  else
    printf '192.0.2.10\n'
  fi
}

case "$1" in
  list)
    log_call "$*"
    printf 'Name,State,IPv4,Image\n'
    while IFS='|' read -r vm_name vm_state vm_ip; do
      printf '%s,%s,%s,Ubuntu 24.04 LTS\n' "$vm_name" "$vm_state" "$vm_ip"
    done < "$STATE_DIR/multipass-list.txt"
    ;;
  start)
    log_call "$*"
    record_vm_state "$2" Running
    ;;
  info)
    log_call "$*"
    vm_name="$2"
    printf 'Name:           %s\n' "$vm_name"
    printf 'Mounts:         /host/%s/hermes-agent-home => /home/ubuntu/.hermes-agent-home\n' "$vm_name"
    ;;
  exec)
    vm_name="$2"
    shift 3
    if [[ "$1" == 'true' ]]; then
      log_call "exec $vm_name -- true"
      if [[ -f "$STATE_DIR/exec-ready-$vm_name" ]]; then
        exit 0
      fi
      exit 1
    fi

    command_text="$3"
    log_call "exec $vm_name -- bash -lc $command_text"
    case "$command_text" in
      '# check_gateway_status'*)
        [[ -f "$STATE_DIR/gateway-running-$vm_name" ]]
        ;;
      '# start_gateway_service'*)
        : > "$STATE_DIR/gateway-running-$vm_name"
        printf 'start-gateway-service\n' >> "$STATE_DIR/actions.log"
        ;;
      '# check_dashboard_port'*)
        [[ -f "$STATE_DIR/dashboard-running-$vm_name" ]]
        ;;
      '# start_dashboard'*)
        : > "$STATE_DIR/dashboard-running-$vm_name"
        printf 'start-dashboard %s\n' "$command_text" >> "$STATE_DIR/actions.log"
        ;;
      '# open_hermes_cli'*)
        printf 'open-hermes-cli\n' >> "$STATE_DIR/actions.log"
        ;;
      *)
        exit 1
        ;;
    esac
    ;;
  *)
    exit 1
    ;;
esac
EOF
  chmod +x "$fake_bin/multipass"
}

write_shared_config() {
  local temp_dir="$1"
  local base_dir="$2"

  cat > "$temp_dir/configs/shared/multipass/multipass-shared.conf" <<EOF
HERMES_AGENT_VERSION=0.11.0
HERMES_AGENT_RELEASE_TAG=v2026.4.23
HERMES_INSTALL_URL=https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh
HERMES_RELEASE_API_URL=https://api.github.com/repos/NousResearch/hermes-agent/releases/latest
HERMES_RELEASE_CONNECT_TIMEOUT_SECONDS=5
HERMES_RELEASE_MAX_TIMEOUT_SECONDS=10
HOMEBREW_INSTALL_URL=https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh
UBUNTU_RELEASE=24.04
UBUNTU_LTS_RELEASE_API_URL=https://changelogs.ubuntu.com/meta-release-lts
UBUNTU_LTS_RELEASE_CONNECT_TIMEOUT_SECONDS=5
UBUNTU_LTS_RELEASE_MAX_TIMEOUT_SECONDS=10
VM_CPUS=2
VM_MEMORY=1.5GiB
VM_DISK=12.5GiB
VM_BASE_DIR=$base_dir
VM_MOUNT_SUBDIR=hermes-agent-home
VM_GUEST_MOUNT_PATH=/home/ubuntu/.hermes-agent-home
VM_DOCUMENTS_MOUNT_SUBDIR=hermes-agent-documents
VM_DOCUMENTS_GUEST_MOUNT_PATH=/home/ubuntu/documents
VM_USERNAME=ubuntu
VM_HOME_DIR=/home/ubuntu
HERMES_HOME_DIR=/home/ubuntu/.hermes
HERMES_PERSIST_ROOT=/home/ubuntu/.hermes-agent-home/.hermes
HERMES_PERSIST_FILES='.env config.yaml SOUL.md AGENTS.md auth.json'
HERMES_PERSIST_DIRS='cron sessions logs pairing hooks image_cache audio_cache memories skills whatsapp'
VM_EXEC_READY_MAX_ATTEMPTS=3
VM_EXEC_READY_SLEEP_SECONDS=0
VM_APT_PREREQUISITES='git curl ca-certificates'
VM_BREW_PACKAGES='nushell'
VM_HOME_EMPTY_IGNORE_NAMES='.DS_Store .localized'
HERMES_DASHBOARD_PORT=9119
VM_WORKSPACE_DASHBOARD_OFFSETS='ezirius:10000 nala:20000'
EOF
}

run_in_fake_repo() {
  local temp_dir="$1"
  local output_file="$2"
  shift 2

  TEST_STATE_DIR="$temp_dir/state" \
  TEST_BROWSER_LOG="$temp_dir/state/browser.log" \
  PATH="$temp_dir/fake-bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  "$temp_dir/scripts/shared/multipass/hermes-agent-run" "$@" > "$output_file" 2>&1
}

setup_vm_state() {
  local temp_dir="$1"
  local vm_name="$2"
  local vm_state="$3"
  local vm_ip="$4"

  mkdir -p "$temp_dir/state"
  printf '%s|%s|%s\n' "$vm_name" "$vm_state" "$vm_ip" > "$temp_dir/state/multipass-list.txt"
  printf '%s\n' "$vm_state" > "$temp_dir/state/vm-state-$vm_name"
  printf '%s\n' "$vm_ip" > "$temp_dir/state/vm-ip-$vm_name"
  : > "$temp_dir/state/exec-ready-$vm_name"
  : > "$temp_dir/state/browser.log"
}

test_starts_stopped_vm_and_opens_browser_then_cli_on_macos() {
  local temp_dir output_file base_dir vm_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  vm_name='hermes-agent-0-11-0-20260430-110508-ezirius'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir" "$vm_name" Stopped 192.0.2.10
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"

  if ! run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    cat "$output_file" >&2
    fail 'hermes-agent-run should start a stopped VM and open the dashboard/browser/CLI on macOS'
  fi

  assert_contains "$temp_dir/state/multipass.log" "start $vm_name" 'starts a stopped VM before checking services'
  assert_contains "$temp_dir/state/actions.log" 'start-gateway-service' 'starts the Hermes gateway when it is not already running'
  assert_contains "$temp_dir/state/actions.log" '--port 19119' 'starts the dashboard on the ezirius derived port'
  assert_contains "$temp_dir/state/browser.log" 'http://192.0.2.10:19119' 'opens the derived dashboard URL in the default browser on macOS'
  assert_contains "$temp_dir/state/actions.log" 'open-hermes-cli' 'opens the Hermes CLI on the VM every run'
}

test_skips_dashboard_restart_and_browser_reopen_when_dashboard_is_running_on_linux() {
  local temp_dir output_file base_dir vm_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  vm_name='hermes-agent-0-11-0-20260430-115951-nala'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir" "$vm_name" Running 192.0.2.11
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  : > "$temp_dir/state/gateway-running-$vm_name"
  : > "$temp_dir/state/dashboard-running-$vm_name"

  if ! TEST_UNAME=Linux run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    cat "$output_file" >&2
    fail 'hermes-agent-run should skip restarting an already running dashboard and still open the CLI on Linux'
  fi

  assert_not_contains "$temp_dir/state/actions.log" 'start-dashboard' 'does not restart the dashboard when the expected port is already listening'
  assert_not_contains "$temp_dir/state/browser.log" 'http://192.0.2.11:29119' 'does not reopen the browser when the dashboard is already running'
  assert_contains "$temp_dir/state/actions.log" 'open-hermes-cli' 'still opens the Hermes CLI on the VM every run'
}

test_fails_for_unknown_workspace_dashboard_port_mapping() {
  local temp_dir output_file base_dir vm_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  vm_name='hermes-agent-0-11-0-20260430-120000-unknown'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir" "$vm_name" Running 192.0.2.12
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"

  if run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    fail 'hermes-agent-run should fail when the workspace has no configured dashboard port offset'
  fi

  assert_contains "$output_file" 'ERROR: Missing dashboard port offset for workspace: unknown' 'fails clearly when the workspace has no dashboard port mapping'
}

test_help_and_documentation_headers() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir" 'hermes-agent-0-11-0-20260430-110508-ezirius' Running 192.0.2.10
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"

  run_in_fake_repo "$temp_dir" "$output_file" --help || fail 'hermes-agent-run --help should succeed'
  assert_contains "$output_file" 'Usage: hermes-agent-run [vm-name]' 'shows help output'
  assert_starts_with_comment "$temp_dir/scripts/shared/multipass/hermes-agent-run" 'run script should start with a comment header'
  assert_starts_with_comment "$0" 'run test should start with a comment header'
}

test_starts_stopped_vm_and_opens_browser_then_cli_on_macos
test_skips_dashboard_restart_and_browser_reopen_when_dashboard_is_running_on_linux
test_fails_for_unknown_workspace_dashboard_port_mapping
test_help_and_documentation_headers

printf 'PASS: test-hermes-agent-run.sh\n'
