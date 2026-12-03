#!/bin/sh
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
APP_DIR="${1:-$ROOT/TrackHarbor.app}"
DMG_PATH="${2:-$ROOT/TrackHarbor.dmg}"
STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/trackharbor-dmg.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT

ditto "$APP_DIR" "$STAGING_DIR/TrackHarbor.app"
ln -s /Applications "$STAGING_DIR/Applications"
hdiutil create -volname "TrackHarbor" -srcfolder "$STAGING_DIR" -format UDZO "$DMG_PATH"
