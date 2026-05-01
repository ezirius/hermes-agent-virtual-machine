#!/usr/bin/env bash
# Shared characterization test for the active Hermes agent VM run workflow.
#
# This test covers:
# - help output and argument validation
# - VM selection by direct argument or interactive selector
# - stopped VM auto-start and exec readiness checks
# - gateway start when missing
# - dashboard start on the derived workspace port when missing
# - host default browser open on every successful run once the dashboard is healthy
# - opening the Hermes TUI on the VM every time the run workflow completes
# - documentation headers for the active run script and test file
#
# It uses a temporary fake repo plus stubbed system commands so behaviour can be
# verified without mutating the real machine.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
SCRIPT_SOURCE="$ROOT/scripts/shared/multipass/hermes-agent-vm-run"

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
  cp "$SCRIPT_SOURCE" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-run"
  cp "$ROOT/libs/shared/shared/common.sh" "$temp_dir/libs/shared/shared/common.sh"
  chmod +x "$temp_dir/scripts/shared/multipass/hermes-agent-vm-run"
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
    # printf 'Mounts:         /host/%s/hermes-agent-home => /home/ubuntu/.hermes\n' "$vm_name"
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
        if [[ -f "$STATE_DIR/gateway-system-service-running-$vm_name" ]]; then
          printf '✓ Gateway is running (PID: 12345)\n  (Running manually, not as a system service)\n\nTo install as a service:\n  hermes gateway install\n  sudo hermes gateway install --system\n'
        else
          printf '✗ Gateway is not running\n\nTo start:\n  hermes gateway run      # Run in foreground\n  hermes gateway install  # Install as user service\n  sudo hermes gateway install --system  # Install as boot-time system service\n'
        fi
        ;;
      '# check_gateway_user_service_install'*)
        [[ -f "$STATE_DIR/gateway-user-service-installed-$vm_name" ]]
        ;;
      '# check_gateway_system_service_install'*)
        [[ -f "$STATE_DIR/gateway-system-service-installed-$vm_name" ]]
        ;;
      '# resolve_hermes_command_path'*)
        printf '/home/ubuntu/.local/bin/hermes\n'
        ;;
      '# start_gateway_system_service'*)
        if [[ -f "$STATE_DIR/gateway-system-service-start-fails-$vm_name" ]]; then
          printf 'gateway start failed\n' >&2
          exit 1
        fi
        : > "$STATE_DIR/gateway-system-service-running-$vm_name"
        printf 'start-gateway-system-service\n' >> "$STATE_DIR/actions.log"
        ;;
      '# check_dashboard_command'*)
        [[ -f "$STATE_DIR/dashboard-supported" ]]
        ;;
      '# check_dashboard_health'*)
        if [[ -f "$STATE_DIR/dashboard-health-failures-$vm_name" ]]; then
          failures_remaining="$(<"$STATE_DIR/dashboard-health-failures-$vm_name")"
          if (( failures_remaining > 0 )); then
            printf '%s\n' "$((failures_remaining - 1))" > "$STATE_DIR/dashboard-health-failures-$vm_name"
            exit 1
          fi
        fi
        [[ -f "$STATE_DIR/dashboard-running-$vm_name" ]]
        ;;
      '# check_dashboard_pid'*)
        [[ -f "$STATE_DIR/dashboard-pid-alive-$vm_name" ]]
        ;;
      '# start_dashboard'*)
        if [[ -f "$STATE_DIR/dashboard-start-error-$vm_name" ]]; then
          cp "$STATE_DIR/dashboard-start-error-$vm_name" "$STATE_DIR/dashboard-log-$vm_name"
          exit 0
        fi
        : > "$STATE_DIR/dashboard-running-$vm_name"
        : > "$STATE_DIR/dashboard-pid-alive-$vm_name"
        printf 'start-dashboard %s\n' "$command_text" >> "$STATE_DIR/actions.log"
        ;;
      '# read_dashboard_log'*)
        if [[ -f "$STATE_DIR/dashboard-log-$vm_name" ]]; then
          cat "$STATE_DIR/dashboard-log-$vm_name"
        fi
        ;;
      '# open_hermes_cli'*)
        printf 'open-hermes-tui %s\n' "$command_text" >> "$STATE_DIR/actions.log"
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
# VM_MOUNT_SUBDIR=hermes-agent-home
# VM_GUEST_MOUNT_PATH=/home/ubuntu/.hermes
VM_DOCUMENTS_MOUNT_SUBDIR=hermes-agent-documents
VM_DOCUMENTS_GUEST_MOUNT_PATH=/home/ubuntu/documents
VM_USERNAME=ubuntu
VM_HOME_DIR=/home/ubuntu
HERMES_HOME_DIR=/home/ubuntu/.hermes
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
  "$temp_dir/scripts/shared/multipass/hermes-agent-vm-run" "$@" > "$output_file" 2>&1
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
  : > "$temp_dir/state/dashboard-supported"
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
  : > "$temp_dir/state/gateway-system-service-installed-$vm_name"

  if ! run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-run should start a stopped VM and open the dashboard/browser/TUI on macOS'
  fi

  assert_contains "$output_file" $'ezirius\n1. hermes-agent-0-11-0-20260430-165606-ezirius | Running\n2. hermes-agent-0-11-0-20260430-110508-ezirius | Stopped\n\nnala\n3. hermes-agent-0-11-0-20260430-115951-nala | Running' 'lists workspaces alphabetically and VMs newest-to-oldest within each workspace'
  assert_contains "$temp_dir/state/multipass.log" "start $vm_name" 'starts a stopped VM before checking services'
  assert_contains "$temp_dir/state/actions.log" 'start-gateway-system-service' 'starts the Hermes gateway system service when it is installed but stopped'
  assert_contains "$temp_dir/state/actions.log" '--port 19119' 'starts the dashboard on the ezirius derived port'
  assert_contains "$temp_dir/state/browser.log" 'http://192.0.2.10:19119' 'opens the derived dashboard URL in the default browser on macOS'
  assert_contains "$temp_dir/state/actions.log" 'open-hermes-tui' 'opens the Hermes TUI on the VM every run'
  assert_contains "$temp_dir/state/actions.log" '--tui' 'runs Hermes with the TUI flag'
  assert_not_contains "$output_file" 'Traceback (most recent call last):' 'does not print Python traceback noise while the dashboard health check retries during startup'
}

