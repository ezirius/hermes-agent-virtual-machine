#!/usr/bin/env bash
# Shared characterization test for the active Hermes agent VM bootstrap workflow.
#
# This test covers:
# - help output and argument validation
# - workspace selection by direct argument or interactive selector
# - clean exits on q and EOF before create, install, or run work
# - create followed by install and run for the newest workspace VM by name timestamp
# - workspace-scoped VM resolution rather than unrelated newer VM names
# - documentation headers for the active bootstrap script and test file
#
# It uses a temporary fake repo plus stubbed system commands so behaviour can be
# verified without mutating the real machine.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
SCRIPT_SOURCE="$ROOT/scripts/shared/multipass/hermes-agent-vm-bootstrap"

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
  cp "$SCRIPT_SOURCE" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-bootstrap"
  cp "$ROOT/scripts/shared/multipass/hermes-agent-vm-create" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-create"
  cp "$ROOT/scripts/shared/multipass/hermes-agent-vm-install" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-install"
  cat > "$temp_dir/scripts/shared/multipass/hermes-agent-vm-run" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

printf 'run %s\n' "$1" >> "${TEST_STATE_DIR:?}/bootstrap.log"
EOF
  cp "$ROOT/libs/shared/shared/common.sh" "$temp_dir/libs/shared/shared/common.sh"
  chmod +x \
    "$temp_dir/scripts/shared/multipass/hermes-agent-vm-bootstrap" \
    "$temp_dir/scripts/shared/multipass/hermes-agent-vm-create" \
    "$temp_dir/scripts/shared/multipass/hermes-agent-vm-install" \
    "$temp_dir/scripts/shared/multipass/hermes-agent-vm-run"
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

url="${*: -1}"
case "$url" in
  *meta-release-lts)
    printf "Version: %s\n" "${TEST_LATEST_UBUNTU_LTS_RELEASE:-24.04}"
    ;;
  *api.github.com/repos/NousResearch/hermes-agent/releases/latest)
    printf '{"tag_name":"%s","name":"Hermes Agent v%s (%s)"}\n' "${TEST_LATEST_HERMES_AGENT_RELEASE_TAG:-v2026.4.23}" "${TEST_LATEST_HERMES_AGENT_VERSION:-0.11.0}" "${TEST_LATEST_HERMES_AGENT_RELEASE_DATE:-2026.4.23}"
    ;;
  *)
    exit 1
    ;;
esac
EOF
  chmod +x "$fake_bin/curl"

  write_command_stub "$fake_bin/multipass" '#!/usr/bin/env bash
set -euo pipefail

STATE_DIR="${TEST_STATE_DIR:?}"

log_call() {
  printf "%s\n" "$*" >> "$STATE_DIR/multipass.log"
}

package_is_installed() {
  local package_name="$1"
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
    printf "missing\n"
  fi
}

mark_persisted_item_state() {
  local item_name="$1"
  local state_name="$2"
  printf "%s\n" "$state_name" > "$STATE_DIR/persisted-${item_name//\//_}.state"
}

workspace_mount_source() {
  local workspace_name="$1"
  printf "%s/workspaces/%s/hermes-agent-home\n" "$STATE_DIR" "$workspace_name"
}

append_vm_record() {
  local vm_name="$1"
  local vm_state="$2"

  printf "%s,%s,192.0.2.10,Ubuntu 24.04 LTS\n" "$vm_name" "$vm_state" >> "$STATE_DIR/multipass-list.csv"
}

case "$1" in
  launch)
    log_call "$*"
    vm_name=""
    mount_source=""
    shift
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --name)
          vm_name="$2"
          shift 2
          ;;
        --mount)
          mount_source="$2"
          shift 2
          ;;
        *)
          shift
          ;;
      esac
    done
    [[ -n "$vm_name" ]] || exit 1
    printf "%s\n" "$mount_source" > "$STATE_DIR/last-launch-mount"
    append_vm_record "$vm_name" Running
    ;;
  list)
    log_call "$*"
    cat "$STATE_DIR/multipass-list.csv"
    ;;
  info)
    log_call "$*"
    vm_name="$2"
    if [[ "$vm_name" =~ ^hermes-agent-[0-9]+-[0-9]+-[0-9]+-[0-9]{8}-[0-9]{6}-(.+)$ ]]; then
      workspace_name="${BASH_REMATCH[1]}"
      cat <<INFOEOF
Name:           $vm_name
State:          Running
        Mounts:         $(workspace_mount_source "$workspace_name") => /home/ubuntu/.hermes
