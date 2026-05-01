#!/usr/bin/env bash
# Shared characterization test for the active Hermes agent VM install workflow.
#
# This test covers:
# - help output and argument validation
# - VM selection by explicit name or grouped interactive selector
# - state display and auto-start for stopped or suspended VMs
# - exec-readiness retries before install work
# - Hermes persistence-root and managed .hermes directory layout
# - missing apt and Brew package installation only when needed
# - Hermes installation only when the command is missing
# - documentation headers for the active script and test files
#
# It uses a temporary fake repo plus stubbed system commands so behavior can be
# verified without mutating the real machine.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
SCRIPT_SOURCE="$ROOT/scripts/shared/multipass/hermes-agent-vm-install"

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

run_with_tty() {
  local output_path="$1"
  shift

  if script -q /dev/null true >/dev/null 2>&1; then
    printf 'y' | script -q /dev/null "$@" >"$output_path"
    return 0
  fi

  if script -q -c 'true' /dev/null >/dev/null 2>&1; then
    printf 'y' | script -q -c "$*" /dev/null >"$output_path"
    return 0
  fi

  fail 'script command is not compatible with the shared TTY test helper'
}

make_fake_repo() {
  local temp_dir="$1"

  mkdir -p \
    "$temp_dir/scripts/shared/multipass" \
    "$temp_dir/configs/shared/multipass" \
    "$temp_dir/libs/shared/shared" \
    "$temp_dir/fake-bin"
  cp "$SCRIPT_SOURCE" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-install"
  cp "$ROOT/libs/shared/shared/common.sh" "$temp_dir/libs/shared/shared/common.sh"
  chmod +x "$temp_dir/scripts/shared/multipass/hermes-agent-vm-install"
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

  write_command_stub "$fake_bin/date" '#!/usr/bin/env bash
case "$1" in
  +%Y%m%d)
    printf "%s\n" "${TEST_DATE_YYYYMMDD:-20260428}"
    ;;
  +%H%M%S)
    printf "%s\n" "${TEST_TIME_HHMMSS:-181134}"
    ;;
  *)
    exit 1
    ;;
esac'

  cat > "$fake_bin/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

if [[ -n "${TEST_CURL_LOG:-}" ]]; then
  printf "%s\n" "$*" >> "$TEST_CURL_LOG"
fi

url="${*: -1}"
case "$url" in
  *api.github.com/repos/NousResearch/hermes-agent/releases/latest)
    case "${TEST_LATEST_HERMES_AGENT_VERSION:-0.11.0}" in
      fail)
        exit 1
        ;;
      empty)
        printf "\n"
        ;;
      *)
        printf '{"tag_name":"%s","name":"Hermes Agent v%s (%s)","body":"Release notes mention Hermes Agent v0.9.0 and Hermes Agent v0.8.0 for comparison."}\n' "${TEST_LATEST_HERMES_AGENT_RELEASE_TAG:-v2026.4.23}" "${TEST_LATEST_HERMES_AGENT_VERSION:-0.11.0}" "${TEST_LATEST_HERMES_AGENT_RELEASE_DATE:-2026.4.23}"
        ;;
    esac
    ;;
  *)
    exit 1
    ;;
esac
EOF
  chmod +x "$fake_bin/curl"

  cat > "$fake_bin/multipass" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

STATE_DIR="${TEST_STATE_DIR:?}"

log_call() {
  printf '%s\n' "$*" >> "$STATE_DIR/multipass.log"
}

package_is_installed() {
  local package_name="$1"
  local status_file="$STATE_DIR/installed-apt-status-$package_name"

  if [[ -f "$status_file" ]]; then
    [[ "$(<"$status_file")" == 'install ok installed' ]]
    return
  fi

  grep -Fxq -- "$package_name" "$STATE_DIR/installed-apt" 2>/dev/null
}

brew_package_is_installed() {
  local package_name="$1"
  grep -Fxq -- "$package_name" "$STATE_DIR/installed-brew" 2>/dev/null
}

command_is_installed() {
  local command_name="$1"

  case "$command_name" in
    hermes)
      [[ -f "$STATE_DIR/hermes-installed" ]]
      ;;
    brew)
      [[ -f "$STATE_DIR/brew-installed" ]]
      ;;
    nu)
      brew_package_is_installed nushell
      ;;
    *)
      return 1
      ;;
  esac
}

persisted_item_state() {
  local item_name="$1"
  local state_file="$STATE_DIR/persisted-${item_name//\//_}.state"

  if [[ -f "$state_file" ]]; then
    cat "$state_file"
  else
    printf 'missing\n'
  fi
}

mark_persisted_item_state() {
  local item_name="$1"
  local state_name="$2"
  printf '%s\n' "$state_name" > "$STATE_DIR/persisted-${item_name//\//_}.state"
}

mark_default_persisted_items_correct() {
  local temp_dir="$1"
  local item_name

  for item_name in .env config.yaml SOUL.md AGENTS.md auth.json cron sessions logs pairing hooks image_cache audio_cache memories skills whatsapp; do
    printf 'correct\n' > "$temp_dir/state/persisted-${item_name//\//_}.state"
  done
}

case "$1" in
  list)
    log_call "$*"
    cat "$STATE_DIR/multipass-list.csv"
    ;;
  info)
    log_call "$*"
    vm_name="$2"
    case "$vm_name" in
      hermes-agent-0-11-0-20260428-181134-ezirius)
        cat <<'INFOEOF'
Name:           hermes-agent-0-11-0-20260428-181134-ezirius
State:          Running
        Mounts:         /host/ezirius/hermes-agent-home => /home/ubuntu/.hermes
INFOEOF
        ;;
      hermes-agent-0-11-0-20260427-221500-ezirius)
        cat <<'INFOEOF'
Name:           hermes-agent-0-11-0-20260427-221500-ezirius
State:          Stopped
        Mounts:         /host/ezirius/hermes-agent-home => /home/ubuntu/.hermes