test_skips_dashboard_restart_and_still_opens_browser_when_dashboard_is_running_on_linux() {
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
  : > "$temp_dir/state/gateway-system-service-installed-$vm_name"
  : > "$temp_dir/state/gateway-system-service-running-$vm_name"
  : > "$temp_dir/state/dashboard-running-$vm_name"

  if ! TEST_UNAME=Linux run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-run should skip restarting an already running dashboard and still open the TUI on Linux'
  fi

  assert_not_contains "$temp_dir/state/actions.log" 'start-dashboard' 'does not restart the dashboard when the expected port is already listening'
  assert_contains "$temp_dir/state/browser.log" 'http://192.0.2.11:29119' 'opens the browser even when the dashboard is already running'
  assert_contains "$temp_dir/state/actions.log" 'open-hermes-tui' 'still opens the Hermes TUI on the VM every run'
}

test_uses_service_gateway_start_when_gateway_service_is_installed() {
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
  : > "$temp_dir/state/gateway-system-service-installed-$vm_name"

  if ! run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-run should use service gateway start when a service is installed'
  fi

  assert_contains "$temp_dir/state/actions.log" 'start-gateway-system-service' 'uses the gateway system service start path when a system service unit is installed'
}

test_waits_for_existing_dashboard_process_before_restarting() {
  local temp_dir output_file base_dir vm_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  vm_name='hermes-agent-0-11-0-20260430-110508-ezirius'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir" "$vm_name" Running 192.0.2.10
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  : > "$temp_dir/state/gateway-system-service-installed-$vm_name"
  : > "$temp_dir/state/gateway-system-service-running-$vm_name"
  : > "$temp_dir/state/dashboard-pid-alive-$vm_name"
  : > "$temp_dir/state/dashboard-running-$vm_name"
  printf '1\n' > "$temp_dir/state/dashboard-health-failures-$vm_name"

  if ! run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-run should wait for an existing dashboard process before restarting it'
  fi

  assert_not_contains "$temp_dir/state/actions.log" 'start-dashboard' 'does not restart the dashboard when the existing process becomes healthy during the readiness wait'
  assert_contains "$temp_dir/state/browser.log" 'http://192.0.2.10:19119' 'opens the browser once the already-starting dashboard becomes healthy'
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
  : > "$temp_dir/state/gateway-system-service-installed-$vm_name"

  if run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    fail 'hermes-agent-vm-run should fail when the workspace has no configured dashboard port offset'
  fi

  assert_contains "$output_file" 'ERROR: Missing dashboard port offset for workspace: unknown' 'fails clearly when the workspace has no dashboard port mapping'
}