INFOEOF
    else
      exit 1
    fi
    ;;
  start)
    log_call "$*"
    ;;
  stop)
    log_call "$*"
    ;;
  mount)
    log_call "$*"
    ;;
  exec)
    vm_name="$2"
    shift 3
    cmd="$*"
    log_call "exec $vm_name -- $cmd"

    if [[ "$cmd" == "true" ]]; then
      exit 0
    fi

    case "$cmd" in
      *"fi install "*|*"fi list "*)
        printf "malformed brew shell command\n" >&2
        exit 1
        ;;
    esac

    cmd_header="$(printf "%s\n" "$cmd" | sed -n '1p')"

    case "$cmd" in
      *ensure_persist_root*)
        printf "persist-root\n" >> "$STATE_DIR/actions.log"
        ;;
      *ensure_local_hermes_home_dir*)
        printf "ensure-local-hermes-home-dir\n" >> "$STATE_DIR/actions.log"
        if [[ -f "$STATE_DIR/hermes-home-state" ]]; then
          case "$(<"$STATE_DIR/hermes-home-state")" in
            file)
              exit 1
              ;;
            symlink|missing|directory)
              printf "directory\n" > "$STATE_DIR/hermes-home-state"
              ;;
          esac
        else
          printf "directory\n" > "$STATE_DIR/hermes-home-state"
        fi
        ;;
      *check_persisted_hermes_file_link*|*check_persisted_hermes_dir_link*)
        item_name="${cmd_header##*link }"
        item_name="${item_name%% *}"
        [[ "$(persisted_item_state "$item_name")" == "correct" ]]
        ;;
      *check_persisted_hermes_path_exists*)
        item_name="${cmd_header##*exists }"
        item_name="${item_name%% *}"
        [[ "$(persisted_item_state "$item_name")" != "missing" ]]
        ;;
      *ensure_persisted_hermes_file_link*|*ensure_persisted_hermes_dir_link*)
        item_name="${cmd_header##*link }"
        item_name="${item_name%% *}"
        printf "ensure-persisted-link %s\n" "$item_name" >> "$STATE_DIR/actions.log"
        mark_persisted_item_state "$item_name" correct
        ;;
      *dpkg-query*)
        case "$cmd" in
          *" git "*) package_is_installed git ;;
          *" curl "*) package_is_installed curl ;;
          *" ca-certificates "*) package_is_installed ca-certificates ;;
          *) exit 1 ;;
        esac
        ;;
      *install_missing_apt_packages*)
        printf "apt-install %s\n" "$cmd" >> "$STATE_DIR/actions.log"
        ;;
      *check_brew_command*)
        command_is_installed brew
        ;;
      *install_homebrew*)
        : > "$STATE_DIR/brew-installed"
        printf "brew-install\n" >> "$STATE_DIR/actions.log"
        ;;
      *check_brew_package*)
        case "$cmd" in
          *"command -v nu"*|*"nu --version"*) command_is_installed nu ;;
          *" nushell "*) brew_package_is_installed nushell ;;
          *) exit 1 ;;
        esac
        ;;
      *install_brew_package*)
        printf "brew-package %s\n" "$cmd" >> "$STATE_DIR/actions.log"
        printf "nushell\n" >> "$STATE_DIR/installed-brew"
        ;;
      *check_hermes_command*)
        command_is_installed hermes
        ;;
      *install_hermes*)
        : > "$STATE_DIR/hermes-installed"
        printf "hermes-install\n" >> "$STATE_DIR/actions.log"
        ;;
      *)
        exit 0
        ;;
    esac
    ;;
  *)
    printf "unexpected multipass command: %s\n" "$*" >&2
    exit 1
    ;;
esac'
}

write_shared_config() {
  local temp_dir="$1"
  local base_dir="$2"

  printf '%s\n' \
    '# Shared Multipass defaults for Hermes agent virtual machines.' \
    'HERMES_AGENT_VERSION=0.11.0' \
    'HERMES_AGENT_RELEASE_TAG=v2026.4.23' \
    'HERMES_INSTALL_URL=https://raw.githubusercontent.com/NousResearch/hermes-agent/v2026.4.23/scripts/install.sh' \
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
    'VM_MOUNT_SUBDIR=hermes-agent-home' \
    'VM_GUEST_MOUNT_PATH=/home/ubuntu/.hermes' \
    'VM_DOCUMENTS_MOUNT_SUBDIR=hermes-agent-documents' \
    'VM_DOCUMENTS_GUEST_MOUNT_PATH=/home/ubuntu/documents' \
    'VM_USERNAME=ubuntu' \
    'VM_HOME_DIR=/home/ubuntu' \
    'HERMES_HOME_DIR=/home/ubuntu/.hermes' \
    'HERMES_REPO_DIR=/home/ubuntu/hermes-agent' \
    'HERMES_SESSIONS_DIR=/home/ubuntu/.local/state/hermes/sessions' \
    'VM_EXEC_READY_MAX_ATTEMPTS=4' \
    'VM_EXEC_READY_SLEEP_SECONDS=0' \
    "VM_APT_PREREQUISITES='git curl ca-certificates'" \
    "VM_BREW_PACKAGES='nushell'" \
    "VM_HOME_EMPTY_IGNORE_NAMES='.DS_Store .localized'" > "$temp_dir/configs/shared/multipass/multipass-shared.conf"
}

