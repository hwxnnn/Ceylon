#!/bin/sh
# Installs the latest release of Ceylon in Applications and opens it.
#   curl -fsSL https://ceylon.hwxnnn.com/install.sh | sh
set -eu

repo="https://github.com/hwxnnn/Ceylon"
app="/Applications/Ceylon.app"
bundle="com.hwxnnn.ceylon"
team="867PL24QLQ"

work=""
download=""
live=""
pending=""
replacing=""
bold="" dim="" red="" green="" amber="" reset=""

# Uses color and redraws lines only in a terminal that's wide enough. Otherwise, prints plain lines.
set_up_terminal() {
  [ -t 1 ] && [ -t 2 ] && [ "${TERM:-dumb}" != dumb ] || return 0
  size=$(stty size 2>/dev/null </dev/tty) || return 0
  [ "${size##* }" -ge 60 ] || return 0
  live=1
  [ -z "${NO_COLOR:-}" ] || return 0
  esc=$(printf '\033')
  bold="$esc[1m" dim="$esc[2m" red="$esc[31m" green="$esc[32m" reset="$esc[0m"
  amber="$esc[38;5;172m"
}

# Draws the cup from Ceylon's icon. Each letter is a pixel, and each line of text holds two rows of them.
show_header() {
  [ -n "$live" ] || return 0
  if [ -z "$amber" ]; then
    printf '\n   Ceylon\n   No more nap time for your Mac\n\n'
    return 0
  fi
  printf '\n'
  awk -v title="${bold}Ceylon${reset}" -v tagline="${dim}No more nap time for your Mac${reset}" '
    BEGIN {
      color["w"] = 255; color["s"] = 250; color["t"] = 172; color["d"] = 130
      color["n"] = 61; color["g"] = 179; color["c"] = 187
    }
    NR % 2 { top = $1; next }
    {
      line = "   "
      for (i = 1; i <= length($1); i++) {
        upper = color[substr(top, i, 1)]; lower = color[substr($1, i, 1)]
        if (upper && lower) line = line "\033[38;5;" upper ";48;5;" lower "m▀\033[0m"
        else if (upper) line = line "\033[38;5;" upper "m▀\033[0m"
        else if (lower) line = line "\033[38;5;" lower "m▄\033[0m"
        else line = line " "
      }
      if (NR == 6) line = line "   " title
      if (NR == 8) line = line "   " tagline
      print line
    }' <<'CUP'
....ssssssssssss.......
..sswwwwwwwwwwwwss.....
.swwttttttttttttwws....
.swttttttttttttttwssss.
.swwddddddddcdddwws..ss
.swwwwwwwwwwcwwwwws...s
.swwwwwwwwwwcwwwwws...s
.swwwwwwwwwnnnwwwws..ss
..swwwwwwwwgggwwwsssss.
..swwwwwwwwnnnwwws.....
...swwwwwwwnnnwws......
....sswwwwwwwwss.......
......ssssssss.........
.......................
CUP
  printf '\n'
}

clear_line() { [ -z "$live" ] || printf '\r\033[K'; }

# Shows a step in progress. In a terminal, finish_step replaces it.
start_step() {
  pending=1
  if [ -n "$live" ]; then printf '\r\033[K   %s•%s %s' "${amber}" "${reset}" "$1"; else printf '%s\n' "$1"; fi
}
finish_step() {
  pending=""
  [ -z "$live" ] || printf '\r\033[K   %s✓%s %s\n' "${green}" "${reset}" "$1"
}

# Commands save their errors in $work/error, so they don't land in the middle of a step's line.
fail() {
  clear_line
  pending=""
  if [ -n "$work" ] && [ -s "$work/error" ]; then cat "$work/error" >&2; fi
  if [ -n "$live" ]; then printf '   %s✗%s %s\n\n' "${red}" "${reset}" "$1" >&2; else printf '❌ %s\n' "$1" >&2; fi
  exit 1
}

is_running() { pgrep -qxU "$(id -u)" Ceylon; }

# Asks Ceylon to quit normally, so it ends its session and restores the display.
quit_ceylon() {
  is_running || return 0
  start_step "Quitting Ceylon…"
  osascript -l JavaScript -e "ObjC.import('AppKit');
    \$.NSRunningApplication.runningApplicationsWithBundleIdentifier('$bundle').js.forEach(app => app.terminate)" >/dev/null 2>&1 || true
  tries=0
  while is_running; do
    tries=$((tries + 1))
    [ "$tries" -le 30 ] || fail "Ceylon is running and I can't quit it for some reason. Try force quitting it yourself."
    sleep 0.5
  done
  finish_step "Quit Ceylon"
}

draw_progress() {
  width=28
  filled=$(($1 * width / 100))
  full="" empty="" cell=0
  while [ "$cell" -lt "$width" ]; do
    if [ "$cell" -lt "$filled" ]; then full="${full}━"; else empty="${empty}─"; fi
    cell=$((cell + 1))
  done
  printf '\r   %s•%s Downloading  %s%s%s%s%s  %3d%%' "${amber}" "${reset}" "${amber}" "${full}" "${reset}${dim}" "${empty}" "${reset}" "$1"
}

