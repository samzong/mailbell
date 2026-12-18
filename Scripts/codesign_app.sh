#!/usr/bin/env bash
# Signs a Mailbell.app bundle using CODE_SIGN_IDENTITY from the environment or
# .env (defaulting to ad-hoc "-"). Keeps Apple's default code-hash requirement
# for ad-hoc builds; real certificates preserve Keychain and Notification ACLs
# across rebuilds automatically.
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 <App.app>" >&2
  exit 2
fi

APP_PATH="$1"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CODESIGN_BIN="${CODESIGN:-codesign}"

IDENTITY="$(
  REPO_ROOT="${REPO_ROOT}" python3 - <<'PY'
import os
from pathlib import Path

env_value = (os.environ.get("CODE_SIGN_IDENTITY") or "").strip()
if env_value:
    print(env_value)
    raise SystemExit(0)

dotenv_path = Path(os.environ["REPO_ROOT"]) / ".env"
if dotenv_path.is_file():
    for raw in dotenv_path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        if key.strip() == "CODE_SIGN_IDENTITY":
            val = val.strip()
            if len(val) >= 2 and val[0] == val[-1] and val[0] in ('"', "'"):
                val = val[1:-1]
            print(val.strip())
            raise SystemExit(0)
PY
)"

if [[ -z "${IDENTITY}" || "${IDENTITY}" == "-" ]]; then
  "${CODESIGN_BIN}" --force --sign - "${APP_PATH}"
else
  sign_args=(--force --sign "${IDENTITY}")
  if [[ "${IDENTITY}" == "Developer ID"* ]]; then
    sign_args+=(--timestamp --options runtime)
  fi
  "${CODESIGN_BIN}" "${sign_args[@]}" "${APP_PATH}"
fi

"${CODESIGN_BIN}" --verify --deep --strict "${APP_PATH}"
