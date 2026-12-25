#!/usr/bin/env bash
# Runs Scripts/sign-release.sh against a fake draft release. Stand-ins replace gh, the keychain,
# Gatekeeper and Apple's notary service, and signing is ad hoc, so no real identity is used.
set -euo pipefail

cd "$(dirname "$0")/.."

sandbox=$(mktemp -d)
mount="$sandbox/mount"
cleanup() {
  [[ ! -d $mount ]] || hdiutil detach "$mount" -quiet -force 2> /dev/null || true
  rm -rf "$sandbox"
}
trap cleanup EXIT

fail() {
  echo "$1" >&2
  [[ ! -s "$sandbox/log" ]] || cat "$sandbox/log" >&2
  exit 1
}

bin="$sandbox/bin"
github="$sandbox/github"
release="$github/releases/101"
calls="$sandbox/calls"
identity="Developer ID Application: Test Signer (TEAM123456)"
mkdir "$bin"

# Builds a DMG that holds a small app. The arguments are the file name, the bundle identifier,
# the OAuth client ID, and "link" to make Mailbell.app a link to an app elsewhere in the DMG.
build_dmg() {
  local src="$sandbox/src" app
  rm -rf "$src"
  app="$src/Mailbell.app"
  [[ ${4:-} != link ]] || app="$src/Other.app"
  mkdir -p "$app/Contents/MacOS"
  cp /usr/bin/true "$app/Contents/MacOS/Mailbell"
  plutil -create xml1 "$app/Contents/Info.plist"
  plutil -insert CFBundleIdentifier -string "$2" "$app/Contents/Info.plist"
  plutil -insert CFBundleExecutable -string Mailbell "$app/Contents/Info.plist"
  plutil -insert CFBundleShortVersionString -string 9.9.9 "$app/Contents/Info.plist"
  plutil -insert MailbellGoogleClientID -string "$3" "$app/Contents/Info.plist"
  codesign --force --sign - "$app" 2> /dev/null
  [[ ${4:-} != link ]] || ln -s Other.app "$src/Mailbell.app"
  # Files that must not reach the signed DMG.
  printf '#!/bin/sh\n' > "$src/Install Helper.command"
  chmod +x "$src/Install Helper.command"
  ln -s /tmp "$src/Applications"
  hdiutil create -volname Mailbell -srcfolder "$src" -fs HFS+ -format UDZO -quiet "$sandbox/$1"
}
build_dmg unsigned.dmg com.samzong.mailbell sign-release-test
build_dmg other-bundle.dmg com.example.other sign-release-test
build_dmg no-client.dmg com.samzong.mailbell ""
build_dmg linked-app.dmg com.samzong.mailbell sign-release-test link

