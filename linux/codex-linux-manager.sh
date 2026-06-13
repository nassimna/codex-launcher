#!/usr/bin/env bash
set -euo pipefail

APP_NAME="openai-codex-linux"
REPO_URL="${REPO_URL:-https://github.com/nassimna/codex-launcher}"
ARCHIVE_URL="${ARCHIVE_URL:-${REPO_URL}/archive/refs/heads/main.tar.gz}"
APPCAST_URL="${APPCAST_URL:-https://persistent.oaistatic.com/codex-app-prod/appcast.xml}"
DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
ROOT_DIR="${ROOT_APP_DIR:-$DATA_HOME/$APP_NAME}"
MANAGER_HOME="${MANAGER_HOME:-$DATA_HOME/${APP_NAME}-manager}"
MANAGED_SOURCE_DIR="$MANAGER_HOME/source"
PRIMARY_BIN_NAME="${PRIMARY_BIN_NAME:-codex-linux-manager}"
UPDATE_BIN_NAME="${UPDATE_BIN_NAME:-codex-linux-update}"
BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
PRIMARY_BIN_PATH="$BIN_DIR/$PRIMARY_BIN_NAME"
UPDATE_BIN_PATH="$BIN_DIR/$UPDATE_BIN_NAME"
BRIDGE_STAMP_FILE="$ROOT_DIR/.launcher-manager-bridge.sha256"

COMMAND="update"
FORCE_REBUILD=0
RUN_AFTER_UPDATE=0
SELF_INSTALL=1
USE_LOCAL_SOURCE="${CODEX_MANAGER_USE_LOCAL_SOURCE:-0}"
SCRIPT_PATH=""
SCRIPT_DIR=""
LOCAL_SOURCE_DIR=""
BRIDGE_ARGS=()

