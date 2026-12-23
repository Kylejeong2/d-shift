#!/usr/bin/env bash
# Installs and runs D-Shift as a real app, built from this checkout.
#
#   ./scripts/app.sh install [prod|dev]     build, copy to the Applications folder, and open
#   ./scripts/app.sh open [prod|dev]        open it, replacing the other one if that is running
#   ./scripts/app.sh stop [prod|dev]        quit it
#   ./scripts/app.sh uninstall [prod|dev]   quit it and delete the app (memory, history, and API keys stay)
#
# prod is D-Shift.app and dev is "D-Shift Dev.app". They keep separate data and permissions, and only one runs at a
# time. Set INSTALL_DIR to install somewhere other than /Applications.
set -euo pipefail

cd "$(dirname "$0")/.."

usage() {
  sed -n '2,11s/^# \{0,1\}//p' scripts/app.sh
  exit 1
}

command="${1:-}"
bundle_flags=()
case "${2:-prod}" in
  prod) name="D-Shift" ;;
  dev) name="D-Shift Dev" bundle_flags=(--dev) ;;
  *) usage ;;
esac
# The full real path, so it matches how the running app was started.
app="$(cd "${INSTALL_DIR:-/Applications}" && pwd -P)/$name.app"

running_pids() {
  ps -axo pid=,comm= | while read -r pid path; do
    if [[ "$path" == "$app/Contents/MacOS/DShift" ]]; then echo "$pid"; fi
  done
}

stop_app() {
  local pid
  for pid in $(running_pids); do kill "$pid" 2>/dev/null || true; done
  for _ in {1..50}; do
    [[ -n "$(running_pids)" ]] || return 0
    sleep 0.1
  done
  echo "$name did not quit" >&2
  return 1
}

case "$command" in
  install)
    ARCHS="${ARCHS:-$(uname -m)}" ./scripts/bundle.sh ${bundle_flags[@]+"${bundle_flags[@]}"}
    stop_app
    rm -rf "$app"
    ditto "dist/$name.app" "$app"
    open "$app"
    echo "Installed and opened $app"
    ;;
  open) open "$app" ;;
  stop) stop_app ;;
  uninstall)
    stop_app
    rm -rf "$app"
    echo "Removed $app"
    ;;
  *) usage ;;
esac