test_fails_clearly_when_dashboard_support_is_missing() {
  local temp_dir output_file base_dir vm_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  vm_name='hermes-agent-0-11-0-20260430-110508-ezirius'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir" "$vm_name" Running 192.0.2.10
  rm -f "$temp_dir/state/dashboard-supported"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  : > "$temp_dir/state/gateway-system-service-installed-$vm_name"
  : > "$temp_dir/state/gateway-system-service-running-$vm_name"

  if run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    fail 'hermes-agent-vm-run should fail when Hermes dashboard support is missing'
  fi

  assert_contains "$output_file" 'ERROR: Hermes dashboard support is missing in hermes-agent-0-11-0-20260430-110508-ezirius. Re-run the Hermes installer with dashboard dependencies.' 'fails clearly when dashboard support is unavailable in the VM'
}

test_surfaces_dashboard_startup_failure() {
  local temp_dir output_file base_dir vm_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  vm_name='hermes-agent-0-11-0-20260430-110508-ezirius'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir" "$vm_name" Running 192.0.2.10
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  : > "$temp_dir/state/gateway-system-service-installed-$vm_name"
  : > "$temp_dir/state/gateway-system-service-running-$vm_name"
  printf 'uvicorn import failed\n' > "$temp_dir/state/dashboard-start-error-$vm_name"

  if run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    fail 'hermes-agent-vm-run should fail clearly when dashboard startup exits with an error'
  fi

  assert_contains "$output_file" 'ERROR: Failed to start Hermes dashboard in hermes-agent-0-11-0-20260430-110508-ezirius: uvicorn import failed' 'surfaces the real dashboard startup error instead of only timing out'
}

test_skips_gateway_when_system_service_is_already_running() {
  local temp_dir output_file base_dir vm_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  vm_name='hermes-agent-0-11-0-20260430-110508-ezirius'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir" "$vm_name" Running 192.0.2.10
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  : > "$temp_dir/state/gateway-system-service-installed-$vm_name"
  : > "$temp_dir/state/gateway-system-service-running-$vm_name"
  : > "$temp_dir/state/dashboard-running-$vm_name"

  if ! run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-run should skip gateway changes when the system service is already running'
  fi

  assert_not_contains "$temp_dir/state/actions.log" 'start-gateway-system-service' 'does not restart an already running gateway system service'
  assert_contains "$output_file" 'Skipping gateway in hermes-agent-0-11-0-20260430-110508-ezirius: already running' 'prints a plain skip line when the gateway system service is already running'
}

test_starts_gateway_system_service_when_installed_but_stopped() {
  local temp_dir output_file base_dir vm_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  vm_name='hermes-agent-0-11-0-20260430-110508-ezirius'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir" "$vm_name" Running 192.0.2.10
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  : > "$temp_dir/state/gateway-system-service-installed-$vm_name"

  if ! run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-run should start the gateway system service when it is installed but stopped'
  fi

  assert_contains "$temp_dir/state/actions.log" 'start-gateway-system-service' 'starts the gateway system service when it is installed but stopped'
  assert_contains "$temp_dir/state/multipass.log" '/home/ubuntu/.local/bin/hermes' 'resolves the explicit Hermes path before starting the gateway system service'
  assert_contains "$temp_dir/state/multipass.log" 'gateway start --system' 'uses the gateway system service start command after resolving the explicit Hermes path'
}

