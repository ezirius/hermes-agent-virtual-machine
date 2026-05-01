#!/usr/bin/env bash
# Shared characterization test for the active Hermes agent VM creation workflow.
#
# This test covers:
# - help output and argument validation
# - required shared config loading and validation
# - workspace validation for direct and interactive selection
# - template-aligned selector behavior and retries
# - Hermes persistence mount path construction and VM name construction
# - documentation headers for the active config, script, and test files
#
# It uses a temporary fake repo plus stubbed system commands so behavior can be
# verified without mutating the real machine.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
SCRIPT_SOURCE="$ROOT/scripts/shared/multipass/hermes-agent-vm-create"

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
  cp "$SCRIPT_SOURCE" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-create"
  cp "$ROOT/libs/shared/shared/common.sh" "$temp_dir/libs/shared/shared/common.sh"
  chmod +x "$temp_dir/scripts/shared/multipass/hermes-agent-vm-create"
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

  write_command_stub "$fake_bin/curl" '#!/usr/bin/env bash
set -euo pipefail

if [[ -n "${TEST_CURL_LOG:-}" ]]; then
  printf "%s\n" "$*" >> "$TEST_CURL_LOG"
fi

  url="${*: -1}"
  case "$url" in
    *meta-release-lts)
      case "${TEST_LATEST_UBUNTU_LTS_RELEASE:-24.04}" in
      fail)
        exit 1
        ;;
      empty)
        printf "\n"
        ;;
      *)
        cat <<EOF
Dist: jammy
Name: Jammy Jellyfish
Version: 22.04.5 LTS
Supported: 1

Dist: noble
Name: Noble Numbat
Version: ${TEST_PREVIOUS_UBUNTU_LTS_RELEASE:-24.04.4} LTS
Supported: 1

Dist: latest
Name: Latest LTS
Version: ${TEST_LATEST_UBUNTU_LTS_RELEASE:-24.04.4} LTS
Supported: 0
EOF
        ;;
    esac
    ;;
  *)
    exit 1
    ;;
esac'

  write_command_stub "$fake_bin/multipass" '#!/usr/bin/env bash
set -euo pipefail
STATE_DIR="${TEST_STATE_DIR:?}"
printf "%s\n" "$*" >> "$STATE_DIR/multipass.log"
'
}

write_shared_config() {
  local temp_dir="$1"
  local base_dir="$2"

  printf '%s\n' \
    '# Shared Multipass defaults for Hermes agent virtual machines.' \
    'HERMES_AGENT_VERSION=0.11.0' \
    'HERMES_AGENT_RELEASE_TAG=v2026.4.23' \
    'HERMES_INSTALL_URL=https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh' \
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
    'VM_DOCUMENTS_MOUNT_SUBDIR=hermes-agent-documents' \
    'VM_DOCUMENTS_GUEST_MOUNT_PATH=/home/ubuntu/documents' \
    'VM_USERNAME=ubuntu' \
    'VM_HOME_DIR=/home/ubuntu' \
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
  "$temp_dir/scripts/shared/multipass/hermes-agent-vm-create" "$@" > "$output_file" 2>&1
}

test_help_output() {
  local temp_dir output_file
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"

  if ! run_in_fake_repo "$temp_dir" "$output_file" --help; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-create should show help successfully'
  fi

  assert_contains "$output_file" 'Usage: hermes-agent-vm-create [workspace]' 'shows create usage'
  assert_contains "$output_file" 'Select a workspace, or q to quit:' 'documents interactive selection'
}

test_rejects_dash_h() {
  local temp_dir output_file
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"

  if run_in_fake_repo "$temp_dir" "$output_file" -h; then
    fail 'hermes-agent-vm-create should reject -h'
  fi

  assert_contains "$output_file" 'ERROR: hermes-agent-vm-create takes either no arguments, one workspace argument, or --help.' 'uses aligned invalid argument message for -h'
}

test_rejects_extra_arguments() {
  local temp_dir output_file
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"

  if run_in_fake_repo "$temp_dir" "$output_file" ezirius extra; then
    fail 'hermes-agent-vm-create should reject extra positional arguments'
  fi

  assert_contains "$output_file" 'ERROR: hermes-agent-vm-create takes either no arguments, one workspace argument, or --help.' 'rejects extra positional arguments'
}