INFOEOF
        ;;
      hermes-agent-0-11-0-20260426-101010-nala)
        cat <<'INFOEOF'
Name:           hermes-agent-0-11-0-20260426-101010-nala
State:          Suspended
        Mounts:         /host/nala/hermes-agent-home => /home/ubuntu/.hermes
INFOEOF
        ;;
      hermes-agent-0-11-0-20260425-090000-legacy)
        cat <<'INFOEOF'
Name:           hermes-agent-0-11-0-20260425-090000-legacy
State:          Running
Mounts:         /host/legacy/hermes-agent-home => /home/ubuntu/hermes-agent-home
INFOEOF
        ;;
      *)
        exit 1
        ;;
    esac
    ;;
  start)
    log_call "$*"
    ;;
  exec)
    vm_name="$2"
    shift 3
    cmd="$*"
    log_call "exec $vm_name -- $cmd"

    if [[ "$cmd" == 'true' ]]; then
      attempt_count=0
      if [[ -f "$STATE_DIR/exec-ready-attempts" ]]; then
        attempt_count="$(<"$STATE_DIR/exec-ready-attempts")"
      fi
      failure_limit=0
      if [[ -f "$STATE_DIR/exec-ready-failures-before-success" ]]; then
        failure_limit="$(<"$STATE_DIR/exec-ready-failures-before-success")"
      fi
      attempt_count=$((attempt_count + 1))
      printf '%s\n' "$attempt_count" > "$STATE_DIR/exec-ready-attempts"
      if (( attempt_count <= failure_limit )); then
        printf "exec failed: ssh connection failed: 'Failed to connect: No route to host'\n" >&2
        exit 1
      fi
      exit 0
    fi

    if [[ -f "$STATE_DIR/exec-fails" ]]; then
      printf "exec failed: ssh connection failed: 'Failed to connect: No route to host'\n" >&2
      exit 1
    fi

    case "$cmd" in
      *'fi install '*|*'fi list '*)
        printf 'malformed brew shell command\n' >&2
        exit 1
        ;;
    esac

    cmd_header="$(printf '%s\n' "$cmd" | sed -n '1p')"

    case "$cmd" in
      *ensure_persist_root*)
        printf 'persist-root\n' >> "$STATE_DIR/actions.log"
        ;;
      *ensure_local_hermes_home_dir*)
        printf 'ensure-local-hermes-home-dir\n' >> "$STATE_DIR/actions.log"
        if [[ -f "$STATE_DIR/hermes-home-state" ]]; then
          case "$(<"$STATE_DIR/hermes-home-state")" in
            file)
              exit 1
              ;;
            symlink|missing|directory)
              printf 'directory\n' > "$STATE_DIR/hermes-home-state"
              ;;
          esac
        else
          printf 'directory\n' > "$STATE_DIR/hermes-home-state"
        fi
        ;;
      *check_persisted_hermes_file_link*|*check_persisted_hermes_dir_link*)
        item_name="${cmd_header##*link }"
        item_name="${item_name%% *}"
        [[ "$(persisted_item_state "$item_name")" == 'correct' ]]
        ;;
      *check_persisted_hermes_path_exists*)
        item_name="${cmd_header##*exists }"
        item_name="${item_name%% *}"
        [[ "$(persisted_item_state "$item_name")" != 'missing' ]]
        ;;
      *ensure_persisted_hermes_file_link*|*ensure_persisted_hermes_dir_link*)
        item_name="${cmd_header##*link }"
        item_name="${item_name%% *}"
        printf 'ensure-persisted-link %s\n' "$item_name" >> "$STATE_DIR/actions.log"
        mark_persisted_item_state "$item_name" correct
        ;;
      *check_overwritten_persisted_hermes_file*)
        item_name="${cmd_header##*file }"
        item_name="${item_name%% *}"
        [[ "$(persisted_item_state "$item_name")" == 'overwritten' ]]
        ;;
      *repair_overwritten_persisted_hermes_file*)
        item_name="${cmd_header##*file }"
        item_name="${item_name%% *}"
        printf 'repair-overwritten-persisted-file %s\n' "$item_name" >> "$STATE_DIR/actions.log"
        mark_persisted_item_state "$item_name" correct
        ;;
      *dpkg-query*)
        case "$cmd" in
          *' git '*) package_is_installed git ;;
          *' curl '*) package_is_installed curl ;;
          *' ca-certificates '*) package_is_installed ca-certificates ;;
          *) exit 1 ;;
        esac
        ;;
      *install_missing_apt_packages*)
        printf 'apt-install %s\n' "$cmd" >> "$STATE_DIR/actions.log"
        ;;
      *check_brew_command*)
        command_is_installed brew
        ;;
      *install_homebrew*)
        : > "$STATE_DIR/brew-installed"
        printf 'brew-install\n' >> "$STATE_DIR/actions.log"
        ;;
      *check_brew_package*)
        case "$cmd" in
          *' nushell '*) brew_package_is_installed nushell ;;
          *) exit 1 ;;
        esac
        ;;
      *install_brew_package*)
        printf 'brew-package %s\n' "$cmd" >> "$STATE_DIR/actions.log"
        printf 'nushell\n' >> "$STATE_DIR/installed-brew"
        ;;
      *check_hermes_command*)
        command_is_installed hermes
        ;;
      *resolve_hermes_command_path*)
        if command_is_installed hermes; then
          printf '/home/ubuntu/.local/bin/hermes\n'
        else
          exit 1
        fi
        ;;
      *check_dashboard_command*)
        [[ -f "$STATE_DIR/dashboard-supported" ]]
        ;;
      *check_gateway_user_service_install*)
        [[ -f "$STATE_DIR/gateway-user-service-installed-$vm_name" ]]
        ;;
      *check_gateway_system_service_install*)
        [[ -f "$STATE_DIR/gateway-system-service-installed-$vm_name" ]]
        ;;
      *check_gateway_system_service_running*)
        [[ -f "$STATE_DIR/gateway-system-service-running-$vm_name" ]]
        ;;
      *stop_gateway_user_service*)
        printf 'stop-gateway-user-service\n' >> "$STATE_DIR/actions.log"
        rm -f "$STATE_DIR/gateway-system-service-running-$vm_name"
        ;;
      *uninstall_gateway_user_service*)
        printf 'uninstall-gateway-user-service\n' >> "$STATE_DIR/actions.log"
        rm -f "$STATE_DIR/gateway-user-service-installed-$vm_name"
        ;;
      *install_gateway_system_service*)
        if [[ -f "$STATE_DIR/gateway-system-service-install-fails-$vm_name" ]]; then
          printf 'gateway install failed\n' >&2
          exit 1
        fi
        printf 'install-gateway-system-service\n' >> "$STATE_DIR/actions.log"
        : > "$STATE_DIR/gateway-system-service-installed-$vm_name"
        ;;
      *start_gateway_system_service*)
        if [[ -f "$STATE_DIR/gateway-system-service-start-fails-$vm_name" ]]; then
          printf 'gateway start failed\n' >&2
          exit 1
        fi
        printf 'start-gateway-system-service\n' >> "$STATE_DIR/actions.log"
        : > "$STATE_DIR/gateway-system-service-running-$vm_name"
        ;;
      *install_hermes*)
        : > "$STATE_DIR/hermes-installed"
        printf 'hermes-install %s\n' "$cmd" >> "$STATE_DIR/actions.log"
        for item_name in .env auth.json config.yaml; do
          if [[ "$(persisted_item_state "$item_name")" == 'correct' ]]; then
            mark_persisted_item_state "$item_name" overwritten
          fi
        done
        ;;
      *)
        exit 0
        ;;
    esac
    ;;
  *)
    printf 'unexpected multipass command: %s\n' "$*" >&2
    exit 1
    ;;
