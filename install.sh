#!/bin/bash
# Installs or updates SavedDrive from the latest GitHub release:
#   curl -fsSL https://raw.githubusercontent.com/kaunainkaisarwani/SavedDrive/main/install.sh | bash
# It downloads SavedDrive.zip, checks its SHA-256 checksum and signature, puts SavedDrive in
# Applications (replacing an older copy) and opens it. Read it first if you like: it's short.
set -euo pipefail

REPO="kaunainkaisarwani/SavedDrive"   # owner/name on GitHub
BASE="${SAVEDDRIVE_DOWNLOAD_BASE:-https://github.com/$REPO/releases/latest/download}"
APP_ID="io.github.saveddrive.app"

say()  { printf '\033[1m%s\033[0m\n' "$*"; }
fail() { printf '\033[31mError: %s\033[0m\n' "$*" >&2; exit 1; }

# Everything runs inside main, so a download cut off halfway never runs half a script.
main() {
  # ---------- checks ----------
  [ "$(uname -s)" = Darwin ] || fail "SavedDrive is a Mac app."
  [ "$(uname -m)" = arm64 ] || fail "SavedDrive needs an Apple silicon Mac (M1 or newer)."
  MAJOR=$(sw_vers -productVersion | cut -d. -f1)
  [ "$MAJOR" -ge 13 ] || fail "SavedDrive needs macOS 13 Ventura or newer (this Mac has $(sw_vers -productVersion))."

  TMP=$(mktemp -d)
  trap 'rm -rf "${TMP:-}"' EXIT

  # ---------- download ----------
  say "Downloading SavedDrive…"
  curl -fL --proto '=https,file' --progress-bar -o "$TMP/SavedDrive.zip" "$BASE/SavedDrive.zip" \
    || fail "couldn't download SavedDrive.zip from $BASE"
  curl -fsSL --proto '=https,file' -o "$TMP/SavedDrive.zip.sha256" "$BASE/SavedDrive.zip.sha256" \
    || fail "couldn't download the checksum file"

  EXPECTED=$(awk '{print $1; exit}' "$TMP/SavedDrive.zip.sha256")
  ACTUAL=$(shasum -a 256 "$TMP/SavedDrive.zip" | awk '{print $1}')
  [ -n "$EXPECTED" ] && [ "$EXPECTED" = "$ACTUAL" ] || fail "the download is damaged (checksum mismatch). Nothing was installed."

  # ---------- unpack and check ----------
  ditto -x -k "$TMP/SavedDrive.zip" "$TMP/unzipped" || fail "couldn't unpack the download"
  NEW="$TMP/unzipped/SavedDrive.app"
  [ -d "$NEW" ] || fail "the download doesn't contain SavedDrive.app"
  [ "$(defaults read "$NEW/Contents/Info" CFBundleIdentifier 2>/dev/null)" = "$APP_ID" ] || fail "the download isn't SavedDrive"
  codesign --verify --deep --strict "$NEW" 2>/dev/null || fail "SavedDrive's signature doesn't check out. Nothing was installed."
  VERSION=$(defaults read "$NEW/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo "?")

  # ---------- install ----------
  DEST_DIR=/Applications
  if [ ! -w "$DEST_DIR" ]; then
    DEST_DIR="$HOME/Applications"
    mkdir -p "$DEST_DIR"
  fi
  DEST="$DEST_DIR/SavedDrive.app"

  if pgrep -x SavedDrive >/dev/null; then
    say "Closing the running SavedDrive…"
    osascript -e "quit app id \"$APP_ID\"" >/dev/null 2>&1 || true
    sleep 1
    pkill -x SavedDrive 2>/dev/null || true
  fi
  pkill -x SavedDriveFinder 2>/dev/null || true   # its Finder extension restarts on its own

  say "Installing SavedDrive $VERSION in $DEST_DIR…"
  rm -rf "$DEST"
  ditto "$NEW" "$DEST"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" >/dev/null 2>&1 || true
  open "$DEST"

  echo
  say "SavedDrive $VERSION is installed and open."
  echo "If this is your first install, the SavedDrive window walks you through the last two steps:"
  echo "  1. turn on the folder in System Settings (macOS asks you once)"
  echo "  2. log in to Telegram with the QR code or your phone number"
}

main "$@"