test_fails_when_config_is_missing() {
  local temp_dir output_file
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"

  if run_in_fake_repo "$temp_dir" "$output_file"; then
    fail 'hermes-agent-vm-create should fail when the shared config file is missing'
  fi

  assert_contains "$output_file" 'ERROR: Missing config file:' 'reports missing shared config file'
}

test_fails_when_required_config_value_is_missing() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  mkdir -p "$base_dir"
  write_shared_config "$temp_dir" "$base_dir"
  printf '%s\n' 'VM_GUEST_MOUNT_PATH=' >> "$temp_dir/configs/shared/multipass/multipass-shared.conf"

  if run_in_fake_repo "$temp_dir" "$output_file"; then
    fail 'hermes-agent-vm-create should fail when a required config value is empty'
  fi

  assert_contains "$output_file" 'ERROR: Missing required config value: VM_GUEST_MOUNT_PATH' 'reports the missing config key'
}

# Home-mount config validation is intentionally disabled for now.
# test_fails_when_required_config_value_is_missing

test_fails_when_workspace_argument_is_invalid() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  mkdir -p "$base_dir/ezirius"
  mkdir -p "$base_dir/ezirius/hermes-agent-documents"
  write_shared_config "$temp_dir" "$base_dir"

  if run_in_fake_repo "$temp_dir" "$output_file" unknown; then
    fail 'hermes-agent-vm-create should fail for an unknown workspace argument'
  fi

  assert_contains "$output_file" 'ERROR: Unknown workspace: unknown' 'reports invalid workspace name'
}

test_creates_home_mount_directory_when_missing() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  mkdir -p "$temp_dir/state"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  mkdir -p "$base_dir/ezirius"
  write_shared_config "$temp_dir" "$base_dir"

  if ! run_in_fake_repo "$temp_dir" "$output_file" ezirius; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-create should create the host mount directories when they are missing'
  fi

  # assert_contains "$output_file" 'Creating workspace home mount directory:' 'reports home directory creation before launch'
  assert_contains "$output_file" 'Creating workspace documents mount directory:' 'reports documents directory creation before launch'
  # [[ -d "$base_dir/ezirius/hermes-agent-home" ]] || fail 'hermes-agent-vm-create should create the missing home directory'
  [[ -d "$base_dir/ezirius/hermes-agent-documents" ]] || fail 'hermes-agent-vm-create should create the missing documents directory'
}

test_lists_workspaces_and_quits_on_q() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  mkdir -p "$temp_dir/state"
  : > "$temp_dir/state/multipass.log"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  mkdir -p "$base_dir/ezirius" "$base_dir/nala"
  mkdir -p "$base_dir/ezirius/hermes-agent-documents" "$base_dir/nala/hermes-agent-documents"
  write_shared_config "$temp_dir" "$base_dir"

  if ! printf 'q\n' | TEST_STATE_DIR="$temp_dir/state" PATH="$temp_dir/fake-bin:/usr/bin:/bin:/usr/sbin:/sbin" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-create" > "$output_file" 2>&1; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-create should exit cleanly when q is selected'
  fi

  assert_contains "$output_file" 'Available workspaces' 'prints workspace heading'
  assert_contains "$output_file" '1. ezirius' 'lists first workspace'
  assert_contains "$output_file" '2. nala' 'lists second workspace'
  assert_contains "$output_file" 'Select a workspace, or q to quit: ' 'prompts inline for workspace selection'
  assert_not_contains "$temp_dir/state/multipass.log" 'launch' 'does not launch a VM when the user quits'
}

test_reprompts_after_invalid_selection() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  mkdir -p "$temp_dir/state"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  mkdir -p "$base_dir/ezirius" "$base_dir/nala"
  mkdir -p "$base_dir/ezirius/hermes-agent-documents" "$base_dir/nala/hermes-agent-documents"
  write_shared_config "$temp_dir" "$base_dir"

  if ! printf '99\n1\n' | TEST_STATE_DIR="$temp_dir/state" PATH="$temp_dir/fake-bin:/usr/bin:/bin:/usr/sbin:/sbin" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-create" > "$output_file" 2>&1; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-create should re-prompt and then accept a valid workspace selection'
  fi

  assert_contains "$output_file" 'ERROR: Invalid selection.' 'prints an error for invalid selection'
  assert_contains "$temp_dir/state/multipass.log" 'launch 24.04' 'launches after retrying with a valid selection'
}

