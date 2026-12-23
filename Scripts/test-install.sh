#!/usr/bin/env bash
# Installs, upgrades and uninstalls Mailbell in a temporary folder whose path has a space.
set -euo pipefail

cd "$(dirname "$0")/.."

sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
folder="$sandbox/My Apps"
app="$folder/Mailbell.app"
neighbours=("$folder/Other.app" "$folder/.mailbell-installer" "$sandbox/My")
mkdir "$folder" "${neighbours[@]}"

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
  [[ -x "$app/Contents/MacOS/Mailbell" ]] && codesign --verify --strict "$app"
}

# A staging folder is named after the process that owns it. One of these has the ID of a
# process that has ended.
leave_staging_folders() {
  (exit 0) &
  wait $!
  mkdir -p "$folder/.mailbell-install.stale/Mailbell.app" "$folder/.mailbell-install.$!.ended"
}

# Runs the cleanup while an install is signing, then signs. If the cleanup removed the staging
# folder of that install, signing fails.
cat > "$sandbox/codesign" << EOF
#!/bin/sh
make remove-install-staging APP_BUNDLE="$app" || exit 1
exec codesign "\$@"
EOF
chmod +x "$sandbox/codesign"

staging_folders() {
  [[ -n $(find "$folder" -maxdepth 1 -name '.mailbell-install.*') ]]
}

neighbours_kept() {
  local neighbour
  for neighbour in "$folder" "${neighbours[@]}"; do
    [[ -d "$neighbour" ]] || return 1
  done
}

run install
installed || fail "A fresh install did not produce a valid app."
first=$(/usr/bin/stat -f %i "$app")

leave_staging_folders
run install CODESIGN="$sandbox/codesign"
installed || fail "An upgrade did not produce a valid app."
[[ $(/usr/bin/stat -f %i "$app") != "$first" ]] || fail "An upgrade did not replace the installed app."
if staging_folders; then fail "make install left a staging folder behind."; fi
neighbours_kept || fail "make install removed a folder it does not own."

leave_staging_folders
if make install APP_BUNDLE="$app" LSREGISTER=true SWIFT=false > "$sandbox/log" 2>&1; then
  fail "make install passed although the build failed."
fi
installed || fail "A failed build damaged the installed app."
if staging_folders; then fail "A failed build left a staging folder behind."; fi

leave_staging_folders
run uninstall
[[ ! -e "$app" ]] || fail "make uninstall left the app installed."
neighbours_kept || fail "make uninstall removed a folder it does not own."
if staging_folders; then fail "make uninstall left a staging folder behind."; fi

echo "Install, upgrade and uninstall passed."