test_fails_when_only_gateway_user_service_is_installed() {
  local temp_dir output_file base_dir vm_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  vm_name='hermes-agent-0-11-0-20260430-110508-ezirius'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir" "$vm_name" Running 192.0.2.10
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  : > "$temp_dir/state/gateway-user-service-installed-$vm_name"

  if run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    fail 'hermes-agent-vm-run should fail when only the gateway user service is installed'
  fi

  assert_contains "$output_file" 'ERROR: Hermes gateway is configured as a user service in hermes-agent-0-11-0-20260430-110508-ezirius. Re-run hermes-agent-vm-install to migrate it to the required system service.' 'fails clearly when only the gateway user service is installed'
}

test_fails_when_gateway_system_service_is_missing() {
  local temp_dir output_file base_dir vm_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  vm_name='hermes-agent-0-11-0-20260430-110508-ezirius'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir" "$vm_name" Running 192.0.2.10
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"

  if run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    fail 'hermes-agent-vm-run should fail when the gateway system service is missing'
  fi

  assert_contains "$output_file" 'ERROR: Hermes gateway system service is not installed in hermes-agent-0-11-0-20260430-110508-ezirius. Re-run hermes-agent-vm-install.' 'fails clearly when the gateway system service is missing'
}

test_surfaces_gateway_system_service_start_failure() {
  local temp_dir output_file base_dir vm_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  vm_name='hermes-agent-0-11-0-20260430-110508-ezirius'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir" "$vm_name" Running 192.0.2.10
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  : > "$temp_dir/state/gateway-system-service-installed-$vm_name"
  : > "$temp_dir/state/gateway-system-service-start-fails-$vm_name"

  if run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    fail 'hermes-agent-vm-run should fail clearly when starting the gateway system service fails'
  fi

  assert_contains "$output_file" 'ERROR: Failed to start Hermes gateway system service in hermes-agent-0-11-0-20260430-110508-ezirius: gateway start failed' 'surfaces the real gateway system service start failure'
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
  : > "$temp_dir/state/gateway-system-service-installed-hermes-agent-0-11-0-20260430-110508-ezirius"
  : > "$temp_dir/state/gateway-system-service-running-hermes-agent-0-11-0-20260430-110508-ezirius"
  : > "$temp_dir/state/dashboard-running-hermes-agent-0-11-0-20260430-110508-ezirius"

  run_in_fake_repo "$temp_dir" "$output_file" --help || fail 'hermes-agent-vm-run --help should succeed'
  assert_contains "$output_file" 'Usage: hermes-agent-vm-run [vm-name]' 'shows help output'
  assert_starts_with_comment "$temp_dir/scripts/shared/multipass/hermes-agent-vm-run" 'run script should start with a comment header'
  assert_starts_with_comment "$0" 'run test should start with a comment header'
}

test_starts_stopped_vm_and_opens_browser_then_cli_on_macos
test_skips_dashboard_restart_and_still_opens_browser_when_dashboard_is_running_on_linux
test_uses_service_gateway_start_when_gateway_service_is_installed
test_skips_gateway_when_system_service_is_already_running
test_starts_gateway_system_service_when_installed_but_stopped
test_fails_when_only_gateway_user_service_is_installed
test_fails_when_gateway_system_service_is_missing
test_surfaces_gateway_system_service_start_failure
test_waits_for_existing_dashboard_process_before_restarting
test_fails_for_unknown_workspace_dashboard_port_mapping
test_fails_clearly_when_dashboard_support_is_missing
test_surfaces_dashboard_startup_failure
test_help_and_documentation_headers

printf 'PASS: test-hermes-agent-vm-run.sh\n'