esac
EOF
  chmod +x "$fake_bin/multipass"
}

write_shared_config() {
  local temp_dir="$1"
  local base_dir="$2"
  local hermes_agent_version="${TEST_HERMES_AGENT_VERSION:-0.11.0}"
  local hermes_agent_release_tag="${TEST_HERMES_AGENT_RELEASE_TAG:-v2026.4.23}"
  local hermes_install_url="${TEST_HERMES_INSTALL_URL:-https://raw.githubusercontent.com/NousResearch/hermes-agent/v2026.4.23/scripts/install.sh}"
  local hermes_repo_dir="${TEST_HERMES_REPO_DIR:-/home/ubuntu/hermes-agent}"

  printf '%s\n' \
    '# Shared Multipass defaults for Hermes agent virtual machines.' \
    "HERMES_AGENT_VERSION=$hermes_agent_version" \
    "HERMES_AGENT_RELEASE_TAG=$hermes_agent_release_tag" \
    "HERMES_INSTALL_URL=$hermes_install_url" \
    'HERMES_RELEASE_API_URL=https://api.github.com/repos/NousResearch/hermes-agent/releases/latest' \
    'HERMES_RELEASE_CONNECT_TIMEOUT_SECONDS=5' \
    'HERMES_RELEASE_MAX_TIMEOUT_SECONDS=10' \
    'HOMEBREW_INSTALL_URL=https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh' \
    'UBUNTU_RELEASE=24.04' \
    'UBUNTU_LTS_RELEASE_API_URL=https://changelogs.ubuntu.com/meta-release-lts' \
    'UBUNTU_LTS_RELEASE_CONNECT_TIMEOUT_SECONDS=5' \
    'UBUNTU_LTS_RELEASE_MAX_TIMEOUT_SECONDS=10' \
    'VM_CPUS=1' \
    'VM_MEMORY=1G' \
    'VM_DISK=5G' \
    "VM_BASE_DIR=$base_dir" \
    '# VM_MOUNT_SUBDIR=hermes-agent-home' \
    '# VM_GUEST_MOUNT_PATH=/home/ubuntu/.hermes' \
    'VM_USERNAME=ubuntu' \
    'VM_HOME_DIR=/home/ubuntu' \
    'HERMES_HOME_DIR=/home/ubuntu/.hermes' \
    "HERMES_REPO_DIR=$hermes_repo_dir" \
    'VM_EXEC_READY_MAX_ATTEMPTS=4' \
    'VM_EXEC_READY_SLEEP_SECONDS=0' \
    "VM_APT_PREREQUISITES='git curl ca-certificates'" \
    "VM_BREW_PACKAGES='nushell'" \
    "VM_HOME_EMPTY_IGNORE_NAMES='.DS_Store .localized'" > "$temp_dir/configs/shared/multipass/multipass-shared.conf"
}

run_in_fake_repo() {
  local temp_dir="$1"
  local output_file="$2"
  shift 2

  TEST_STATE_DIR="$temp_dir/state" \
  PATH="$temp_dir/fake-bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  "$temp_dir/scripts/shared/multipass/hermes-agent-vm-install" "$@" > "$output_file" 2>&1
}

mark_default_persisted_items_correct() {
  local temp_dir="$1"
  local item_name

  for item_name in .env config.yaml SOUL.md AGENTS.md auth.json cron sessions logs pairing hooks image_cache audio_cache memories skills whatsapp; do
    printf 'correct\n' > "$temp_dir/state/persisted-${item_name//\//_}.state"
  done
}

mark_all_persisted_items_correct() {
  local temp_dir="$1"

  mark_default_persisted_items_correct "$temp_dir"
}

