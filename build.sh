#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="AppAudioRouter"
INSTALL_PATH="/Applications/${APP_NAME}.app"

echo "Building ${APP_NAME}..."

pkill -x "${APP_NAME}" 2>/dev/null || true
sleep 0.3

mkdir -p "${INSTALL_PATH}/Contents/MacOS" "${INSTALL_PATH}/Contents/Resources"
cp "${SCRIPT_DIR}/Info.plist" "${INSTALL_PATH}/Contents/Info.plist"

if [ ! -f "${SCRIPT_DIR}/AppIcon.icns" ] && [ -f "${SCRIPT_DIR}/scripts/make_icon.swift" ]; then
  swift "${SCRIPT_DIR}/scripts/make_icon.swift" "${SCRIPT_DIR}/AppIcon.icns"
fi

if [ -f "${SCRIPT_DIR}/AppIcon.icns" ]; then
  cp "${SCRIPT_DIR}/AppIcon.icns" "${INSTALL_PATH}/Contents/Resources/AppIcon.icns"
fi

swiftc -O \
  -framework AppKit \
  -framework CoreAudio \
  -framework AudioToolbox \
  "${SCRIPT_DIR}/Sources/CoreAudioHelpers.swift" \
  "${SCRIPT_DIR}/Sources/AudioRouteSession.swift" \
  "${SCRIPT_DIR}/Sources/AudioRouterManager.swift" \
  "${SCRIPT_DIR}/Sources/main.swift" \
  -o "${INSTALL_PATH}/Contents/MacOS/${APP_NAME}"

codesign --force --deep --sign - "${INSTALL_PATH}"
touch "${INSTALL_PATH}"

echo "Installed to ${INSTALL_PATH}"