# gh: releases are folders under "releases", named by ID, with "tag", "draft" and "assets".
cat > "$bin/gh" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "gh $*" >> "$CALLS"
[[ ${GH_REPO:-} == samzong/mailbell ]] || { echo "gh ran without the repository pinned" >&2; exit 2; }
digest() { shasum -a 256 "$1" | cut -d ' ' -f 1; }
case "$1 $2" in
  "api repos/samzong/mailbell/releases?per_page=100")
    list=""
    for release in "$GITHUB"/releases/*; do
      assets=""
      for file in "$release"/assets/*; do
        [[ -e $file ]] || continue
        assets+="${assets:+,}{\"name\":\"$(basename "$file")\",\"digest\":\"sha256:$(digest "$file")\"}"
      done
      list+="${list:+,}{\"id\":$(basename "$release"),\"tag_name\":\"$(cat "$release/tag")\","
      list+="\"draft\":$(cat "$release/draft"),\"assets\":[$assets]}"
    done
    [[ $3 == --jq ]] && jq -r "$4" <<< "[$list]"
    ;;
  "api repos/samzong/mailbell/commits/"*) [[ "$3 $4" == "--jq .sha" ]] && cat "$GITHUB/commit" ;;
  "api repos/samzong/mailbell/compare/main..."*) [[ "$3 $4" == "--jq .status" ]] && cat "$GITHUB/compare" ;;
  "api --method")
    [[ "$3 $4" == "PATCH repos/samzong/mailbell/releases/101" ]] && echo false > "$GITHUB/releases/101/draft"
    ;;
  "release download") mkdir -p "$7" && cp "$GITHUB/releases/101/assets/$5" "$7/" ;;
  "release upload")
    target="$GITHUB/releases/101/assets/$(basename "$4")"
    [[ ! -e $target || ${5:-} == --clobber ]] || { echo "asset exists" >&2; exit 1; }
    rm -f "$target"
    [[ -z ${FAIL_UPLOAD:-} ]] || exit 1
    cp "$4" "$target"
    [[ -z ${CORRUPT_UPLOAD:-} ]] || echo corrupt >> "$target"
    ;;
  "attestation verify")
    [[ "$*" == *" --repo samzong/mailbell --source-ref refs/tags/$(cat "$GITHUB/releases/101/tag") "* ]]
    [[ "$*" == *" --source-digest $(cat "$GITHUB/commit") "* ]]
    [[ "$*" == *" --signer-workflow samzong/mailbell/.github/workflows/release.yml "* ]]
    [[ $(digest "$3") == "$(cat "$GITHUB/attested")" ]]
    ;;
  *) exit 2 ;;
esac
EOF

# codesign: signs ad hoc in place of the requested identity, which the sandbox does not have.
cat > "$bin/codesign" << 'EOF'
#!/usr/bin/env bash
echo "codesign $*" >> "$CALLS"
args=()
while [[ $# -gt 0 ]]; do
  case $1 in
    --sign) args+=(--sign -) && shift ;;
    --timestamp) ;;
    *) args+=("$1") ;;
  esac
  shift
done
exec codesign "${args[@]}" 2> /dev/null
EOF

# notarytool: MID_RUN is a command that changes the fake GitHub while the first file is at the notary.
cat > "$bin/notarytool" << 'EOF'
#!/usr/bin/env bash
echo "notarytool $*" >> "$CALLS"
if [[ -n ${MID_RUN:-} && $(grep -c "^notarytool " "$CALLS") -eq 1 ]]; then eval "$MID_RUN"; fi
printf '{"id":"test","status":"%s"}\n' "${NOTARY_STATUS:-Accepted}"
exit "${NOTARY_EXIT:-0}"
EOF

cat > "$bin/security" << 'EOF'
#!/usr/bin/env bash
[[ "$*" == "find-identity -v -p codesigning" ]] && cat "$IDENTITIES"
EOF

for tool in stapler spctl; do
  cat > "$bin/$tool" << EOF
#!/bin/sh
echo "$tool \$*" >> "\$CALLS"
EOF
done
chmod +x "$bin"/*

export CALLS="$calls" GITHUB="$github" IDENTITIES="$sandbox/identities"
export GH="$bin/gh" CODESIGN="$bin/codesign" NOTARYTOOL="$bin/notarytool" STAPLER="$bin/stapler"
export SPCTL="$bin/spctl" SECURITY="$bin/security" OUT_DIR="$sandbox/out" NOTARY_PROFILE=test-profile
unset RELEASE_SIGN_IDENTITY CODE_SIGN_IDENTITY GH_REPO

# Starts each case from one draft release of the tag that holds an attested DMG.
#   draft <tag> [<dmg from build_dmg>]
draft() {
  local tag=$1 source=${2:-unsigned.dmg}
  dmg="Mailbell-${tag#v}-arm64.dmg"
  original="$sandbox/$source"
  rm -rf "$github" "$sandbox/out"
  mkdir -p "$release/assets"
  echo "$tag" > "$release/tag"
  echo true > "$release/draft"
  cp "$original" "$release/assets/$dmg"
  shasum -a 256 "$original" | cut -d ' ' -f 1 > "$github/attested"
  echo 3d3c42e5aac5ba805825da76410c181273ba90b1 > "$github/commit"
  echo behind > "$github/compare"
  : > "$calls"
  printf '  1) 0123456789ABCDEF "%s"\n  2) 0123456789ABCDEF "Apple Development: Someone (ABCDE12345)"\n' \
    "$identity" > "$IDENTITIES"
  printf '     2 valid identities found\n' >> "$IDENTITIES"
}

# Runs the script with the shell and locale of a stock Mac, whatever bash runs this test.
sign() {
  LC_ALL=en_US.UTF-8 /bin/bash Scripts/sign-release.sh "$@" > "$sandbox/log" 2>&1 < "${answer:-/dev/null}"
}

unchanged() {
  cmp -s "$original" "$release/assets/$dmg" && [[ $(cat "$release/draft") == true ]]
}

called() {
  grep -q -- "$1" "$calls"
}

# The line of the only call that matches, so that the order of the steps can be checked.
step() {
  local lines
  lines=$(grep -n -- "$1" "$calls" | cut -d : -f 1)
  [[ -n $lines && $(wc -l <<< "$lines") -eq 1 ]] || fail "Expected one call that matches: $1"
  echo "$lines"
}

# Runs a signing that must fail, name the reason, and leave the draft and its DMG as they were.
refuses() {
  local reason=$1 message=$2
  shift 2
  if sign "$@"; then fail "sign-release.sh passed although $reason."; fi
  grep -q "$message" "$sandbox/log" || fail "sign-release.sh did not report that $reason."
  unchanged || fail "The draft release changed although $reason."
  ! called "--method PATCH" || fail "The release was published although $reason."
  [[ ! -e "$OUT_DIR/$dmg" ]] || fail "A DMG was kept in OUT_DIR although $reason."
}

# The same, for a reason that must be found before anything is signed or sent to Apple.
refuses_unsigned() {
  refuses "$@"
  ! called "^codesign .*--sign " || fail "Something was signed although $1."
  ! called "^notarytool " || fail "Something was sent to Apple although $1."
}

draft v9.9.9
sign v9.9.9 --yes || fail "Signing a stable draft release failed."
[[ $(cat "$release/draft") == false ]] || fail "The stable release was not published."
called "PATCH repos/samzong/mailbell/releases/101 -F draft=false -F prerelease=false -f make_latest=true$" ||
  fail "The stable release was not published as Latest."
called "attestation verify .*/download/$dmg " || fail "The downloaded DMG was not checked against the release workflow."
called "release upload v9.9.9 $OUT_DIR/$dmg --clobber$" || fail "The signed DMG was not uploaded over the CI build."
called "spctl --assess --type open --context context:primary-signature .*/$dmg$" || fail "Gatekeeper did not check the DMG."
order=(
  "$(step "--sign $identity --timestamp --options runtime .*/staging/Mailbell.app$")"
  "$(step "notarytool submit .*/Mailbell.zip --keychain-profile test-profile --wait")"
  "$(step "stapler staple .*/staging/Mailbell.app$")"
  "$(step "--sign $identity --timestamp .*/$dmg$")"
  "$(step "notarytool submit .*/$dmg --keychain-profile test-profile --wait")"
  "$(step "stapler staple .*/$dmg$")"
  "$(step "stapler validate .*/$dmg$")"
  "$(step "^spctl ")"
  "$(step "release upload")"
  "$(step "--method PATCH")"
)
sorted=$(printf '%s\n' "${order[@]}" | sort -n | tr '\n' ' ')
[[ "${order[*]} " == "$sorted" ]] || fail "The signing steps ran in the wrong order: ${order[*]}"
cmp -s "$OUT_DIR/$dmg" "$release/assets/$dmg" || fail "The uploaded DMG is not the signed one."
! cmp -s "$original" "$release/assets/$dmg" || fail "The DMG from CI was not replaced."