setup_vm_state() {
  local temp_dir="$1"
  mkdir -p "$temp_dir/state"
  : > "$temp_dir/state/multipass.log"
  : > "$temp_dir/state/actions.log"
  : > "$temp_dir/state/installed-apt"
  : > "$temp_dir/state/installed-brew"
  : > "$temp_dir/state/dashboard-supported"
  printf 'missing\n' > "$temp_dir/state/hermes-home-state"
  printf '0\n' > "$temp_dir/state/exec-ready-failures-before-success"
  : > "$temp_dir/state/exec-ready-attempts"
  cat > "$temp_dir/state/multipass-list.csv" <<'EOF'
Name,State,IPv4,Image
hermes-agent-0-11-0-20260428-181134-ezirius,Running,192.0.2.10,Ubuntu 24.04 LTS
hermes-agent-0-11-0-20260427-221500-ezirius,Stopped,192.0.2.11,Ubuntu 24.04 LTS
hermes-agent-0-11-0-20260426-101010-nala,Suspended,192.0.2.12,Ubuntu 24.04 LTS
hermes-agent-0-11-0-20260425-090000-legacy,Running,192.0.2.9,Ubuntu 24.04 LTS
other-instance,Running,192.0.2.13,Ubuntu 24.04 LTS
EOF
}

test_help_output() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"

  if ! run_in_fake_repo "$temp_dir" "$output_file" --help; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should show help successfully'
  fi

  assert_contains "$output_file" 'Usage: hermes-agent-vm-install [vm-name]' 'shows install usage'
}

test_rejects_dash_h() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"

  if run_in_fake_repo "$temp_dir" "$output_file" -h; then
    fail 'hermes-agent-vm-install should reject -h'
  fi

  assert_contains "$output_file" 'ERROR: hermes-agent-vm-install takes either no arguments, one virtual machine name argument, or --help.' 'uses aligned invalid argument message for -h'
}

test_lists_virtual_machines_grouped_by_workspace_and_quits_on_q() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"

  if ! printf 'q\n' | TEST_STATE_DIR="$temp_dir/state" PATH="$temp_dir/fake-bin:/usr/bin:/bin:/usr/sbin:/sbin" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-install" > "$output_file" 2>&1; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should exit cleanly when q is selected'
  fi

  assert_contains "$output_file" 'Available Hermes agent virtual machines' 'prints VM heading'
  assert_contains "$output_file" 'ezirius' 'prints the ezirius workspace heading'
  assert_contains "$output_file" '1. hermes-agent-0-11-0-20260428-181134-ezirius | Running' 'shows newest ezirius VM first with state'
  assert_contains "$output_file" '2. hermes-agent-0-11-0-20260427-221500-ezirius | Stopped' 'shows older ezirius VM second with state'
  assert_contains "$output_file" 'nala' 'prints the nala workspace heading'
  assert_contains "$output_file" '4. hermes-agent-0-11-0-20260426-101010-nala | Suspended' 'shows the nala VM with global numbering'
  assert_contains "$output_file" 'Select a virtual machine, or q to quit: ' 'prompts inline for VM selection'
}

test_starts_stopped_vm_before_install_work() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"

  if ! printf '2\n' | TEST_STATE_DIR="$temp_dir/state" PATH="$temp_dir/fake-bin:/usr/bin:/bin:/usr/sbin:/sbin" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-install" > "$output_file" 2>&1; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should continue after selecting a stopped VM'
  fi

  assert_contains "$temp_dir/state/multipass.log" 'start hermes-agent-0-11-0-20260427-221500-ezirius' 'starts the selected stopped VM before install work'
}

test_waits_for_exec_readiness_before_install_work() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf '2\n' > "$temp_dir/state/exec-ready-failures-before-success"
  printf 'git\n' > "$temp_dir/state/installed-apt"

  if ! run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should wait for exec readiness and then continue'
  fi

  assert_contains "$output_file" 'Waiting for virtual machine exec readiness: hermes-agent-0-11-0-20260428-181134-ezirius | attempt 1/4' 'prints the first readiness attempt'
  assert_contains "$output_file" 'Waiting for virtual machine exec readiness: hermes-agent-0-11-0-20260428-181134-ezirius | attempt 2/4' 'prints the second readiness attempt'
  assert_contains "$output_file" 'Virtual machine is exec-ready: hermes-agent-0-11-0-20260428-181134-ezirius' 'prints a success line when the VM becomes ready'
  assert_contains "$temp_dir/state/actions.log" 'ensure-local-hermes-home-dir' 'starts install work only after exec readiness succeeds'
}

test_warns_when_newer_hermes_agent_version_is_available() {
  local temp_dir output_file base_dir curl_log
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  curl_log="$temp_dir/curl.log"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf 'git\n' > "$temp_dir/state/installed-apt"

  if ! TEST_CURL_LOG="$curl_log" TEST_LATEST_HERMES_AGENT_VERSION='0.12.0' TEST_LATEST_HERMES_AGENT_RELEASE_TAG='v2026.4.30' TEST_LATEST_HERMES_AGENT_RELEASE_DATE='2026.4.30' run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should continue after warning about a newer Hermes Agent version'
  fi

  assert_contains "$curl_log" 'api.github.com/repos/NousResearch/hermes-agent/releases/latest' 'checks the latest Hermes Agent release before install work'
  assert_contains "$output_file" 'warning: newer Hermes Agent version available (0.12.0); continuing with pinned version 0.11.0' 'warns when a newer Hermes Agent version is available'
  assert_not_contains "$output_file" $'\033[' 'keeps the newer Hermes warning plain when stderr is not a terminal'
  assert_not_contains "$output_file" 'Press any key to continue...' 'does not pause for acknowledgement in non-interactive runs'
  assert_contains "$temp_dir/state/actions.log" 'hermes-install' 'continues installing after warning about a newer Hermes Agent version'
}

