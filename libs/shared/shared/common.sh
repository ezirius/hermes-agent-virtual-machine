#!/usr/bin/env bash

# Shared shell helpers for scripts that run on both macOS and Linux.
#
# This file intentionally keeps only generic helpers that are useful across
# multiple scripts. Script-specific workflow logic should remain in the
# calling script instead of drifting into the shared helper library too early.

## Color and error helpers

COLOR_GREEN=''
COLOR_AMBER=''
COLOR_RED=''
COLOR_RESET=''

if [[ -t 1 || -t 2 ]]; then
  COLOR_GREEN='\033[32m'
  COLOR_AMBER='\033[33m'
  COLOR_RED='\033[31m'
  COLOR_RESET='\033[0m'
fi

print_green() {
  printf '%b%s%b\n' "$COLOR_GREEN" "$1" "$COLOR_RESET"
}

print_amber() {
  printf '%b%s%b\n' "$COLOR_AMBER" "$1" "$COLOR_RESET"
}

print_red() {
  printf '%b%s%b\n' "$COLOR_RED" "$1" "$COLOR_RESET" >&2
}

print_warning() {
  if [[ -t 2 ]]; then
    printf '%bwarning:%b %s\n' "$COLOR_AMBER" "$COLOR_RESET" "$1" >&2
    return 0
  fi

  printf 'warning: %s\n' "$1" >&2
}

# Print a red error message and exit non-zero.
fail() {
  print_red "ERROR: $1"
  exit 1
}

# Print help text and exit successfully.
show_help() {
  printf '%s\n' "$1"
  exit 0
}

# Return success when the first argument is a standard help flag.
is_help_flag() {
  [[ "${1-}" == "-h" || "${1-}" == "--help" ]]
}

# Resolve one config file path relative to the repo root.
required_config_path() {
  local root_path="$1"
  local relative_path="$2"

  printf '%s/%s\n' "$root_path" "$relative_path"
}

# Load one required shell config file from the repo.
load_required_config() {
  local root_path="$1"
  local relative_path="$2"
  local config_path

  config_path="$(required_config_path "$root_path" "$relative_path")"
  [[ -f "$config_path" ]] || fail "Missing config file: $config_path"

  # shellcheck disable=SC1090
  source "$config_path"
}

# Fail when one required config value is unset or empty.
require_config_value() {
  local variable_name="$1"

  [[ -n "${!variable_name:-}" ]] || fail "Missing required config value: $variable_name"
}

require_numeric_config_value() {
  local variable_name="$1"

  [[ "${!variable_name:-}" =~ ^[0-9]+$ ]] || fail "Missing required numeric config value: $variable_name"
}

pause_for_interactive_warning() {
  local pressed_key

  if [[ -t 0 && -t 2 ]]; then
    printf 'Press any key to continue...' >&2
    IFS= read -r -n 1 -s pressed_key
    printf '\n' >&2
  fi
}

warn_before_hermes_setup_cli_choice() {
  if [[ -t 2 ]]; then
    printf '%b%s%b\n' "$COLOR_AMBER" 'WARNING: Hermes setup will open after the installation finishes. At the final step, answer no when it asks to start Hermes chat so setup can finish without opening the CLI.' "$COLOR_RESET" >&2
  else
    printf 'WARNING: Hermes setup will open after the installation finishes. At the final step, answer no when it asks to start Hermes chat so setup can finish without opening the CLI.\n' >&2
  fi

  pause_for_interactive_warning
}

curl_best_effort() {
  local url="$1"
  local connect_timeout_seconds="$2"
  local max_timeout_seconds="$3"

  if ! curl -fsSL --connect-timeout "$connect_timeout_seconds" --max-time "$max_timeout_seconds" "$url" 2>/dev/null; then
    printf '\n'
  fi
}