setup_vm_state() {
  local temp_dir="$1"

  mkdir -p "$temp_dir/state/workspaces"
  : > "$temp_dir/state/multipass.log"
  : > "$temp_dir/state/actions.log"
  : > "$temp_dir/state/bootstrap.log"
  : > "$temp_dir/state/installed-apt"
  : > "$temp_dir/state/installed-brew"
  printf 'missing\n' > "$temp_dir/state/hermes-home-state"
  cat > "$temp_dir/state/multipass-list.csv" <<'EOF'
Name,State,IPv4,Image
hermes-agent-0-11-0-20260427-221500-ezirius,Stopped,192.0.2.11,Ubuntu 24.04 LTS
hermes-agent-0-11-0-20260429-235959-nala,Running,192.0.2.12,Ubuntu 24.04 LTS
other-instance,Running,192.0.2.13,Ubuntu 24.04 LTS
EOF
}

run_in_fake_repo() {
  local temp_dir="$1"
  local output_file="$2"
  shift 2

  TEST_STATE_DIR="$temp_dir/state" \
  PATH="$temp_dir/fake-bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  "$temp_dir/scripts/shared/multipass/hermes-agent-vm-bootstrap" "$@" > "$output_file" 2>&1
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
    fail 'hermes-agent-vm-bootstrap should show help successfully'
  fi

  assert_contains "$output_file" 'Usage: hermes-agent-vm-bootstrap [workspace]' 'shows bootstrap usage'
  assert_contains "$output_file" 'The newest VM is selected by the South African date and time in the VM name.' 'documents timestamp-based bootstrap selection'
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
    fail 'hermes-agent-vm-bootstrap should reject -h'
  fi

  assert_contains "$output_file" 'ERROR: hermes-agent-vm-bootstrap takes either no arguments, one workspace argument, or --help.' 'rejects -h with the aligned message'
}

test_rejects_extra_arguments() {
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

  if run_in_fake_repo "$temp_dir" "$output_file" ezirius extra; then
    fail 'hermes-agent-vm-bootstrap should reject extra positional arguments'
  fi

  assert_contains "$output_file" 'ERROR: hermes-agent-vm-bootstrap takes either no arguments, one workspace argument, or --help.' 'rejects extra positional arguments'
}

test_fails_when_workspace_argument_is_invalid() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir/ezirius/hermes-agent-home" "$base_dir/ezirius/hermes-agent-documents"
  write_shared_config "$temp_dir" "$base_dir"

  if run_in_fake_repo "$temp_dir" "$output_file" unknown; then
    fail 'hermes-agent-vm-bootstrap should fail for an unknown workspace argument'
  fi

  assert_contains "$output_file" 'ERROR: Unknown workspace: unknown' 'reports invalid workspace names clearly'
}

test_lists_workspaces_and_quits_on_q() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir/ezirius/hermes-agent-home" "$base_dir/ezirius/hermes-agent-documents" "$base_dir/nala/hermes-agent-home" "$base_dir/nala/hermes-agent-documents"
  write_shared_config "$temp_dir" "$base_dir"

  if ! printf 'q\n' | TEST_STATE_DIR="$temp_dir/state" PATH="$temp_dir/fake-bin:/usr/bin:/bin:/usr/sbin:/sbin" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-bootstrap" > "$output_file" 2>&1; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-bootstrap should exit cleanly when q is selected'
  fi

  assert_contains "$output_file" 'Available workspaces' 'prints the workspace heading'
  assert_contains "$output_file" 'Select a workspace, or q to quit: ' 'prompts inline for workspace selection'
  assert_not_contains "$temp_dir/state/multipass.log" 'launch' 'does not create a VM when the user quits'
  assert_not_contains "$temp_dir/state/multipass.log" 'exec hermes-agent' 'does not start install work when the user quits'
  assert_not_contains "$temp_dir/state/bootstrap.log" 'run hermes-agent' 'does not start run work when the user quits'
}

test_exits_cleanly_on_eof() {
  local temp_dir output_file base_dir
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir/ezirius/hermes-agent-home"
  write_shared_config "$temp_dir" "$base_dir"

  if ! PATH="$temp_dir/fake-bin:/usr/bin:/bin:/usr/sbin:/sbin" TEST_STATE_DIR="$temp_dir/state" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-bootstrap" < /dev/null > "$output_file" 2>&1; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-bootstrap should exit cleanly on EOF'
  fi

  assert_contains "$output_file" 'WARNING: No selection received. Exiting.' 'prints the aligned EOF warning'
}