test_does_not_warn_when_pinned_hermes_agent_version_is_current_or_lookup_fails() {
  local temp_dir output_file base_dir curl_log
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  curl_log="$temp_dir/curl.log"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf 'git\n' > "$temp_dir/state/installed-apt"

  TEST_CURL_LOG="$curl_log" TEST_LATEST_HERMES_AGENT_VERSION='0.11.0' run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius
  assert_not_contains "$output_file" 'newer Hermes Agent version available' 'does not warn when the pinned Hermes Agent version matches upstream'

  : > "$output_file"
  TEST_CURL_LOG="$curl_log" TEST_LATEST_HERMES_AGENT_VERSION='empty' run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius
  assert_not_contains "$output_file" 'newer Hermes Agent version available' 'does not warn when the latest Hermes Agent release cannot be parsed'

  : > "$output_file"
  TEST_CURL_LOG="$curl_log" TEST_LATEST_HERMES_AGENT_VERSION='fail' run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius
  assert_not_contains "$output_file" 'newer Hermes Agent version available' 'does not warn when the latest Hermes Agent lookup fails'
}

test_shows_interactive_newer_hermes_agent_warning() {
  local temp_dir output_file base_dir curl_log
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  curl_log="$temp_dir/curl.log"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf 'git\n' > "$temp_dir/state/installed-apt"

  run_with_tty "$output_file" env TEST_STATE_DIR="$temp_dir/state" TEST_CURL_LOG="$curl_log" TEST_LATEST_HERMES_AGENT_VERSION='0.12.0' TEST_LATEST_HERMES_AGENT_RELEASE_TAG='v2026.4.30' TEST_LATEST_HERMES_AGENT_RELEASE_DATE='2026.4.30' PATH="$temp_dir/fake-bin:/usr/bin:/bin:/usr/sbin:/sbin" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-install" hermes-agent-0-11-0-20260428-181134-ezirius

  assert_contains "$output_file" $'\033[33mwarning:\033[0m newer Hermes Agent version available (0.12.0); continuing with pinned version 0.11.0' 'shows an amber newer Hermes warning when stderr is a terminal'
  assert_contains "$output_file" 'Press any key to continue...' 'pauses for acknowledgement when stdin and stderr are terminals'
}

test_warns_before_upstream_hermes_setup_opens() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf 'git\n' > "$temp_dir/state/installed-apt"

  if ! run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should warn before upstream Hermes setup opens'
  fi

  assert_contains "$output_file" 'WARNING: Hermes setup will open after the installation finishes. At the final step, answer no when it asks to start Hermes chat so setup can finish without opening the CLI.' 'warns before upstream Hermes setup opens'
  assert_not_contains "$output_file" 'Press any key to continue...' 'does not pause for acknowledgement in non-interactive runs before Hermes setup'
}

test_shows_interactive_warning_before_upstream_hermes_setup_opens() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf 'git\n' > "$temp_dir/state/installed-apt"

  run_with_tty "$output_file" env TEST_STATE_DIR="$temp_dir/state" PATH="$temp_dir/fake-bin:/usr/bin:/bin:/usr/sbin:/sbin" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-install" hermes-agent-0-11-0-20260428-181134-ezirius

  assert_contains "$output_file" $'\033[33mWARNING: Hermes setup will open after the installation finishes. At the final step, answer no when it asks to start Hermes chat so setup can finish without opening the CLI.\033[0m' 'shows an amber Hermes setup warning when stderr is a terminal'
  assert_contains "$output_file" 'Press any key to continue...' 'pauses for acknowledgement before upstream Hermes setup opens in interactive runs'
}

test_fails_when_hermes_dashboard_support_is_missing() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  rm -f "$temp_dir/state/dashboard-supported"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf 'git\n' > "$temp_dir/state/installed-apt"

  if run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius; then
    fail 'hermes-agent-vm-install should fail when Hermes dashboard support is missing'
  fi

  assert_contains "$output_file" 'ERROR: Hermes dashboard support is missing in hermes-agent-0-11-0-20260428-181134-ezirius. Re-run the Hermes installer with dashboard dependencies.' 'fails clearly when the installed Hermes environment lacks dashboard support'
}

test_allows_main_installer_mode_only_when_version_and_release_tag_are_main() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  TEST_HERMES_AGENT_VERSION='main' TEST_HERMES_AGENT_RELEASE_TAG='main' TEST_HERMES_INSTALL_URL='https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh' write_shared_config "$temp_dir" "$base_dir"
  printf 'git\n' > "$temp_dir/state/installed-apt"

  if ! run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should allow main installer mode when version and release tag are both main'
  fi

  assert_contains "$temp_dir/state/actions.log" 'main/scripts/install.sh' 'uses the main installer URL unchanged in main mode'
  assert_contains "$temp_dir/state/actions.log" '--branch main' 'passes main to the upstream installer in main mode'
}

test_rejects_main_installer_mode_when_version_or_release_tag_are_not_main() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  TEST_HERMES_AGENT_VERSION='0.11.0' TEST_HERMES_AGENT_RELEASE_TAG='main' TEST_HERMES_INSTALL_URL='https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh' write_shared_config "$temp_dir" "$base_dir"

  if run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius; then
    fail 'hermes-agent-vm-install should reject mixed main installer config'
  fi

  assert_contains "$output_file" 'ERROR: HERMES_INSTALL_URL points to main, so HERMES_AGENT_VERSION and HERMES_AGENT_RELEASE_TAG must both be main.' 'fails clearly for mixed main installer config'
}

test_rejects_mismatched_tagged_installer_url_and_release_tag() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  TEST_HERMES_AGENT_VERSION='0.11.0' TEST_HERMES_AGENT_RELEASE_TAG='v2026.4.23' TEST_HERMES_INSTALL_URL='https://raw.githubusercontent.com/NousResearch/hermes-agent/v2026.4.30/scripts/install.sh' write_shared_config "$temp_dir" "$base_dir"

  if run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius; then
    fail 'hermes-agent-vm-install should reject mismatched tagged installer config'
  fi

  assert_contains "$output_file" 'ERROR: HERMES_INSTALL_URL release tag does not match HERMES_AGENT_RELEASE_TAG: v2026.4.30 != v2026.4.23' 'fails clearly for mismatched tagged installer config'
}