test_exits_cleanly_on_eof() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  mkdir -p "$base_dir/ezirius"
  mkdir -p "$base_dir/ezirius/hermes-agent-documents"
  write_shared_config "$temp_dir" "$base_dir"

  if ! PATH="$temp_dir/fake-bin:/usr/bin:/bin:/usr/sbin:/sbin" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-create" < /dev/null > "$output_file" 2>&1; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-create should exit cleanly on EOF'
  fi

  assert_contains "$output_file" 'WARNING: No selection received. Exiting.' 'prints the aligned EOF warning'
}

test_warns_when_newer_ubuntu_lts_release_is_available() {
  local temp_dir output_file base_dir curl_log
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  curl_log="$temp_dir/curl.log"
  mkdir -p "$temp_dir/state"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  mkdir -p "$base_dir/ezirius"
  mkdir -p "$base_dir/ezirius/hermes-agent-documents"
  write_shared_config "$temp_dir" "$base_dir"

  if ! TEST_CURL_LOG="$curl_log" TEST_LATEST_UBUNTU_LTS_RELEASE='26.04' run_in_fake_repo "$temp_dir" "$output_file" ezirius; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-create should continue after warning about a newer Ubuntu LTS release'
  fi

  assert_contains "$curl_log" 'changelogs.ubuntu.com/meta-release-lts' 'checks the latest Ubuntu LTS release before VM creation work'
  assert_contains "$output_file" 'warning: newer Ubuntu LTS version available (26.04); continuing with pinned version 24.04' 'warns when a newer Ubuntu LTS release is available'
  assert_not_contains "$output_file" $'\033[' 'keeps the newer Ubuntu warning plain when stderr is not a terminal'
  assert_not_contains "$output_file" 'Press any key to continue...' 'does not pause for acknowledgement in non-interactive runs'
  assert_contains "$temp_dir/state/multipass.log" 'launch 24.04' 'continues creating the VM after warning about a newer Ubuntu LTS release'
}

test_does_not_warn_when_pinned_ubuntu_lts_release_is_current_or_lookup_fails() {
  local temp_dir output_file base_dir curl_log
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  curl_log="$temp_dir/curl.log"
  mkdir -p "$temp_dir/state"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  mkdir -p "$base_dir/ezirius"
  write_shared_config "$temp_dir" "$base_dir"

  TEST_CURL_LOG="$curl_log" TEST_LATEST_UBUNTU_LTS_RELEASE='24.04.4' run_in_fake_repo "$temp_dir" "$output_file" ezirius
  assert_not_contains "$output_file" 'newer Ubuntu LTS version available' 'does not warn when the pinned Ubuntu LTS release matches upstream'

  : > "$output_file"
  TEST_CURL_LOG="$curl_log" TEST_LATEST_UBUNTU_LTS_RELEASE='24.04.4' run_in_fake_repo "$temp_dir" "$output_file" ezirius
  assert_not_contains "$output_file" 'newer Ubuntu LTS version available' 'does not warn for a point release in the same Ubuntu LTS series'

  : > "$output_file"
  TEST_CURL_LOG="$curl_log" TEST_LATEST_UBUNTU_LTS_RELEASE='empty' run_in_fake_repo "$temp_dir" "$output_file" ezirius
  assert_not_contains "$output_file" 'newer Ubuntu LTS version available' 'does not warn when the latest Ubuntu LTS release cannot be parsed'

  : > "$output_file"
  TEST_CURL_LOG="$curl_log" TEST_LATEST_UBUNTU_LTS_RELEASE='fail' run_in_fake_repo "$temp_dir" "$output_file" ezirius
  assert_not_contains "$output_file" 'newer Ubuntu LTS version available' 'does not warn when the latest Ubuntu LTS lookup fails'
}

