#!/usr/bin/env bash
# Installs, upgrades and uninstalls Mailbell in a temporary folder whose path has a space.
set -euo pipefail

cd "$(dirname "$0")/.."

sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
folder="$sandbox/My Apps"
app="$folder/Mailbell.app"
mkdir "$folder" "$folder/Other.app" "$folder/.mailbell-install.personal-backup" "$sandbox/My"
touch "$folder/.mailbell-install.notes"

# Placeholder values, so no real OAuth client or signing identity reaches the sandbox.
export MAILBELL_GOOGLE_CLIENT_ID=install-smoke-test
export MAILBELL_GOOGLE_CLIENT_SECRET=install-smoke-test
export CODE_SIGN_IDENTITY=-

fail() {
  echo "$1" >&2
  exit 1
}

# LSREGISTER=true keeps the sandbox copy out of the Launch Services database.
run() {
  if ! make "$@" APP_BUNDLE="$app" LSREGISTER=true > "$sandbox/log" 2>&1; then
    cat "$sandbox/log" >&2
    fail "make $1 failed."
  fi
}

installed() {
  [[ -x "$app/Contents/MacOS/Mailbell" ]] && codesign --verify --strict "$app" &&
    [[ $(/usr/libexec/PlistBuddy -c "Print :MailbellGoogleClientID" "$app/Contents/Info.plist") == install-smoke-test ]]
}

# Runs an install that must fail and leave the installed app as it was.
fails_safely() {
  local reason=$1 inode status=0
  shift
  inode=$(/usr/bin/stat -f %i "$app")
  make install APP_BUNDLE="$app" LSREGISTER=true "$@" > "$sandbox/log" 2>&1 || status=$?
  chmod u+w "$folder"
  [[ $status -ne 0 ]] || fail "make install passed although $reason."
  [[ -d "$app" && $(/usr/bin/stat -f %i "$app") == "$inode" ]] || fail "The installed app was replaced although $reason."
  installed || fail "The installed app was damaged when $reason."
}

# Everything in the destination folder except the app. An install must never change it.
others() {
  find "$folder" -mindepth 1 -maxdepth 1 ! -name Mailbell.app | sort
}
before=$(others)

# Records the staging folder, and what is in the destination folder, while an install is signing.
cat > "$sandbox/codesign" << EOF
#!/bin/sh
ls -A "$folder" > "$sandbox/during"
for app; do :; done
dirname "\$app" > "$sandbox/stage"
exec codesign "\$@"
EOF
chmod +x "$sandbox/codesign"

run install
installed || fail "A fresh install did not produce a valid app."
first=$(/usr/bin/stat -f %i "$app")

ls -A "$folder" > "$sandbox/expected"
run install CODESIGN="$sandbox/codesign"
installed || fail "An upgrade did not produce a valid app."
[[ $(/usr/bin/stat -f %i "$app") != "$first" ]] || fail "An upgrade did not replace the installed app."
[[ -s "$sandbox/stage" && ! -e $(cat "$sandbox/stage") ]] || fail "make install left its staging folder behind."
cmp -s "$sandbox/expected" "$sandbox/during" || fail "make install staged files next to the app."
[[ $(others) == "$before" ]] || fail "make install changed files next to the app."

fails_safely "signing failed" CODESIGN=false
chmod u-w "$folder"
fails_safely "the destination folder was read-only"

run uninstall
[[ ! -e "$app" ]] || fail "make uninstall left the app installed."
[[ $(others) == "$before" && -d "$sandbox/My" ]] || fail "make uninstall removed files it does not own."

echo "Install, upgrade and uninstall passed."