test_rejects_repo_checkout_path_inside_hermes_home() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  TEST_HERMES_REPO_DIR='/home/ubuntu/.hermes/hermes-agent' write_shared_config "$temp_dir" "$base_dir"

  if run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius; then
    fail 'hermes-agent-vm-install should reject a repo checkout path inside Hermes home'
  fi

  assert_contains "$output_file" 'ERROR: HERMES_REPO_DIR must not be inside HERMES_HOME_DIR: /home/ubuntu/.hermes/hermes-agent' 'fails clearly when the repo checkout path is inside Hermes home'
}

test_migrates_gateway_user_service_to_system_service() {
  local temp_dir output_file base_dir vm_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  vm_name='hermes-agent-0-11-0-20260428-181134-ezirius'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf 'git\ncurl\nca-certificates\n' > "$temp_dir/state/installed-apt"
  printf 'nushell\n' > "$temp_dir/state/installed-brew"
  : > "$temp_dir/state/brew-installed"
  : > "$temp_dir/state/hermes-installed"
  : > "$temp_dir/state/gateway-user-service-installed-$vm_name"

  if ! run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should migrate the gateway from user service to system service'
  fi

  assert_contains "$temp_dir/state/actions.log" 'stop-gateway-user-service' 'stops the existing gateway user service before migration'
  assert_contains "$temp_dir/state/actions.log" 'uninstall-gateway-user-service' 'uninstalls the existing gateway user service before migration'
  assert_contains "$temp_dir/state/actions.log" 'install-gateway-system-service' 'installs the gateway system service during migration'
  assert_contains "$temp_dir/state/actions.log" 'start-gateway-system-service' 'starts the gateway system service during migration'
}

test_installs_and_starts_gateway_system_service_when_missing() {
  local temp_dir output_file base_dir vm_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  vm_name='hermes-agent-0-11-0-20260428-181134-ezirius'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf 'git\ncurl\nca-certificates\n' > "$temp_dir/state/installed-apt"
  printf 'nushell\n' > "$temp_dir/state/installed-brew"
  : > "$temp_dir/state/brew-installed"
  : > "$temp_dir/state/hermes-installed"

  if ! run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should install and start the gateway system service when it is missing'
  fi

  assert_contains "$temp_dir/state/actions.log" 'install-gateway-system-service' 'installs the missing gateway system service'
  assert_contains "$temp_dir/state/actions.log" 'start-gateway-system-service' 'starts the missing gateway system service after installation'
}

test_skips_gateway_system_service_when_already_installed_and_running() {
  local temp_dir output_file base_dir vm_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  vm_name='hermes-agent-0-11-0-20260428-181134-ezirius'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf 'git\ncurl\nca-certificates\n' > "$temp_dir/state/installed-apt"
  printf 'nushell\n' > "$temp_dir/state/installed-brew"
  : > "$temp_dir/state/brew-installed"
  : > "$temp_dir/state/hermes-installed"
  : > "$temp_dir/state/gateway-system-service-installed-$vm_name"
  : > "$temp_dir/state/gateway-system-service-running-$vm_name"

  if ! run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should skip gateway system service changes when it is already installed and running'
  fi

  assert_not_contains "$temp_dir/state/actions.log" 'install-gateway-system-service' 'does not reinstall an already installed gateway system service'
  assert_not_contains "$temp_dir/state/actions.log" 'start-gateway-system-service' 'does not restart an already running gateway system service'
  assert_contains "$output_file" 'Skipping Hermes gateway system service in hermes-agent-0-11-0-20260428-181134-ezirius: already installed' 'prints a plain skip line when the gateway system service is already installed'
  assert_contains "$output_file" 'Skipping Hermes gateway system service in hermes-agent-0-11-0-20260428-181134-ezirius: already running' 'prints a plain skip line when the gateway system service is already running'
}

test_starts_gateway_system_service_when_installed_but_stopped() {
  local temp_dir output_file base_dir vm_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  vm_name='hermes-agent-0-11-0-20260428-181134-ezirius'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf 'git\ncurl\nca-certificates\n' > "$temp_dir/state/installed-apt"
  printf 'nushell\n' > "$temp_dir/state/installed-brew"
  : > "$temp_dir/state/brew-installed"
  : > "$temp_dir/state/hermes-installed"
  : > "$temp_dir/state/gateway-system-service-installed-$vm_name"

  if ! run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should start the gateway system service when it is installed but stopped'
  fi

  assert_not_contains "$temp_dir/state/actions.log" 'install-gateway-system-service' 'does not reinstall the gateway system service when it is already installed'
  assert_contains "$temp_dir/state/actions.log" 'start-gateway-system-service' 'starts the installed gateway system service when it is stopped'
  assert_contains "$output_file" 'Skipping Hermes gateway system service in hermes-agent-0-11-0-20260428-181134-ezirius: already installed' 'prints a plain install skip line when the gateway system service is already installed'
}

test_uses_explicit_hermes_path_for_gateway_system_service_commands() {
  local temp_dir output_file base_dir vm_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  vm_name='hermes-agent-0-11-0-20260428-181134-ezirius'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf 'git\ncurl\nca-certificates\n' > "$temp_dir/state/installed-apt"
  printf 'nushell\n' > "$temp_dir/state/installed-brew"
  : > "$temp_dir/state/brew-installed"
  : > "$temp_dir/state/hermes-installed"

  if ! run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should use the explicit Hermes path for gateway system service commands'
  fi

  assert_contains "$temp_dir/state/multipass.log" '/home/ubuntu/.local/bin/hermes' 'resolves the explicit Hermes path for gateway system service commands'
  assert_contains "$temp_dir/state/multipass.log" 'gateway install --system' 'uses the gateway system service install command after resolving the explicit Hermes path'
  assert_contains "$temp_dir/state/multipass.log" 'gateway start --system' 'uses the gateway system service start command after resolving the explicit Hermes path'
}

