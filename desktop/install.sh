#!/bin/bash
# Adds Pillar to the Discord desktop app on this computer (macOS or Linux).
#
#   ./install.sh              add Pillar to every Discord found
#   ./install.sh status       show what is installed where
#   ./install.sh uninstall    remove Pillar again
#
# It copies two small scripts into Pillar's own folder and adds one line to a
# loader file Discord keeps in your user folder. Discord.app itself is not
# modified. Quit Discord completely before running, and open it again after.
#
# Discord replaces that loader file when it updates itself. If Pillar
# disappears after an update, run this again.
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

case "$ACTION" in
  install|uninstall|status) ;;
  *) echo "usage: $0 [install|uninstall|status]" >&2; exit 2 ;;
esac

if [ "$ACTION" = "install" ]; then
  for f in main.js preload.js verify.js ../signing-keys.txt; do
    [ -f "$HERE/$f" ] || { echo "Missing $HERE/$f. Run this from the desktop folder of prism-loader." >&2; exit 1; }
  done
  mkdir -p "$LOADER"
  cp "$HERE/main.js" "$HERE/preload.js" "$HERE/verify.js" "$HERE/../signing-keys.txt" "$LOADER/"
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
  echo "No Discord install found under $SUPPORT." >&2
  echo "Open Discord once so it finishes setting itself up, quit it, and run this again." >&2
  exit 1
fi

case "$ACTION" in
  install)
    echo
    echo "Done. Quit Discord completely (Cmd+Q) and open it again."
    echo "Look for the small Pillar button in the bottom right corner."
    echo "Pillar's files and log are in: $PRISM"
    ;;
  uninstall)
    rm -rf "$LOADER"
    echo
    echo "Done. Quit Discord completely and open it again."
    echo "Your Pillar settings are still in $PRISM; delete that folder to remove them too."
    ;;
esac
