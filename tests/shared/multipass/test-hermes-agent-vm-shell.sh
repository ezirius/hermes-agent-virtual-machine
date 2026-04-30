#!/usr/bin/env bash
# Shared characterization test for the active Hermes agent VM shell workflow.
#
# This test covers:
# - help output and argument validation
# - workspace-grouped VM ordering
# - no-argument default Nushell launch
# - direct VM-name shell launch
# - explicit command plus arguments in a selected VM
# - invalid first argument treated as the command with interactive VM selection
# - stopped VM auto-start and exec readiness checks
# - documentation headers for the active shell script and test file

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
SCRIPT_SOURCE="$ROOT/scripts/shared/multipass/hermes-agent-vm-shell"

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
  cp "$SCRIPT_SOURCE" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-shell"
  cp "$ROOT/libs/shared/shared/common.sh" "$temp_dir/libs/shared/shared/common.sh"
  chmod +x "$temp_dir/scripts/shared/multipass/hermes-agent-vm-shell"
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

case "$1" in
  list)
    log_call "$*"
    printf 'Name,State,IPv4,Image\n'
    cat "$STATE_DIR/multipass-list.csv"
    ;;
  start)
    log_call "$*"
    record_vm_state "$2" Running
    ;;
  info)
    log_call "$*"
    printf 'Name: %s\n' "$2"
    printf 'Mounts: /host/%s/hermes-agent-home => /home/ubuntu/.hermes-agent-home\n' "$2"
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
      *'# open_default_nushell'*)
        printf 'open-nu\n' >> "$STATE_DIR/actions.log"
        ;;
      *"exec printf "*)
        printf 'run-command %s\n' "$command_text" >> "$STATE_DIR/actions.log"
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
VM_GUEST_MOUNT_PATH=/home/ubuntu/.hermes-agent-home
VM_EXEC_READY_MAX_ATTEMPTS=3
VM_EXEC_READY_SLEEP_SECONDS=0
VM_HOME_DIR=/home/ubuntu
EOF
}

setup_vm_state() {
  local temp_dir="$1"

  mkdir -p "$temp_dir/state"
  cat > "$temp_dir/state/multipass-list.csv" <<'EOF'
hermes-agent-0-11-0-20260430-115951-nala,Running,192.0.2.11,Ubuntu 24.04 LTS
hermes-agent-0-11-0-20260430-165606-ezirius,Running,192.0.2.10,Ubuntu 24.04 LTS
hermes-agent-0-11-0-20260430-110508-ezirius,Stopped,192.0.2.12,Ubuntu 24.04 LTS
EOF
  : > "$temp_dir/state/exec-ready-hermes-agent-0-11-0-20260430-115951-nala"
  : > "$temp_dir/state/exec-ready-hermes-agent-0-11-0-20260430-165606-ezirius"
  : > "$temp_dir/state/exec-ready-hermes-agent-0-11-0-20260430-110508-ezirius"
}

run_in_fake_repo() {
  local temp_dir="$1"
  local output_file="$2"
  shift 2

  TEST_STATE_DIR="$temp_dir/state" \
  PATH="$temp_dir/fake-bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  "$temp_dir/scripts/shared/multipass/hermes-agent-vm-shell" "$@" > "$output_file" 2>&1
}

test_prompts_in_alphabetical_workspace_order_and_opens_nushell() {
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

  if ! printf '2\n' | TEST_STATE_DIR="$temp_dir/state" PATH="$temp_dir/fake-bin:/usr/bin:/bin:/usr/sbin:/sbin" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-shell" > "$output_file" 2>&1; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-shell should open Nushell after prompting for a VM'
  fi

  assert_contains "$output_file" $'ezirius\n1. hermes-agent-0-11-0-20260430-165606-ezirius | Running\n2. hermes-agent-0-11-0-20260430-110508-ezirius | Stopped\n\nnala\n3. hermes-agent-0-11-0-20260430-115951-nala | Running' 'lists workspaces alphabetically and VMs newest-to-oldest within each workspace'
  assert_contains "$temp_dir/state/actions.log" 'open-nu' 'opens Nushell when no command is provided'
}

test_uses_valid_vm_name_and_runs_command_with_args() {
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

  if ! run_in_fake_repo "$temp_dir" "$output_file" hermes-agent-0-11-0-20260430-165606-ezirius printf 'hello %s' world; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-shell should run an explicit command with arguments in the selected VM'
  fi

  assert_contains "$temp_dir/state/actions.log" 'run-command exec printf' 'passes the command through to the VM shell wrapper'
  assert_contains "$temp_dir/state/actions.log" 'world' 'passes all command arguments through to the VM shell wrapper'
  assert_not_contains "$output_file" 'Available Hermes agent virtual machines' 'does not prompt when a valid VM name is supplied explicitly'
}

test_treats_invalid_first_argument_as_command_and_starts_stopped_vm() {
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

  if ! printf '2\n' | TEST_STATE_DIR="$temp_dir/state" PATH="$temp_dir/fake-bin:/usr/bin:/bin:/usr/sbin:/sbin" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-shell" printf '%s %s' hello world > "$output_file" 2>&1; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-shell should treat an invalid first argument as the command and then prompt for the VM'
  fi

  assert_contains "$temp_dir/state/multipass.log" 'start hermes-agent-0-11-0-20260430-110508-ezirius' 'starts a stopped VM before running the command'
  assert_contains "$temp_dir/state/actions.log" 'run-command exec printf' 'runs the provided command after interactive VM selection'
  assert_contains "$temp_dir/state/actions.log" 'hello world' 'passes the command arguments after interactive VM selection'
}

test_help_and_documentation_headers() {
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

  run_in_fake_repo "$temp_dir" "$output_file" --help || fail 'hermes-agent-vm-shell --help should succeed'
  assert_contains "$output_file" 'Usage: hermes-agent-vm-shell [vm-name] [command] [args...]' 'shows the shell script usage output'
  assert_starts_with_comment "$temp_dir/scripts/shared/multipass/hermes-agent-vm-shell" 'shell script should start with a comment header'
  assert_starts_with_comment "$0" 'shell test should start with a comment header'
}

test_prompts_in_alphabetical_workspace_order_and_opens_nushell
test_uses_valid_vm_name_and_runs_command_with_args
test_treats_invalid_first_argument_as_command_and_starts_stopped_vm
test_help_and_documentation_headers

printf 'PASS: test-hermes-agent-vm-shell.sh\n'