version_is_newer_than() {
  local candidate_version="$1"
  local pinned_version="$2"
  local candidate_major candidate_minor candidate_patch pinned_major pinned_minor pinned_patch

  IFS=. read -r candidate_major candidate_minor candidate_patch <<< "$candidate_version"
  IFS=. read -r pinned_major pinned_minor pinned_patch <<< "$pinned_version"

  (( candidate_major > pinned_major )) && return 0
  (( candidate_major < pinned_major )) && return 1
  (( candidate_minor > pinned_minor )) && return 0
  (( candidate_minor < pinned_minor )) && return 1
  (( candidate_patch > pinned_patch ))
}

two_part_version_is_newer_than() {
  local candidate_version="$1"
  local pinned_version="$2"
  local candidate_major candidate_minor pinned_major pinned_minor

  IFS=. read -r candidate_major candidate_minor <<< "$candidate_version"
  IFS=. read -r pinned_major pinned_minor <<< "$pinned_version"

  (( candidate_major > pinned_major )) && return 0
  (( candidate_major < pinned_major )) && return 1
  (( candidate_minor > pinned_minor ))
}

latest_hermes_agent_version() {
  local release_json latest_version name_regex

  require_config_value 'HERMES_RELEASE_API_URL'
  require_numeric_config_value 'HERMES_RELEASE_CONNECT_TIMEOUT_SECONDS'
  require_numeric_config_value 'HERMES_RELEASE_MAX_TIMEOUT_SECONDS'

  release_json="$(curl_best_effort "$HERMES_RELEASE_API_URL" "$HERMES_RELEASE_CONNECT_TIMEOUT_SECONDS" "$HERMES_RELEASE_MAX_TIMEOUT_SECONDS")"
  [[ -n "$release_json" ]] || return 0

  name_regex='"name"[[:space:]]*:[[:space:]]*"Hermes Agent v([0-9]+\.[0-9]+\.[0-9]+)[^"]*"'
  if [[ "$release_json" =~ $name_regex ]]; then
    latest_version="${BASH_REMATCH[1]}"
    printf '%s\n' "$latest_version"
    return 0
  fi

  printf '\n'
}

latest_ubuntu_lts_release() {
  local release_text line current_version latest_version version_regex

  require_config_value 'UBUNTU_LTS_RELEASE_API_URL'
  require_numeric_config_value 'UBUNTU_LTS_RELEASE_CONNECT_TIMEOUT_SECONDS'
  require_numeric_config_value 'UBUNTU_LTS_RELEASE_MAX_TIMEOUT_SECONDS'

  release_text="$(curl_best_effort "$UBUNTU_LTS_RELEASE_API_URL" "$UBUNTU_LTS_RELEASE_CONNECT_TIMEOUT_SECONDS" "$UBUNTU_LTS_RELEASE_MAX_TIMEOUT_SECONDS")"
  [[ -n "$release_text" ]] || return 0

  current_version=''
  latest_version=''
  version_regex='^([0-9]+\.[0-9]+)'

  while IFS= read -r line; do
    case "$line" in
      'Version: '*)
        current_version="${line#Version: }"
        if [[ "$current_version" =~ $version_regex ]]; then
          current_version="${BASH_REMATCH[1]}"
          latest_version="$current_version"
        else
          current_version=''
        fi
        ;;
      '')
        current_version=''
        ;;
    esac
  done <<< "$release_text"

  if [[ -n "$latest_version" ]]; then
    printf '%s\n' "$latest_version"
    return 0
  fi

  printf '\n'
}