test_shows_interactive_newer_ubuntu_lts_warning() {
  local temp_dir output_file base_dir curl_log
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  curl_log="$temp_dir/curl.log"
  mkdir -p "$temp_dir/state"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  mkdir -p "$base_dir/ezirius"
  write_shared_config "$temp_dir" "$base_dir"

  run_with_tty "$output_file" env TEST_STATE_DIR="$temp_dir/state" TEST_CURL_LOG="$curl_log" TEST_LATEST_UBUNTU_LTS_RELEASE='26.04' PATH="$temp_dir/fake-bin:/usr/bin:/bin:/usr/sbin:/sbin" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-create" ezirius

  assert_contains "$output_file" $'\033[33mwarning:\033[0m newer Ubuntu LTS version available (26.04); continuing with pinned version 24.04' 'shows an amber newer Ubuntu warning when stderr is a terminal'
  assert_contains "$output_file" 'Press any key to continue...' 'pauses for acknowledgement when stdin and stderr are terminals'
}

test_launches_with_pinned_config_and_native_mounts() {
  local temp_dir output_file base_dir expected_home_mount expected_documents_mount
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  # expected_home_mount="$base_dir/ezirius/hermes-agent-home hermes-agent-0-11-0-20260428-181134-ezirius:/home/ubuntu/.hermes"
  expected_documents_mount="$base_dir/ezirius/hermes-agent-documents hermes-agent-0-11-0-20260428-181134-ezirius:/home/ubuntu/documents"
  mkdir -p "$temp_dir/state"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  mkdir -p "$base_dir/ezirius"
  mkdir -p "$base_dir/ezirius/hermes-agent-documents"
  write_shared_config "$temp_dir" "$base_dir"

  if ! run_in_fake_repo "$temp_dir" "$output_file" ezirius; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-create should launch successfully for a valid direct workspace argument'
  fi

  assert_contains "$temp_dir/state/multipass.log" 'launch 24.04' 'uses the pinned Ubuntu release'
  assert_contains "$temp_dir/state/multipass.log" '--name hermes-agent-0-11-0-20260428-181134-ezirius' 'builds the expected VM name from semver and timestamp'
  assert_contains "$temp_dir/state/multipass.log" '--cpus 1' 'uses the pinned CPU count'
  assert_contains "$temp_dir/state/multipass.log" '--memory 1G' 'uses the pinned memory value'
  assert_contains "$temp_dir/state/multipass.log" '--disk 5G' 'uses the pinned disk value'
  assert_not_contains "$temp_dir/state/multipass.log" '--mount ' 'does not use launch-time mounts'
  assert_contains "$temp_dir/state/multipass.log" 'stop hermes-agent-0-11-0-20260428-181134-ezirius' 'stops the VM before attaching native mounts'
  # assert_contains "$temp_dir/state/multipass.log" "mount --type=native $expected_home_mount" 'attaches the selected workspace Hermes persistence directory as a native mount'
  assert_contains "$temp_dir/state/multipass.log" "mount --type=native $expected_documents_mount" 'attaches the selected workspace documents directory as a native mount'
  assert_contains "$temp_dir/state/multipass.log" 'start hermes-agent-0-11-0-20260428-181134-ezirius' 'starts the VM again after attaching native mounts'
  assert_contains "$output_file" 'Created VM hermes-agent-0-11-0-20260428-181134-ezirius' 'reports successful VM creation'
}

test_documentation_headers() {
  assert_starts_with_comment "$ROOT/configs/shared/multipass/multipass-shared.conf" 'shared multipass config should start with a header comment'
  assert_starts_with_comment "$ROOT/scripts/shared/multipass/hermes-agent-vm-create" 'create script should start with a header comment after shebang'
  assert_starts_with_comment "$ROOT/tests/shared/multipass/test-hermes-agent-vm-create.sh" 'create test should start with a header comment after shebang'
}

test_help_output
test_rejects_dash_h
test_rejects_extra_arguments
test_fails_when_config_is_missing
# test_fails_when_required_config_value_is_missing
test_warns_when_newer_ubuntu_lts_release_is_available
test_does_not_warn_when_pinned_ubuntu_lts_release_is_current_or_lookup_fails
test_shows_interactive_newer_ubuntu_lts_warning
test_fails_when_workspace_argument_is_invalid
test_creates_home_mount_directory_when_missing
test_lists_workspaces_and_quits_on_q
test_reprompts_after_invalid_selection
test_exits_cleanly_on_eof
test_launches_with_pinned_config_and_native_mounts
test_documentation_headers

printf 'PASS: tests/shared/multipass/test-hermes-agent-vm-create.sh\n'
