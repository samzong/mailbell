#!/usr/bin/env bash
# Assembles a Mailbell.app bundle from the SwiftPM build so that macOS features
# requiring a bundle identifier (notifications, login item) work.
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG="release"
BUNDLE_ID="com.samzong.mailbell"
APP_NAME="Mailbell"
BUILD_DIR="build"
APP_DIR="${BUILD_DIR}/${APP_NAME}.app"
ASSETS="Resources/Assets.xcassets"

read_dotenv_var() {
  local key="$1"
  [[ -f .env ]] || return 0
  python3 - "$key" <<'PY'
import sys
from pathlib import Path

key = sys.argv[1]
for raw in Path(".env").read_text(encoding="utf-8").splitlines():
    line = raw.strip()
    if not line or line.startswith("#") or "=" not in line:
        continue
    k, v = line.split("=", 1)
    if k.strip() == key:
        val = v.strip()
        if len(val) >= 2 and val[0] == val[-1] and val[0] in ('"', "'"):
            val = val[1:-1]
        print(val)
        break
PY
}

SIGN_IDENTITY="${CODE_SIGN_IDENTITY:-$(read_dotenv_var CODE_SIGN_IDENTITY)}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

echo "Generating app icons…"
chmod +x Scripts/generate_app_icon.sh
Scripts/generate_app_icon.sh

echo "Building (${CONFIG})…"
swift build -c "${CONFIG}"

BIN_PATH="$(swift build -c "${CONFIG}" --show-bin-path)/mailbell"
if [[ ! -f "${BIN_PATH}" ]]; then
  echo "error: built binary not found at ${BIN_PATH}" >&2
  exit 1
fi

echo "Assembling ${APP_DIR}…"
rm -rf "${APP_DIR}"
mkdir -p "${APP_DIR}/Contents/MacOS"
mkdir -p "${APP_DIR}/Contents/Resources"

cp "${BIN_PATH}" "${APP_DIR}/Contents/MacOS/${APP_NAME}"
cp "Resources/Info.plist" "${APP_DIR}/Contents/Info.plist"
Scripts/inject_oauth_config.sh "${APP_DIR}/Contents/Info.plist"

xcrun actool --compile "${APP_DIR}/Contents/Resources" \
  --platform macosx \
  --minimum-deployment-target 13.0 \
  --app-icon AppIcon \
  --output-partial-info-plist /dev/null \
  "${ASSETS}" >/dev/null

if [[ "${SIGN_IDENTITY}" == "-" ]]; then
  echo "Signing ad-hoc…"
  codesign --force --sign - --requirements "=designated => identifier \"${BUNDLE_ID}\"" "${APP_DIR}"
else
  echo "Signing with identity: ${SIGN_IDENTITY}…"
  sign_args=(--force --sign "${SIGN_IDENTITY}")
  if [[ "${SIGN_IDENTITY}" == "Developer ID"* ]]; then
    sign_args+=(--timestamp --options runtime)
  fi
  codesign "${sign_args[@]}" "${APP_DIR}"
fi
codesign --verify --deep --strict "${APP_DIR}"

echo "Done: ${APP_DIR}"
echo "Run with: open ${APP_DIR}"