# The signed DMG holds the app with a hardened-runtime signature and the layout of "make dmg",
# and nothing else that was in the DMG from CI.
codesign --verify "$release/assets/$dmg" || fail "The uploaded DMG has no valid signature."
mkdir "$mount"
hdiutil attach "$release/assets/$dmg" -readonly -nobrowse -noautoopen -mountpoint "$mount" -quiet
contents=$(find "$mount" -mindepth 1 -maxdepth 1 -exec basename {} \; | LC_ALL=C sort | tr '\n' ' ')
link=$(readlink "$mount/Applications" || true)
verified=true
codesign --verify --deep --strict "$mount/Mailbell.app" || verified=false
flags=$(codesign --display --verbose "$mount/Mailbell.app" 2>&1 | grep -c "flags=.*runtime" || true)
layout=true
cmp -s Resources/dmg/background.tiff "$mount/.background/background.tiff" || layout=false
cmp -s Resources/dmg/DS_Store "$mount/.DS_Store" || layout=false
hdiutil detach "$mount" -quiet
rmdir "$mount"
[[ $contents == ".DS_Store .background Applications Mailbell.app " ]] || fail "Unexpected files in the DMG: $contents"
[[ $link == /Applications ]] || fail "The Applications link in the DMG points to: $link"
[[ $verified == true ]] || fail "The signed app does not verify."
[[ $flags -eq 1 ]] || fail "The signed app does not use the hardened runtime."
[[ $layout == true ]] || fail "The DMG does not have the window layout from Resources/dmg."

