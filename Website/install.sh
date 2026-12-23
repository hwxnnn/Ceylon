#!/bin/sh
# Installs the latest release of Ceylon in Applications and opens it.
#   curl -fsSL https://ceylon.hwxnnn.com/install.sh | sh
set -eu

repo="https://github.com/hwxnnn/Ceylon"
app="/Applications/Ceylon.app"
bundle="com.hwxnnn.ceylon"
team="867PL24QLQ"

say() { printf '%s\n' "$1"; }
fail() { printf '❌ %s\n' "$1" >&2; exit 1; }
is_running() { pgrep -qxU "$(id -u)" Ceylon; }

# Asks Ceylon to quit normally, so it ends its session and restores the display.
quit_ceylon() {
  is_running || return 0
  say "Quitting Ceylon…"
  osascript -l JavaScript -e "ObjC.import('AppKit');
    \$.NSRunningApplication.runningApplicationsWithBundleIdentifier('$bundle').js.forEach(app => app.terminate)" >/dev/null 2>&1 || true
  tries=0
  while is_running; do
    tries=$((tries + 1))
    [ "$tries" -le 30 ] || fail "Ceylon is running and I can't quit it for some reason. Try force quitting it yourself."
    sleep 0.5
  done
}

cleanup() {
  status=$?
  # Puts the previous version back if replacing it didn't finish.
  if [ -d "$work/previous.app" ] && [ ! -d "$app" ]; then mv "$work/previous.app" "$app" || true; fi
  rm -rf "$work"
  exit "$status"
}

# Everything is in a function, so nothing runs if the script itself is cut off while downloading.
main() {
  [ "$(uname -s)" = Darwin ] || fail "Ceylon only supports macOS."
  version=$(sw_vers -productVersion)
  [ "${version%%.*}" -ge 14 ] || fail "Ceylon supports macOS 14 or later, but you're running macOS $version"
  [ "$(id -u)" -ne 0 ] || fail "Run this without sudo."
  [ -w /Applications ] || fail "This user cannot install Applications. Run this with a user with root permissions."

  work=$(mktemp -d)
  trap cleanup EXIT
  trap 'exit 1' HUP INT TERM

  latest=$(curl -fsSL -o /dev/null -w '%{url_effective}' "$repo/releases/latest") || fail "Cannot find the latest release. The developer probably screwed something up, try again later."
  tag=${latest##*/tag/}
  [ "$tag" != "$latest" ] || fail "No release found. The developer probably screwed something up, try again later."

  say "Downloading Ceylon ${tag}…"
  curl -fL --progress-bar -o "$work/Ceylon.zip" "$repo/releases/download/$tag/Ceylon-$tag.zip" || fail "Download failed. Check your network."
  ditto -x -k "$work/Ceylon.zip" "$work" || fail "Cannot unzip Ceylon. If this keeps recurring, the developer probably screwed something up."

  # The release isn't notarized, so check that it's intact and signed by Ceylon's developer before trusting it.
  codesign --verify --deep --strict \
    -R "=anchor apple generic and identifier \"$bundle\" and certificate leaf[subject.OU] = \"$team\"" \
    "$work/Ceylon.app" 2>/dev/null || fail "The downloaded copy of Ceylon is damaged. Try again later."
  # Without this mark, macOS doesn't block the first launch.
  xattr -dr com.apple.quarantine "$work/Ceylon.app" 2>/dev/null || true

  quit_ceylon
  say "Installing in Applications…"
  if [ -e "$app" ]; then
    mv "$app" "$work/previous.app" ||
      fail "macOS is blocking me from updating Ceylon. Allow your terminal in System Settings → Privacy & Security → App Management, then try again."
  fi
  mv "$work/Ceylon.app" "$app" || fail "I failed to move Ceylon to the Applications folder. Try again later."

  open "$app" || fail "Ceylon was installed, but I can't open it for some reason. Try opening it yourself."
  say "Ceylon $tag is installed. Click the cup in the menu bar to start."
}

main "$@"