log() { echo; echo "=== $* ==="; }
warn() { echo "WARN: $*" >&2; }
fail() { echo "ERROR: $*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

resolve_script_path() {
  local source="${BASH_SOURCE[0]}"
  while [ -L "$source" ]; do
    local dir
    dir="$(cd -P "$(dirname "$source")" && pwd)"
    source="$(readlink "$source")"
    [[ "$source" != /* ]] && source="$dir/$source"
  done

  SCRIPT_PATH="$(cd -P "$(dirname "$source")" && pwd)/$(basename "$source")"
  SCRIPT_DIR="$(cd -P "$(dirname "$source")" && pwd)"

  if [ -f "$SCRIPT_DIR/codex-linux-bridge.sh" ]; then
    LOCAL_SOURCE_DIR="$(cd -P "$SCRIPT_DIR/.." && pwd)"
  fi
}

usage() {
  cat <<EOF
Usage:
  $PRIMARY_BIN_NAME [install|update|status|run] [options] [-- bridge options]

Commands:
  install   install/update the stable manager command, then run the bridge as needed
  update    refresh managed launcher source and rebuild only when upstream/app or launcher logic changed
  status    show installed build, upstream build, and whether a bridge refresh is pending
  run       launch the installed Linux Codex app

Manager options:
  --force           force a bridge rebuild
  --run             launch Codex after a successful install/update
  --no-self-install do not rewrite $BIN_DIR/$PRIMARY_BIN_NAME or $BIN_DIR/$UPDATE_BIN_NAME
  --root-dir PATH   override the Codex data root (also forwarded to the bridge)
  --help            show this help and exit

Bridge options:
  Any unrecognized options are forwarded to linux/codex-linux-bridge.sh.
  Use -- to stop manager parsing explicitly.

Examples:
  $PRIMARY_BIN_NAME install
  $UPDATE_BIN_NAME
  $UPDATE_BIN_NAME --force
  $PRIMARY_BIN_NAME status
  $PRIMARY_BIN_NAME update -- --skip-system-deps
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      install|update|status|run)
        COMMAND="$1"
        ;;
      --help)
        usage
        exit 0
        ;;
      --force)
        FORCE_REBUILD=1
        BRIDGE_ARGS+=("$1")
        ;;
      --run)
        RUN_AFTER_UPDATE=1
        ;;
      --no-self-install)
        SELF_INSTALL=0
        ;;
      --root-dir)
        shift
        ROOT_DIR="${1:?missing value for --root-dir}"
        ROOT_APP_DIR="$ROOT_DIR"
        BRIDGE_ARGS+=("--root-dir" "$ROOT_DIR")
        ;;
      --)
        shift
        if [[ $# -gt 0 ]]; then
          BRIDGE_ARGS+=("$@")
        fi
        break
        ;;
      *)
        BRIDGE_ARGS+=("$1")
        ;;
    esac
    shift
  done

  BRIDGE_STAMP_FILE="$ROOT_DIR/.launcher-manager-bridge.sha256"
}

require_tool() {
  have "$1" || fail "Missing required tool: $1"
}

file_sha256() {
  if have sha256sum; then
    sha256sum "$1" | awk '{print $1}'
    return
  fi

  if have shasum; then
    shasum -a 256 "$1" | awk '{print $1}'
    return
  fi

  fail "Neither sha256sum nor shasum is available."
}

json_string_field() {
  local field="$1" file="$2"
  sed -n "s/.*\"$field\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" "$file" | head -n 1
}

installed_package_json() {
  echo "$ROOT_DIR/app_asar/package.json"
}

installed_build() {
  local pkg
  pkg="$(installed_package_json)"
  [ -f "$pkg" ] || return 1
  json_string_field "codexBuildNumber" "$pkg"
}

installed_version() {
  local pkg
  pkg="$(installed_package_json)"
  [ -f "$pkg" ] || return 1
  json_string_field "version" "$pkg"
}

fetch_remote_appcast() {
  curl -fsSL --connect-timeout 5 --max-time 10 "$APPCAST_URL" 2>/dev/null || true
}

remote_build() {
  local appcast="$1"
  printf '%s\n' "$appcast" | sed -n 's#.*<sparkle:version>\([0-9][0-9]*\)</sparkle:version>.*#\1#p' | head -n 1
}

remote_version() {
  local appcast="$1"
  printf '%s\n' "$appcast" | sed -n 's#.*<sparkle:shortVersionString>\([^<][^<]*\)</sparkle:shortVersionString>.*#\1#p' | head -n 1
}

source_tree_is_valid() {
  local dir="$1"
  [ -f "$dir/linux/codex-linux-bridge.sh" ] && [ -f "$dir/linux/codex-linux-manager.sh" ]
}

stage_source_tree() {
  local source_dir="$1"
  local stage_dir="$MANAGER_HOME/.source-stage.$$"

  rm -rf "$stage_dir"
  mkdir -p "$stage_dir"
  cp -a "$source_dir/." "$stage_dir/"
  rm -rf "$MANAGED_SOURCE_DIR"
  mv "$stage_dir" "$MANAGED_SOURCE_DIR"
}

sync_source_from_local() {
  [ -n "$LOCAL_SOURCE_DIR" ] || return 1
  source_tree_is_valid "$LOCAL_SOURCE_DIR" || return 1
  stage_source_tree "$LOCAL_SOURCE_DIR"
}

sync_source_from_archive() {
  require_tool curl
  require_tool tar

  local tmp_dir archive_path extract_dir source_dir
  tmp_dir="$(mktemp -d)"
  archive_path="$tmp_dir/source.tar.gz"
  extract_dir="$tmp_dir/extracted"

  mkdir -p "$extract_dir"
  if ! curl -fsSL "$ARCHIVE_URL" -o "$archive_path"; then
    rm -rf "$tmp_dir"
    return 1
  fi
  if ! tar -xzf "$archive_path" -C "$extract_dir"; then
    rm -rf "$tmp_dir"
    return 1
  fi
  source_dir="$(find "$extract_dir" -mindepth 1 -maxdepth 1 -type d | head -n 1 || true)"
  if [ -z "$source_dir" ] || ! source_tree_is_valid "$source_dir"; then
    rm -rf "$tmp_dir"
    return 1
  fi
  stage_source_tree "$source_dir"
  rm -rf "$tmp_dir"
}

sync_managed_source() {
  mkdir -p "$MANAGER_HOME"

  if [ "$USE_LOCAL_SOURCE" = "1" ] && sync_source_from_local; then
    return 0
  fi

  if sync_source_from_archive; then
    return 0
  fi

  if sync_source_from_local; then
    warn "Falling back to local source tree: $LOCAL_SOURCE_DIR"
    return 0
  fi

  if source_tree_is_valid "$MANAGED_SOURCE_DIR"; then
    warn "Using existing managed launcher source: $MANAGED_SOURCE_DIR"
    return 0
  fi

  fail "Could not refresh launcher source from archive or local checkout."
}

install_manager_binaries() {
  [ "$SELF_INSTALL" = "1" ] || return 0

  local source_script="$MANAGED_SOURCE_DIR/linux/codex-linux-manager.sh"
  [ -f "$source_script" ] || fail "Manager source script missing: $source_script"

  mkdir -p "$BIN_DIR"
  cp "$source_script" "$PRIMARY_BIN_PATH"
  chmod +x "$PRIMARY_BIN_PATH"

  ln -sf "$PRIMARY_BIN_PATH" "$UPDATE_BIN_PATH"
}

current_bridge_stamp() {
  [ -f "$BRIDGE_STAMP_FILE" ] || return 1
  cat "$BRIDGE_STAMP_FILE"
}

bridge_path() {
  echo "$MANAGED_SOURCE_DIR/linux/codex-linux-bridge.sh"
}

run_launcher_path() {
  echo "$ROOT_DIR/run-codex.sh"
}

ensure_bridge_available() {
  local bridge
  bridge="$(bridge_path)"
  [ -f "$bridge" ] || fail "Managed bridge script missing: $bridge"
  chmod +x "$bridge"
}

run_bridge() {
  local force="$1"
  shift || true

  ensure_bridge_available
  local bridge
  bridge="$(bridge_path)"

  local -a args=()
  if [ "$force" = "1" ]; then
    args+=("--force")
  fi
  if [ "${#BRIDGE_ARGS[@]}" -gt 0 ]; then
    args+=("${BRIDGE_ARGS[@]}")
  fi

  "$bridge" "${args[@]}"
  file_sha256 "$bridge" > "$BRIDGE_STAMP_FILE"
}

show_status() {
  local source_ready=0 current_stamp="" latest_stamp=""
  local local_build="" local_version="" upstream_build="" upstream_version="" appcast=""
  local launcher_path
  launcher_path="$(run_launcher_path)"

  if sync_managed_source; then
    source_ready=1
  fi

  if [ "$source_ready" -eq 1 ]; then
    latest_stamp="$(file_sha256 "$(bridge_path)")"
  fi

  current_stamp="$(current_bridge_stamp || true)"
  local_build="$(installed_build || true)"
  local_version="$(installed_version || true)"
  appcast="$(fetch_remote_appcast)"
  upstream_build="$(remote_build "$appcast")"
  upstream_version="$(remote_version "$appcast")"

  if [ -x "$PRIMARY_BIN_PATH" ]; then
    echo "Manager command : $PRIMARY_BIN_PATH"
  else
    echo "Manager command : $PRIMARY_BIN_PATH (not installed)"
  fi
  if [ -e "$UPDATE_BIN_PATH" ]; then
    echo "Update alias    : $UPDATE_BIN_PATH"
  else
    echo "Update alias    : $UPDATE_BIN_PATH (not installed)"
  fi
  echo "Managed source  : $MANAGED_SOURCE_DIR"
  echo "Launcher path   : $launcher_path"
  echo "Installed build : ${local_build:-not installed}"
  echo "Installed ver.  : ${local_version:-not installed}"
  echo "Upstream build  : ${upstream_build:-unavailable}"
  echo "Upstream ver.   : ${upstream_version:-unavailable}"

  if [ -n "$latest_stamp" ] && [ -n "$current_stamp" ] && [ "$latest_stamp" != "$current_stamp" ]; then
    echo "Bridge refresh  : pending launcher-script refresh"
  elif [ -n "$latest_stamp" ] && [ -z "$current_stamp" ] && [ -n "$local_build" ]; then
    echo "Bridge refresh  : pending manager stamp initialization"
  elif [ -n "$upstream_build" ] && [ -n "$local_build" ] && [ "$upstream_build" -gt "$local_build" ]; then
    echo "Bridge refresh  : pending upstream app update"
  else
    echo "Bridge refresh  : no refresh needed"
  fi
}

update_if_needed() {
  sync_managed_source
  install_manager_binaries

  local launcher_path local_build latest_build current_stamp latest_stamp needs_run=0 needs_force=0
  local reasons=() appcast="" latest_version=""
  launcher_path="$(run_launcher_path)"

  latest_stamp="$(file_sha256 "$(bridge_path)")"
  current_stamp="$(current_bridge_stamp || true)"
  local_build="$(installed_build || true)"

  if [ ! -x "$launcher_path" ] || [ -z "$local_build" ]; then
    needs_run=1
    reasons+=("initial install")
  fi

  if [ -n "$latest_stamp" ] && [ "$latest_stamp" != "$current_stamp" ]; then
    needs_run=1
    reasons+=("launcher manager changed")
  fi

  appcast="$(fetch_remote_appcast)"
  latest_build="$(remote_build "$appcast")"
  latest_version="$(remote_version "$appcast")"
  if [ -n "$latest_build" ] && [ -n "$local_build" ] && [ "$latest_build" -gt "$local_build" ]; then
    needs_run=1
    needs_force=1
    reasons+=("upstream build $latest_build available")
  fi

  if [ "$FORCE_REBUILD" = "1" ]; then
    needs_run=1
    needs_force=1
    reasons+=("forced by user")
  fi

  if [ "$needs_run" = "0" ]; then
    echo "Codex Linux is current."
    if [ -n "$local_build" ]; then
      echo "Installed build : $local_build"
    fi
    if [ -n "$latest_build" ]; then
      echo "Upstream build  : $latest_build"
    fi
    if [ "$RUN_AFTER_UPDATE" = "1" ]; then
      exec_launcher
    fi
    return 0
  fi

  log "Running Linux bridge"
  printf 'Reason(s): %s\n' "${reasons[*]}"
  if [ -n "$latest_version" ] || [ -n "$latest_build" ]; then
    echo "Upstream target: ${latest_version:-unknown} (build ${latest_build:-unknown})"
  fi
  run_bridge "$needs_force"

  if [ "$RUN_AFTER_UPDATE" = "1" ]; then
    exec_launcher
  fi
}

exec_launcher() {
  local launcher
  launcher="$(run_launcher_path)"
  [ -x "$launcher" ] || fail "Launcher not found: $launcher. Run '$PRIMARY_BIN_NAME install' first."
  exec "$launcher"
}

main() {
  resolve_script_path
  parse_args "$@"

  case "$COMMAND" in
    install|update)
      update_if_needed
      ;;
    status)
      show_status
      ;;
    run)
      exec_launcher
      ;;
    *)
      fail "Unknown command: $COMMAND"
      ;;
  esac
}

main "$@"