warn_if_pinned_hermes_agent_version_is_stale() {
  local latest_version

  latest_version="$(latest_hermes_agent_version)"
  [[ -n "$latest_version" ]] || return 0
  [[ "$latest_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 0
  version_is_newer_than "$latest_version" "$HERMES_AGENT_VERSION" || return 0

  print_warning "newer Hermes Agent version available (${latest_version}); continuing with pinned version ${HERMES_AGENT_VERSION}"
  pause_for_interactive_warning
}

warn_if_pinned_ubuntu_lts_release_is_stale() {
  local latest_version

  latest_version="$(latest_ubuntu_lts_release)"
  [[ -n "$latest_version" ]] || return 0
  [[ "$latest_version" =~ ^[0-9]+\.[0-9]+$ ]] || return 0
  two_part_version_is_newer_than "$latest_version" "$UBUNTU_RELEASE" || return 0

  print_warning "newer Ubuntu LTS version available (${latest_version}); continuing with pinned version ${UBUNTU_RELEASE}"
  pause_for_interactive_warning
}

# Quote one value for safe reuse inside a bash -lc command string.
shell_quote() {
  printf '%q' "$1"
}

# Resolve the repository root from the path of a script inside
# scripts/<scope>/<application>/.
repo_root_from_script_path() {
  local script_path="$1"
  local script_dir

  script_dir="$(cd "$(dirname "$script_path")" && pwd)"
  cd "$script_dir/../../.." && pwd
}

# Map the runtime OS to the repository OS scope token.
detect_os() {
  case "$(uname -s)" in
    Darwin)
      printf 'macos\n'
      ;;
    Linux)
      printf 'linux\n'
      ;;
    *)
      fail "Unsupported OS: $(uname -s)"
      ;;
  esac
}

# Normalize host and username tokens to the repository filename contract.
normalize_name() {
  printf '%s' "$1" \
    | tr '[:upper:]' '[:lower:]' \
    | tr -c 'a-z0-9' '-' \
    | sed -E 's/^-+//; s/-+$//; s/-+/-/g'
}

# Detect the current host, trimming everything after the first dot.
detect_host() {
  local host_name

  host_name="$(hostname)"
  host_name="${host_name%%.*}"
  normalize_name "$host_name"
}

# Detect the current normalized username using whoami.
detect_username() {
  normalize_name "$(whoami)"
}

# Load Homebrew into PATH when installed in a standard prefix.
load_homebrew_shellenv() {
  if command -v brew >/dev/null 2>&1; then
    return 0
  fi

  if [[ "${HOMEBREW_SKIP_STANDARD_PREFIX_SHELLENV:-0}" == "1" ]]; then
    return 0
  fi

  if [[ -x /opt/homebrew/bin/brew ]]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
  elif [[ -x /usr/local/bin/brew ]]; then
    eval "$(/usr/local/bin/brew shellenv)"
  fi
}

# Return the current South Africa date for activity logging.
current_sa_date() {
  TZ='Africa/Johannesburg' date '+%Y%m%d'
}

# Return the current South Africa time for activity logging.
current_sa_time() {
  TZ='Africa/Johannesburg' date '+%H%M%S'
}

# Build the activity log file path for one OS and normalized host.
activity_log_file_path() {
  local root_path="$1"
  local os_name="$2"
  local host_name="$3"

  printf '%s/logs/%s/shared/installations-and-configurations-%s.csv\n' "$root_path" "$os_name" "$host_name"
}

# Create the activity log file and header when it does not yet exist.
ensure_activity_log_file() {
  local log_file_path="$1"
  local log_dir

  log_dir="$(dirname "$log_file_path")"
  mkdir -p "$log_dir"

  if [[ ! -f "$log_file_path" ]]; then
    printf 'date,time,host,action,application,version\n' > "$log_file_path"
  fi
}

# Append one activity row to the shared CSV log.
append_activity_log_row() {
  local log_file_path="$1"
  local host_name="$2"
  local action_name="$3"
  local application_name="$4"
  local version_name="$5"

  ensure_activity_log_file "$log_file_path"
  printf '%s,%s,%s,%s,%s,%s\n' \
    "$(current_sa_date)" \
    "$(current_sa_time)" \
    "$host_name" \
    "$action_name" \
    "$application_name" \
    "$version_name" >> "$log_file_path"
}