test_reprompts_and_bootstraps_selected_workspace() {
  local temp_dir output_file base_dir expected_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  expected_name='hermes-agent-0-11-0-20260428-181134-ezirius'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir/ezirius/hermes-agent-home" "$base_dir/nala/hermes-agent-home"
  mkdir -p "$temp_dir/state/workspaces/ezirius/hermes-agent-home" "$temp_dir/state/workspaces/nala/hermes-agent-home"
  write_shared_config "$temp_dir" "$base_dir"

  if ! printf '99\n1\n' | TEST_STATE_DIR="$temp_dir/state" PATH="$temp_dir/fake-bin:/usr/bin:/bin:/usr/sbin:/sbin" "$temp_dir/scripts/shared/multipass/hermes-agent-vm-bootstrap" > "$output_file" 2>&1; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-bootstrap should re-prompt and then bootstrap the selected workspace'
  fi

  assert_contains "$output_file" 'ERROR: Invalid selection.' 'prints an error for invalid selection'
  assert_contains "$output_file" "Created VM $expected_name" 'runs create for the selected workspace'
  assert_contains "$temp_dir/state/multipass.log" "launch 24.04 --name $expected_name" 'launches the expected timestamped workspace VM'
  assert_contains "$temp_dir/state/multipass.log" "list --format csv" 'lists virtual machines after creation to resolve the newest one'
  assert_contains "$temp_dir/state/multipass.log" "exec $expected_name -- true" 'installs into the resolved newest workspace VM'
  assert_contains "$temp_dir/state/actions.log" 'hermes-install' 'runs the install workflow after create'
  assert_contains "$temp_dir/state/multipass.log" 'v2026.4.23/scripts/install.sh' 'runs the tagged Hermes installer during bootstrap'
  assert_contains "$temp_dir/state/multipass.log" '--dir /home/ubuntu/hermes-agent' 'passes the Hermes repo checkout path during bootstrap install'
  assert_contains "$temp_dir/state/bootstrap.log" "run $expected_name" 'runs the resolved newest workspace VM after install'
}

test_uses_newest_vm_name_for_selected_workspace_only() {
  local temp_dir output_file base_dir expected_name older_name unrelated_name
  temp_dir="$(mktemp -d)"
  output_file="$temp_dir/output.log"
  base_dir="$temp_dir/workspaces"
  expected_name='hermes-agent-0-11-0-20260428-181134-ezirius'
  older_name='hermes-agent-0-11-0-20260427-221500-ezirius'
  unrelated_name='hermes-agent-0-11-0-20260429-235959-nala'
  trap 'rm -rf "$temp_dir"' RETURN
  make_fake_repo "$temp_dir"
  setup_common_stubs "$temp_dir"
  setup_vm_state "$temp_dir"
  mkdir -p "$base_dir/ezirius/hermes-agent-home" "$base_dir/nala/hermes-agent-home"
  mkdir -p "$temp_dir/state/workspaces/ezirius/hermes-agent-home" "$temp_dir/state/workspaces/nala/hermes-agent-home"
  write_shared_config "$temp_dir" "$base_dir"

  if ! run_in_fake_repo "$temp_dir" "$output_file" ezirius; then
    cat "$output_file" >&2
    fail 'hermes-agent-vm-bootstrap should create and install successfully for a direct workspace argument'
  fi

  assert_contains "$temp_dir/state/multipass.log" "launch 24.04 --name $expected_name" 'creates the expected South African timestamped VM name'
  assert_contains "$temp_dir/state/multipass.log" "exec $expected_name -- true" 'installs into the newest name-timestamped VM for the selected workspace'
  assert_not_contains "$temp_dir/state/multipass.log" "exec $older_name -- true" 'does not install into the older same-workspace VM'
  assert_not_contains "$temp_dir/state/multipass.log" "exec $unrelated_name -- true" 'does not install into a newer VM from another workspace'
  assert_contains "$temp_dir/state/bootstrap.log" "run $expected_name" 'runs the newest name-timestamped VM for the selected workspace after install'
}

test_documentation_headers() {
  assert_starts_with_comment "$ROOT/scripts/shared/multipass/hermes-agent-vm-bootstrap" 'bootstrap script should start with a header comment after shebang'
  assert_starts_with_comment "$ROOT/tests/shared/multipass/test-hermes-agent-vm-bootstrap.sh" 'bootstrap test should start with a header comment after shebang'
}

test_help_output
test_rejects_dash_h
test_rejects_extra_arguments
test_fails_when_workspace_argument_is_invalid
test_lists_workspaces_and_quits_on_q
test_exits_cleanly_on_eof
test_reprompts_and_bootstraps_selected_workspace
test_uses_newest_vm_name_for_selected_workspace_only
test_documentation_headers

printf 'PASS: tests/shared/multipass/test-hermes-agent-vm-bootstrap.sh\n'