# Downloads $1 to $2, with a progress bar if the size is known.
download_file() {
  start_step "Downloading Ceylon ${tag}…"
  total=""
  if [ -n "$live" ]; then
    total=$(curl -fsSLI "$1" 2>/dev/null | tr -d '\r' | awk 'tolower($1) == "content-length:" { size = $2 } END { print size }') || total=""
    case "$total" in *[!0-9]* | 0) total="" ;; esac
  fi

  curl -fsSL -o "$2" "$1" 2>"$work/error" &
  download=$!
  if [ -n "$total" ]; then
    printf '\033[?25l\r\033[K'
    while kill -0 "$download" 2>/dev/null; do
      size=$(stat -f %z "$2" 2>/dev/null) || size=0
      percent=$((size * 100 / total))
      [ "$percent" -le 100 ] || percent=100
      draw_progress "$percent"
      sleep 0.1
    done
    printf '\033[?25h'
  fi
  result=0
  wait "$download" || result=$?
  download=""
  [ "$result" -eq 0 ] || return 1
  finish_step "Downloaded Ceylon $tag"
}

cleanup() {
  status=$?
  # Finishes even if a command fails, the terminal has closed, or Ctrl-C is pressed again.
  set +e
  trap '' HUP INT TERM
  [ -z "$download" ] || kill "$download" 2>/dev/null
  # An interrupted step leaves its line unfinished and may have hidden the cursor.
  if [ -n "$live" ] && [ -n "$pending" ]; then printf '\033[?25h\n' 2>/dev/null; fi

  # Puts the previous version back if replacing it didn't finish.
  if [ -n "$replacing" ] && [ -e "$app" ]; then mv "$app" "$work/incomplete.app"; fi
  if [ -d "$work/previous.app" ] && [ ! -e "$app" ] && ! mv "$work/previous.app" "$app"; then
    printf '%s\n' "I couldn't put the previous version of Ceylon back. It's still in $work/previous.app, so move it to Applications yourself." >&2
    exit "$status"
  fi
  rm -rf "$work"
  exit "$status"
}

# Everything is in a function, so nothing runs if the script itself is cut off while downloading.
main() {
  set_up_terminal
  show_header

  [ "$(uname -s)" = Darwin ] || fail "Ceylon only supports macOS."
  version=$(sw_vers -productVersion)
  [ "${version%%.*}" -ge 14 ] || fail "Ceylon supports macOS 14 or later, but you're running macOS $version"
  [ "$(id -u)" -ne 0 ] || fail "Run this without sudo."
  [ -w /Applications ] || fail "This user cannot install Applications. Run this with a user with root permissions."

  work=$(mktemp -d)
  trap cleanup EXIT
  trap 'exit 1' HUP INT TERM

  [ -z "$live" ] || start_step "Finding the latest release…"
  latest=$(curl -fsSL -o /dev/null -w '%{url_effective}' "$repo/releases/latest" 2>"$work/error") || fail "Cannot find the latest release. The developer probably screwed something up, try again later."
  tag=${latest##*/tag/}
  [ "$tag" != "$latest" ] || fail "No release found. The developer probably screwed something up, try again later."

  download_file "$repo/releases/download/$tag/Ceylon-$tag.zip" "$work/Ceylon.zip" || fail "Download failed. Check your network."

  [ -z "$live" ] || start_step "Checking the signature…"
  ditto -x -k "$work/Ceylon.zip" "$work" 2>"$work/error" || fail "Cannot unzip Ceylon. If this keeps recurring, the developer probably screwed something up."

  # The release isn't notarized, so check that it's intact and signed by Ceylon's developer before trusting it.
  codesign --verify --deep --strict \
    -R "=anchor apple generic and identifier \"$bundle\" and certificate leaf[subject.OU] = \"$team\"" \
    "$work/Ceylon.app" 2>/dev/null || fail "The downloaded copy of Ceylon is damaged. Try again later."
  # Without this mark, macOS doesn't block the first launch.
  xattr -dr com.apple.quarantine "$work/Ceylon.app" 2>/dev/null || true
  finish_step "Checked the signature"

  quit_ceylon
  start_step "Installing in Applications…"
  if [ -e "$app" ]; then
    mv "$app" "$work/previous.app" 2>"$work/error" ||
      fail "macOS is blocking me from updating Ceylon. Allow your terminal in System Settings → Privacy & Security → App Management, then try again."
  fi
  replacing=1
  mv "$work/Ceylon.app" "$app" 2>"$work/error" || fail "I failed to move Ceylon to the Applications folder. Try again later."
  replacing=""
  finish_step "Installed in Applications"

  open "$app" || fail "Ceylon was installed, but I can't open it for some reason. Try opening it yourself."
  if [ -n "$live" ]; then
    printf '\n   %sCeylon %s is installed.%s\n   Click the cup in the menu bar to start.\n\n' "${bold}" "$tag" "${reset}"
  else
    printf '%s\n' "Ceylon $tag is installed. Click the cup in the menu bar to start."
  fi
}

main "$@"