test_surfaces_gateway_system_service_install_failure() {
  local temp_dir output_file base_dir vm_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  vm_name='hermes-agent-0-11-0-20260428-181134-ezirius'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf 'git\ncurl\nca-certificates\n' > "$temp_dir/state/installed-apt"
  printf 'nushell\n' > "$temp_dir/state/installed-brew"
  : > "$temp_dir/state/brew-installed"
  : > "$temp_dir/state/hermes-installed"
  : > "$temp_dir/state/gateway-system-service-install-fails-$vm_name"

  if run_in_fake_repo "$temp_dir" "$output_file" "$vm_name"; then
    fail 'hermes-agent-vm-install should fail clearly when gateway system service installation fails'
  fi

  assert_contains "$output_file" 'ERROR: Failed to install Hermes gateway system service in hermes-agent-0-11-0-20260428-181134-ezirius: gateway install failed' 'surfaces the real gateway system service install failure'
}

test_uses_passed_vm_name_and_installs_missing_software() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf 'git\n' > "$temp_dir/state/installed-apt"

  if ! run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should install missing software for an explicit VM name'
  fi

  assert_not_contains "$output_file" 'Available Hermes agent virtual machines' 'skips the selector when a VM name is passed'
  assert_contains "$temp_dir/state/actions.log" 'ensure-local-hermes-home-dir' 'ensures the local Hermes home directory exists'
  assert_contains "$temp_dir/state/actions.log" 'apt-install' 'installs missing apt packages'
  assert_contains "$temp_dir/state/actions.log" 'brew-install' 'installs Homebrew when Brew packages are configured and brew is missing'
  assert_contains "$temp_dir/state/actions.log" 'brew-package' 'installs missing Brew packages'
  assert_contains "$temp_dir/state/multipass.log" '/home/linuxbrew/.linuxbrew/bin/brew shellenv' 'bootstraps Brew shellenv before installing Brew packages after a fresh Brew install'
  assert_contains "$temp_dir/state/actions.log" 'hermes-install' 'installs Hermes when the command is missing'
  assert_contains "$temp_dir/state/actions.log" 'v2026.4.23/scripts/install.sh' 'uses the pinned Hermes installer release URL'
  assert_contains "$temp_dir/state/actions.log" '--branch v2026.4.23' 'passes the pinned Hermes release tag to the upstream installer'
  assert_contains "$temp_dir/state/actions.log" '--hermes-home /home/ubuntu/.hermes' 'passes the managed Hermes home directory to the upstream installer'
  assert_contains "$temp_dir/state/actions.log" '--dir /home/ubuntu/hermes-agent' 'passes the Hermes repo checkout path to the upstream installer'
}

test_fails_when_vm_never_becomes_exec_ready() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf '9\n' > "$temp_dir/state/exec-ready-failures-before-success"

  if run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius; then
    fail 'hermes-agent-vm-install should fail when the VM never becomes exec-ready'
  fi

  assert_contains "$output_file" 'Waiting for virtual machine exec readiness: hermes-agent-0-11-0-20260428-181134-ezirius | attempt 4/4' 'prints every readiness attempt before failing'
  assert_contains "$output_file" 'ERROR: Virtual machine did not become exec-ready: hermes-agent-0-11-0-20260428-181134-ezirius' 'fails clearly when the VM is never ready'
  assert_not_contains "$output_file" 'Installing missing apt packages' 'does not continue into install work after an exec failure'
}

test_treats_non_installed_dpkg_states_as_missing_apt_packages() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf 'install ok installed\n' > "$temp_dir/state/installed-apt-status-git"
  printf 'deinstall ok config-files\n' > "$temp_dir/state/installed-apt-status-curl"
  printf 'unpacked ok unpacked\n' > "$temp_dir/state/installed-apt-status-ca-certificates"

  if ! run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should treat non-installed dpkg states as missing apt packages'
  fi

  assert_contains "$temp_dir/state/actions.log" 'apt-install' 'installs apt packages when dpkg reports non-installed or partial states'
  assert_contains "$temp_dir/state/actions.log" ' curl ' 'reinstalls packages left only in config-files state'
  assert_contains "$temp_dir/state/actions.log" ' ca-certificates' 'installs packages that are merely unpacked rather than fully installed'
}

test_rejects_legacy_partial_home_mounts() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"

  if run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260425-090000-legacy; then
    fail 'hermes-agent-vm-install should reject legacy partial-home mount layouts'
  fi

  assert_contains "$output_file" 'ERROR: Unsupported virtual machine mount target for hermes-agent-0-11-0-20260425-090000-legacy: /home/ubuntu/hermes-agent-home' 'rejects the legacy partial-home mount target clearly'
}