# --keep-draft uploads without publishing. A later run publishes that same DMG without signing again.
draft v9.9.9
sign v9.9.9 --keep-draft --yes || fail "Signing with --keep-draft failed."
[[ $(cat "$release/draft") == true ]] || fail "--keep-draft published the release."
cmp -s "$OUT_DIR/$dmg" "$release/assets/$dmg" || fail "--keep-draft did not upload the signed DMG."
cp "$release/assets/$dmg" "$sandbox/kept.dmg"
: > "$calls"
sign v9.9.9 || fail "Publishing a draft that was signed earlier failed."
[[ $(cat "$release/draft") == false ]] || fail "The draft that was signed earlier was not published."
cmp -s "$sandbox/kept.dmg" "$release/assets/$dmg" || fail "Publishing replaced the DMG that was signed earlier."
if called "^codesign .*--sign " || called "^notarytool " || called "release upload"; then
  fail "Publishing a draft that was signed earlier signed or uploaded again."
fi

draft v9.9.9-rc.1
sign v9.9.9-rc.1 --yes || fail "Signing a prerelease failed."
called "PATCH repos/samzong/mailbell/releases/101 -F draft=false -F prerelease=true -f make_latest=false$" ||
  fail "The prerelease was not published as a prerelease that leaves Latest alone."

# Without --yes the script asks, and signs only after "y".
draft v9.9.9
echo n > "$sandbox/answer"
answer="$sandbox/answer" refuses_unsigned "the question was answered with no" "Nothing was signed" v9.9.9
draft v9.9.9
refuses_unsigned "the question had no answer" "Nothing was signed" v9.9.9
echo y > "$sandbox/answer"
answer="$sandbox/answer" sign v9.9.9 || fail "Answering y did not sign the release."
if ! grep -q "Release:    v9.9.9 at commit 3d3c42e5aac5ba805825da76410c181273ba90b1" "$sandbox/log" ||
  ! grep -q "Identity:   $identity" "$sandbox/log"; then
  fail "The question did not show the commit and the identity."
fi

# Reasons found before anything is signed.
draft v9.9.9
echo false > "$release/draft"
if sign v9.9.9 --yes; then fail "sign-release.sh replaced the DMG of a published release."; fi
cmp -s "$original" "$release/assets/$dmg" || fail "The DMG of a published release changed."
! called "release download" || fail "sign-release.sh downloaded from a published release."

draft v9.9.9
echo 0000 > "$github/attested"
refuses_unsigned "the DMG was not built by the release workflow" "was not built by the release workflow" v9.9.9 --yes

draft v9.9.9
echo diverged > "$github/compare"
refuses_unsigned "the tagged commit is not on main" "is not on main" v9.9.9 --yes

draft v9.9.9 other-bundle.dmg
refuses_unsigned "the app has another bundle identifier" "unexpected bundle identifier" v9.9.9 --yes

draft v9.9.9 no-client.dmg
refuses_unsigned "the app has no OAuth client ID" "no OAuth client ID" v9.9.9 --yes

draft v9.9.9 linked-app.dmg
refuses_unsigned "Mailbell.app in the DMG is a link" "has no Mailbell.app" v9.9.9 --yes

draft v9.9.8
refuses_unsigned "the app version differs from the tag" "does not match v9.9.8" v9.9.8 --yes

draft v9.9.9
refuses_unsigned "there is no release for the tag" "No release for v9.9.7" v9.9.7 --yes

draft v9.9.9
cp "$original" "$release/assets/Mailbell-9.9.9-x86_64.dmg"
refuses_unsigned "the draft holds a second file" "and nothing else" v9.9.9 --yes

draft v9.9.9
rm "$release/assets/$dmg"
touch "$release/assets/notes.txt"
if sign v9.9.9 --yes; then fail "sign-release.sh passed although the draft has no DMG."; fi
! called "^codesign .*--sign " || fail "Something was signed although the draft has no DMG."

