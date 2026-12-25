#!/usr/bin/env bash
# Signs and notarizes the DMG of a draft release, uploads it in place of the build from CI,
# and publishes the release. The signing key and the notarization credentials stay on this Mac.
#
#   Scripts/sign-release.sh v0.1.0               sign, notarize, upload and publish
#   Scripts/sign-release.sh v0.1.0 --keep-draft  the same, but leave the release as a draft
#   Scripts/sign-release.sh v0.1.0 --yes         do not ask before signing
#
# A draft that already holds the DMG signed by an earlier run on this Mac is published as it is.
#
# GH_REPO                Repository that holds the release. Default: samzong/mailbell.
# RELEASE_SIGN_IDENTITY  Developer ID Application identity. Default: the only one in the keychain.
# NOTARY_PROFILE         Keychain profile from "xcrun notarytool store-credentials". Default: mailbell-notary.
# OUT_DIR                Folder that keeps the signed DMG. Default: .build/signed in this clone.
#
# Needs Xcode, and a gh that is signed in with write access to the repository.
set -euo pipefail

fail() {
  echo "error: $1" >&2
  exit 1
}

out_dir=${OUT_DIR:-}
[[ -z $out_dir || $out_dir == /* ]] || out_dir="$PWD/$out_dir"
cd "$(dirname "$0")/.."
[[ -n $out_dir ]] || out_dir="$PWD/.build/signed"

usage="usage: $0 <tag> [--keep-draft] [--yes]"
[[ $# -ge 1 ]] || fail "$usage"
tag=$1
shift
publish=true
confirm=true
for option; do
  case $option in
    --keep-draft) publish=false ;;
    --yes) confirm=false ;;
    *) fail "$usage" ;;
  esac
done

pattern='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-(alpha|beta|rc)\.[1-9][0-9]*)?$'
[[ $tag =~ $pattern ]] || fail "Invalid release tag: $tag"
version=${tag#v}
dmg="Mailbell-$version-arm64.dmg"

GH=${GH:-gh}
CODESIGN=${CODESIGN:-codesign}
SPCTL=${SPCTL:-spctl}
SECURITY=${SECURITY:-security}
export CODESIGN
repo=${GH_REPO:-samzong/mailbell}
export GH_REPO="$repo"
notary_profile=${NOTARY_PROFILE:-mailbell-notary}

notarytool() {
  if [[ -n ${NOTARYTOOL:-} ]]; then "$NOTARYTOOL" "$@"; else xcrun notarytool "$@"; fi
}

stapler() {
  if [[ -n ${STAPLER:-} ]]; then "$STAPLER" "$@"; else xcrun stapler "$@"; fi
}

identity=${RELEASE_SIGN_IDENTITY:-}
if [[ -z $identity ]]; then
  found=$("$SECURITY" find-identity -v -p codesigning |
    sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' | sort -u)
  [[ -n $found ]] || fail "No Developer ID Application identity in the keychain. Set RELEASE_SIGN_IDENTITY."
  [[ $(wc -l <<< "$found") -eq 1 ]] || fail "More than one Developer ID Application identity. Set RELEASE_SIGN_IDENTITY."
  identity=$found
fi
[[ $identity == "Developer ID Application"* ]] ||
  fail "RELEASE_SIGN_IDENTITY must be a Developer ID Application identity."

# Prints "<release id> <draft> <asset names> <digest of the DMG>" for every release of the tag.
releases() {
  "$GH" api "repos/$repo/releases?per_page=100" --jq '.[] | select(.tag_name == "'"$tag"'")
    | "\(.id) \(.draft) \([.assets[].name] | join(",") | if . == "" then "-" else . end) \([.assets[] | select(.name == "'"$dmg"'") | .digest] | first)"'
}

tag_commit() {
  "$GH" api "repos/$repo/commits/$tag" --jq .sha
}

# The one draft of this tag, holding the DMG and nothing else. Prints its ID and the DMG's digest.
# Fails for a published release, so a public download is never replaced.
draft() {
  local found id state assets digest
  found=$(releases)
  [[ -n $found ]] || fail "No release for $tag in $repo."
  [[ $(wc -l <<< "$found") -eq 1 ]] || fail "More than one release for $tag. Delete the extra drafts first."
  read -r id state assets digest <<< "$found"
  [[ $state == true ]] || fail "Release $tag is not a draft."
  [[ $assets == "$dmg" ]] || fail "Draft release $tag must hold $dmg and nothing else. It holds: $assets"
  echo "$id $digest"
}

checked=$(draft)
read -r release_id draft_digest <<< "$checked"
commit=$(tag_commit)
# "behind" or "identical" means that main contains the tagged commit.
[[ $("$GH" api "repos/$repo/compare/main...$commit" --jq .status) =~ ^(behind|identical)$ ]] ||
  fail "The commit of $tag is not on main."

work=$(mktemp -d)
mount="$work/mount"
cleanup() {
  [[ ! -d $mount ]] || hdiutil detach "$mount" -quiet -force 2> /dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
trap 'echo "Interrupted. The release was not published." >&2; exit 1' HUP INT TERM

signed="$out_dir/$dmg"
sha=""
if [[ -f $signed && $draft_digest == "sha256:$(shasum -a 256 "$signed" | cut -d ' ' -f 1)" ]]; then
  sha=${draft_digest#sha256:}
  echo "The draft already holds the DMG that was signed on this Mac: $signed"
else
  echo "Downloading $dmg from the draft release in ${repo}…"
  "$GH" release download "$tag" --pattern "$dmg" --dir "$work/download"
  unsigned="$work/download/$dmg"
  [[ $draft_digest == "sha256:$(shasum -a 256 "$unsigned" | cut -d ' ' -f 1)" ]] ||
    fail "The downloaded DMG is not the one the draft listed."

  # Only a DMG that the release workflow built from this tag is signed.
  "$GH" attestation verify "$unsigned" --repo "$repo" --source-ref "refs/tags/$tag" --source-digest "$commit" \
    --signer-workflow "$repo/.github/workflows/release.yml" --deny-self-hosted-runners > /dev/null ||
    fail "$dmg was not built by the release workflow of $repo from $tag."
  hdiutil verify -quiet "$unsigned"

  # Only the app is taken from the DMG. The rest is put together again as "make dmg" does.
  staging="$work/staging"
  app="$staging/Mailbell.app"
  mkdir "$mount" "$staging" "$staging/.background"
  hdiutil attach "$unsigned" -readonly -nobrowse -noautoopen -mountpoint "$mount" -quiet
  [[ -d "$mount/Mailbell.app" && ! -L "$mount/Mailbell.app" ]] || fail "$dmg has no Mailbell.app."
  ditto "$mount/Mailbell.app" "$app"
  hdiutil detach "$mount" -quiet
  rmdir "$mount"
  ln -s /Applications "$staging/Applications"
  cp Resources/dmg/background.tiff "$staging/.background/background.tiff"
  cp Resources/dmg/DS_Store "$staging/.DS_Store"

  plist="$app/Contents/Info.plist"
  read_plist() {
    /usr/libexec/PlistBuddy -c "Print :$1" "$plist"
  }
  [[ -f "$app/Contents/MacOS/Mailbell" && ! -L "$app/Contents/MacOS/Mailbell" ]] || fail "The app has no executable."
  [[ $(read_plist CFBundleIdentifier) == com.samzong.mailbell ]] || fail "The app has an unexpected bundle identifier."
  [[ $(read_plist CFBundleShortVersionString) == "${version%%-*}" ]] || fail "The app version does not match $tag."
  [[ -n $(read_plist MailbellGoogleClientID) ]] || fail "The app has no OAuth client ID."
  "$CODESIGN" --verify --deep --strict "$app" || fail "The app from CI has a broken signature."

  echo
  echo "Repository: $repo"
  echo "Release:    $tag at commit $commit, on main"
  echo "Build:      verified as built by .github/workflows/release.yml from that tag"
  echo "Identity:   $identity"
  if [[ $confirm == true ]]; then
    read -r -p "Sign this build with that identity? [y/N] " answer || answer=""
    [[ $answer == [yY] ]] || fail "Nothing was signed."
  fi

  # Submits a file for notarization and fails unless Apple accepts it.
  notarize() {
    local result status
    result=$(notarytool submit "$1" --keychain-profile "$notary_profile" --wait --output-format json) || {
      echo "$result" >&2
      fail "Notarization of $(basename "$1") did not finish."
    }
    status=$(plutil -extract status raw -o - - <<< "$result" 2> /dev/null || true)
    if [[ $status != Accepted ]]; then
      echo "$result" >&2
      fail "Apple did not accept $(basename "$1"). Read the log with: xcrun notarytool log <id> --keychain-profile $notary_profile"
    fi
  }

  echo "Signing Mailbell.app…"
  CODE_SIGN_IDENTITY=$identity Scripts/codesign_app.sh "$app"

  # Staple the app as well as the DMG, so a copy in /Applications opens without a network check.
  echo "Notarizing Mailbell.app…"
  ditto -c -k --keepParent "$app" "$work/Mailbell.zip"
  notarize "$work/Mailbell.zip"
  stapler staple "$app"

  # The DMG reaches OUT_DIR only after the last check, so a file there is always fit to publish.
  echo "Building, signing and notarizing ${dmg}…"
  built="$work/$dmg"
  hdiutil create -volname Mailbell -srcfolder "$staging" -fs HFS+ -format UDZO -quiet "$built"
  "$CODESIGN" --force --sign "$identity" --timestamp "$built"
  notarize "$built"
  stapler staple "$built"
  stapler validate "$built"
  hdiutil verify -quiet "$built"
  "$SPCTL" --assess --type open --context context:primary-signature "$built" ||
    fail "Gatekeeper rejects the signed DMG."
  mkdir -p "$out_dir"
  mv -f "$built" "$signed"
  sha=$(shasum -a 256 "$signed" | cut -d ' ' -f 1)

  # The draft must still be the one that was checked: same release, still a draft, same DMG.
  [[ $(draft) == "$release_id $draft_digest" ]] || fail "The draft release changed while signing. Nothing was uploaded."
  echo "Uploading the signed DMG…"
  "$GH" release upload "$tag" "$signed" --clobber || fail "The upload failed and the draft may have no DMG now.
Upload it with: gh release upload $tag '$signed' --repo $repo
Then run this script again to publish."
fi

[[ $(draft) == "$release_id sha256:$sha" ]] ||
  fail "The draft release does not hold the signed DMG. It was not published."
[[ $(tag_commit) == "$commit" ]] || fail "Tag $tag moved while signing. The release was not published."

if [[ $publish == true ]]; then
  if [[ $version == *-* ]]; then
    "$GH" api --method PATCH "repos/$repo/releases/$release_id" \
      -F draft=false -F prerelease=true -f make_latest=false > /dev/null
  else
    "$GH" api --method PATCH "repos/$repo/releases/$release_id" \
      -F draft=false -F prerelease=false -f make_latest=true > /dev/null
  fi
  echo "Published $tag with the signed and notarized DMG."
else
  echo "Release $tag holds the signed and notarized DMG and is still a draft."
fi
echo "SHA-256: $sha"
echo "Signed DMG: $signed"
