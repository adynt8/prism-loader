#!/bin/bash
# Adds Pillar to the Discord desktop app on this computer (macOS or Linux).
#
#   ./install.sh              add Pillar to every Discord found
#   ./install.sh status       show what is installed where
#   ./install.sh uninstall    remove Pillar again
#   ./install.sh repair       put the line back where a Discord update removed it
#
# Or, without downloading anything first:
#   curl -fsSL https://getpillar.dev/mac.sh | bash
#
# It copies a few small scripts into Pillar's own folder and adds one line to a
# loader file Discord keeps in your user folder. Discord.app itself is not
# modified. Quit Discord completely before running, and open it again after.
#
# Discord replaces that loader file when it updates itself. On a Mac, install
# also adds a small background job (a launch agent) that runs "repair" every
# ten minutes: it only puts that one line back, never downloads anything, and
# uninstall removes it. Elsewhere, run this again after a Discord update.
set -euo pipefail

MARK="// prism-loader"
HERE="$(cd "$(dirname "$0")" && pwd)"
ACTION="${1:-install}"

case "$(uname -s)" in
  Darwin) SUPPORT="$HOME/Library/Application Support" ;;
  Linux)  SUPPORT="${XDG_CONFIG_HOME:-$HOME/.config}" ;;
  *) echo "This script supports macOS and Linux." >&2; exit 1 ;;
esac
PRISM="$SUPPORT/Prism"
LOADER="$PRISM/loader"

AGENT_ID="dev.getpillar.repair"
AGENT="$HOME/Library/LaunchAgents/$AGENT_ID.plist"

case "$ACTION" in
  install|uninstall|status|repair) ;;
  *) echo "usage: $0 [install|uninstall|status|repair]" >&2; exit 2 ;;
esac

# repair runs on its own; with Pillar removed it has nothing to do.
if [ "$ACTION" = "repair" ] && [ ! -f "$LOADER/main.js" ]; then exit 0; fi

if [ "$ACTION" = "install" ]; then
  for f in main.js preload.js verify.js ../signing-keys.txt; do
    [ -f "$HERE/$f" ] || { echo "Missing $HERE/$f. Run this from the desktop folder of prism-loader." >&2; exit 1; }
  done
  mkdir -p "$LOADER"
  cp "$HERE/main.js" "$HERE/preload.js" "$HERE/verify.js" "$HERE/../signing-keys.txt" "$LOADER/"
  # A copy of this script, for the repair job. Skipped when it already is that copy.
  if [ "$HERE/install.sh" != "$LOADER/install.sh" ]; then cp "$HERE/install.sh" "$LOADER/install.sh"; fi
  chmod 755 "$LOADER/install.sh"
fi

# The path goes inside a JavaScript string.
escaped="$(printf '%s' "$LOADER/main.js" | sed 's/\\/\\\\/g; s/"/\\"/g')"
LINE="try{require(\"$escaped\")}catch(e){console.error(\"[Prism] loader failed\",e)} $MARK"

found=0
for name in discord discordptb discordcanary; do
  base="$SUPPORT/$name"
  [ -d "$base" ] || continue
  # Older installs: <version>/modules/discord_desktop_core/index.js
  # Newer installs: app-<version>/modules/discord_desktop_core-1/discord_desktop_core/index.js
  for index in "$base"/*/modules/discord_desktop_core/index.js "$base"/*/modules/discord_desktop_core-*/discord_desktop_core/index.js; do
    [ -f "$index" ] || continue
    found=$((found + 1))
    version="${index#"$base"/}"
    version="${version%%/*}"
    version="${version#app-}"
    label="$name $version"
    if grep -qF "$MARK" "$index"; then has=1; else has=0; fi
    case "$ACTION" in
      status)
        if [ $has = 1 ]; then echo "$label: Pillar installed"; else echo "$label: not installed"; fi
        ;;
      install)
        rest="$(grep -vF "$MARK" "$index" || true)"
        printf '%s\n%s\n' "$LINE" "$rest" > "$index.prism-tmp"
        mv "$index.prism-tmp" "$index"
        echo "$label: Pillar added"
        ;;
      repair)
        if [ $has = 0 ]; then
          rest="$(cat "$index")"
          printf '%s\n%s\n' "$LINE" "$rest" > "$index.prism-tmp"
          mv "$index.prism-tmp" "$index"
          echo "$(date '+%Y-%m-%d %H:%M') $label: Pillar put back after a Discord update"
        fi
        ;;
      uninstall)
        if [ $has = 1 ]; then
          grep -vF "$MARK" "$index" > "$index.prism-tmp" || true
          mv "$index.prism-tmp" "$index"
          echo "$label: Pillar removed"
        else
          echo "$label: nothing to remove"
        fi
        ;;
    esac
  done
done

if [ $found = 0 ]; then
  [ "$ACTION" = "repair" ] && exit 0
  echo "No Discord install found under $SUPPORT." >&2
  echo "Open Discord (Stable, PTB or Canary) once so it finishes setting itself up, quit it, and run this again." >&2
  exit 1
fi

# The repair job (macOS). Paths go inside XML.
xml() { printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'; }
stop_agent() {
  launchctl bootout "gui/$(id -u)/$AGENT_ID" >/dev/null 2>&1 || true
}
start_agent() {
  mkdir -p "$(dirname "$AGENT")"
  cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$AGENT_ID</string>
  <key>ProgramArguments</key>
  <array><string>/bin/bash</string><string>$(xml "$LOADER/install.sh")</string><string>repair</string></array>
  <key>StartInterval</key><integer>600</integer>
  <key>RunAtLoad</key><true/>
  <key>StandardOutPath</key><string>$(xml "$PRISM/repair.log")</string>
  <key>StandardErrorPath</key><string>$(xml "$PRISM/repair.log")</string>
</dict>
</plist>
PLIST
  stop_agent
  launchctl bootstrap "gui/$(id -u)" "$AGENT" >/dev/null 2>&1 || launchctl load "$AGENT" >/dev/null 2>&1 || true
}

case "$ACTION" in
  install)
    [ "$(uname -s)" = "Darwin" ] && start_agent
    echo
    # mac.sh quits and reopens Discord itself.
    if [ -n "${PILLAR_REOPENS:-}" ]; then echo "Done."; else echo "Done. Quit Discord completely (Cmd+Q) and open it again."; fi
    echo "Pillar is at the bottom of Discord's settings sidebar."
    if [ "$(uname -s)" = "Darwin" ]; then
      echo "It puts itself back after Discord updates."
    else
      echo "Run this again after Discord updates itself."
    fi
    echo "Pillar's files and log are in: $PRISM"
    ;;
  uninstall)
    if [ "$(uname -s)" = "Darwin" ]; then
      stop_agent
      rm -f "$AGENT"
    fi
    rm -rf "$LOADER"
    echo
    if [ -n "${PILLAR_REOPENS:-}" ]; then echo "Done."; else echo "Done. Quit Discord completely and open it again."; fi
    echo "Your Pillar settings are still in $PRISM; delete that folder to remove them too."
    ;;
esac