draft v9.9.9
cp -R "$release" "$github/releases/102"
refuses_unsigned "the tag has two drafts" "More than one release" v9.9.9 --yes

draft v9.9.9
printf '     0 valid identities found\n' > "$IDENTITIES"
refuses_unsigned "the keychain has no Developer ID identity" "No Developer ID Application identity" v9.9.9 --yes

draft v9.9.9
printf '  3) 0123456789ABCDEF "Developer ID Application: Second Signer (TEAM654321)"\n' >> "$IDENTITIES"
refuses_unsigned "the keychain has two Developer ID identities" "More than one" v9.9.9 --yes
RELEASE_SIGN_IDENTITY=$identity sign v9.9.9 --yes || fail "RELEASE_SIGN_IDENTITY did not choose between two identities."

draft v9.9.9
printf '  3) FEDCBA9876543210 "%s"\n' "$identity" >> "$IDENTITIES"
sign v9.9.9 --yes || fail "One identity that the keychain lists twice was not used."

draft v9.9.9
RELEASE_SIGN_IDENTITY="Apple Development: Someone (ABCDE12345)" \
  refuses_unsigned "the identity is not a Developer ID" "must be a Developer ID Application identity" v9.9.9 --yes

draft v9.9.9
if sign 9.9.9 --yes || sign v9.9.9 --publish || sign; then fail "sign-release.sh accepted invalid arguments."; fi
unchanged || fail "Invalid arguments changed the draft release."

# Reasons found while signing. The draft keeps the DMG from CI and OUT_DIR keeps nothing.
draft v9.9.9
NOTARY_STATUS=Invalid refuses "Apple rejected the app" "Apple did not accept Mailbell.zip" v9.9.9 --yes

draft v9.9.9
NOTARY_EXIT=1 refuses "notarytool failed" "Notarization of Mailbell.zip did not finish" v9.9.9 --yes

draft v9.9.9
SPCTL=false refuses "Gatekeeper rejected the DMG" "Gatekeeper rejects" v9.9.9 --yes

draft v9.9.9
if MID_RUN="echo false > '$release/draft'" sign v9.9.9 --yes; then
  fail "sign-release.sh passed although the release was published while signing."
fi
grep -q "is not a draft" "$sandbox/log" || fail "A release published while signing was not reported."
cmp -s "$original" "$release/assets/$dmg" || fail "The DMG of a release published while signing was replaced."

draft v9.9.9
if MID_RUN="echo swapped >> '$release/assets/$dmg'" sign v9.9.9 --yes; then
  fail "sign-release.sh passed although the DMG in the draft changed while signing."
fi
grep -q "changed while signing" "$sandbox/log" || fail "A DMG swapped while signing was not reported."
if called "release upload" || called "--method PATCH"; then fail "A draft that changed while signing was uploaded to."; fi

draft v9.9.9
if MID_RUN="echo 0000000000000000000000000000000000000000 > '$github/commit'" sign v9.9.9 --yes; then
  fail "sign-release.sh passed although the tag moved while signing."
fi
grep -q "moved while signing" "$sandbox/log" || fail "A tag that moved while signing was not reported."
[[ $(cat "$release/draft") == true ]] || fail "A release whose tag moved was published."

draft v9.9.9
if CORRUPT_UPLOAD=1 sign v9.9.9 --yes; then fail "sign-release.sh passed although the upload does not match."; fi
[[ $(cat "$release/draft") == true ]] || fail "A release with a mismatched upload was published."

# A failed upload removes the DMG from the draft. The message says how to recover, and that works.
draft v9.9.9
if FAIL_UPLOAD=1 sign v9.9.9 --yes; then fail "sign-release.sh passed although the upload failed."; fi
grep -q "gh release upload v9.9.9 '$OUT_DIR/$dmg' --repo samzong/mailbell" "$sandbox/log" ||
  fail "A failed upload did not say how to upload the kept DMG."
[[ $(cat "$release/draft") == true ]] || fail "A release was published after its upload failed."
cp "$OUT_DIR/$dmg" "$release/assets/$dmg"
: > "$calls"
sign v9.9.9 || fail "Publishing after a manual upload failed."
[[ $(cat "$release/draft") == false ]] || fail "The release was not published after a manual upload."
! called "^codesign .*--sign " || fail "Recovery after a failed upload signed again."

echo "Signing, notarizing and publishing a draft release passed."