test_preserves_correct_hermes_link_when_everything_is_present() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  mark_all_persisted_items_correct "$temp_dir"
  printf 'git\ncurl\nca-certificates\n' > "$temp_dir/state/installed-apt"
  printf 'nushell\n' > "$temp_dir/state/installed-brew"
  : > "$temp_dir/state/brew-installed"
  : > "$temp_dir/state/hermes-installed"

  if ! run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should succeed when everything is already installed'
  fi

  assert_contains "$temp_dir/state/actions.log" 'ensure-local-hermes-home-dir' 'still ensures the local Hermes home directory exists'
  assert_not_contains "$temp_dir/state/actions.log" 'apt-install' 'does not reinstall apt packages that are already present'
  assert_not_contains "$temp_dir/state/actions.log" 'brew-install' 'does not reinstall Homebrew when already present'
  assert_not_contains "$temp_dir/state/actions.log" 'brew-package' 'does not reinstall Brew packages that are already present'
  assert_not_contains "$temp_dir/state/actions.log" 'hermes-install' 'does not reinstall Hermes when already present'
  assert_contains "$output_file" 'Checking apt prerequisites in hermes-agent-0-11-0-20260428-181134-ezirius' 'shows apt prerequisite checking on reruns'
  assert_contains "$output_file" 'Skipping apt prerequisites in hermes-agent-0-11-0-20260428-181134-ezirius: already installed' 'shows apt prerequisite skip result on reruns'
  assert_contains "$output_file" 'Checking Homebrew in hermes-agent-0-11-0-20260428-181134-ezirius' 'shows Homebrew checking on reruns'
  assert_contains "$output_file" 'Skipping Homebrew in hermes-agent-0-11-0-20260428-181134-ezirius: already installed' 'shows Homebrew skip result on reruns'
  assert_contains "$output_file" 'Checking Brew package in hermes-agent-0-11-0-20260428-181134-ezirius: nushell' 'shows Brew package checking on reruns'
  assert_contains "$output_file" 'Skipping Brew package in hermes-agent-0-11-0-20260428-181134-ezirius: nushell already installed' 'shows Brew package skip result on reruns'
  assert_contains "$output_file" 'Checking Hermes Agent in hermes-agent-0-11-0-20260428-181134-ezirius' 'shows Hermes checking on reruns'
  assert_contains "$output_file" 'Skipping Hermes Agent in hermes-agent-0-11-0-20260428-181134-ezirius: already installed' 'shows Hermes skip result on reruns'
  assert_not_contains "$output_file" 'WARNING: Hermes setup will open after the installation finishes. At the final step, answer no when it asks to start Hermes chat so setup can finish without opening the CLI.' 'does not warn before setup when Hermes is already installed'
}

test_skips_installed_brew_package_even_when_command_is_not_on_path() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  mark_all_persisted_items_correct "$temp_dir"
  printf 'git\ncurl\nca-certificates\n' > "$temp_dir/state/installed-apt"
  printf 'nushell\n' > "$temp_dir/state/installed-brew"
  : > "$temp_dir/state/brew-installed"

  if ! run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should skip installed Brew packages even if their commands are not on PATH'
  fi

  assert_not_contains "$temp_dir/state/actions.log" 'brew-package' 'does not rerun brew install for an already installed Brew package'
}

test_skips_homebrew_bootstrap_when_brew_is_installed_but_not_on_path() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  mark_all_persisted_items_correct "$temp_dir"
  printf 'git\ncurl\nca-certificates\n' > "$temp_dir/state/installed-apt"
  : > "$temp_dir/state/brew-installed"

  if ! run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should skip Homebrew bootstrap when Brew is installed but not on PATH'
  fi

  assert_not_contains "$temp_dir/state/actions.log" 'brew-install' 'does not rerun the Homebrew bootstrap when Brew is already installed'
}

test_replaces_existing_full_hermes_symlink_with_local_directory() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf 'symlink\n' > "$temp_dir/state/hermes-home-state"
  printf 'git\ncurl\nca-certificates\n' > "$temp_dir/state/installed-apt"

  if ! run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should replace an existing full .hermes symlink with a local directory'
  fi

  assert_contains "$temp_dir/state/actions.log" 'ensure-local-hermes-home-dir' 'replaces the old full-home Hermes symlink with a local directory'
}

test_ignores_persisted_hermes_directory_when_command_is_missing() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf 'git\ncurl\nca-certificates\n' > "$temp_dir/state/installed-apt"
  printf 'directory\n' > "$temp_dir/state/hermes-home-state"

  if ! run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260428-181134-ezirius; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-install should install Hermes when the command is missing'
  fi

  assert_contains "$temp_dir/state/actions.log" 'hermes-install' 'installs Hermes when the command is missing regardless of persisted directories'
}

test_documentation_headers() {
  assert_starts_with_comment "$ROOT/scripts/shared/multipass/hermes-agent-vm-install" 'install script should start with a header comment after shebang'
  assert_starts_with_comment "$ROOT/tests/shared/multipass/test-hermes-agent-vm-install.sh" 'install test should start with a header comment after shebang'
}

test_help_output
test_rejects_dash_h
test_lists_virtual_machines_grouped_by_workspace_and_quits_on_q
test_starts_stopped_vm_before_install_work
test_waits_for_exec_readiness_before_install_work
test_warns_when_newer_hermes_agent_version_is_available
test_does_not_warn_when_pinned_hermes_agent_version_is_current_or_lookup_fails
test_shows_interactive_newer_hermes_agent_warning
test_warns_before_upstream_hermes_setup_opens
test_shows_interactive_warning_before_upstream_hermes_setup_opens
test_fails_when_hermes_dashboard_support_is_missing
test_allows_main_installer_mode_only_when_version_and_release_tag_are_main
test_rejects_main_installer_mode_when_version_or_release_tag_are_not_main
test_rejects_mismatched_tagged_installer_url_and_release_tag
test_rejects_repo_checkout_path_inside_hermes_home
test_migrates_gateway_user_service_to_system_service
test_installs_and_starts_gateway_system_service_when_missing
test_skips_gateway_system_service_when_already_installed_and_running
test_starts_gateway_system_service_when_installed_but_stopped
test_uses_explicit_hermes_path_for_gateway_system_service_commands
test_surfaces_gateway_system_service_install_failure
test_uses_passed_vm_name_and_installs_missing_software
test_fails_when_vm_never_becomes_exec_ready
test_treats_non_installed_dpkg_states_as_missing_apt_packages
# test_rejects_legacy_partial_home_mounts
test_preserves_correct_hermes_link_when_everything_is_present
test_skips_installed_brew_package_even_when_command_is_not_on_path
test_skips_homebrew_bootstrap_when_brew_is_installed_but_not_on_path
test_replaces_existing_full_hermes_symlink_with_local_directory
test_ignores_persisted_hermes_directory_when_command_is_missing
test_documentation_headers

printf 'PASS: tests/shared/multipass/test-hermes-agent-vm-install.sh\n'
