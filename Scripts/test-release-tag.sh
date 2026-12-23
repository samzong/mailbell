#!/usr/bin/env bash
set -euo pipefail

check="$PWD/Scripts/check-release-tag.sh"
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
cd "$sandbox"
git init -q
mkdir Resources
plist=Resources/Info.plist

set_version() {
  plutil -create xml1 "$plist"
  plutil -replace CFBundleShortVersionString -string "$1" "$plist"
  plutil -replace CFBundleVersion -string "$2" "$plist"
}

publish() {
  set_version "${1%%-*}" "$2"
  git add "$plist"
  tree=$(git write-tree)
  git -c tag.gpgSign=false tag "v$1" "$tree"
}

accept() {
  set_version "${1%%-*}" "$2"
  result=$("$check" "v$1")
  [[ "$result" == "version=$1" ]]
}

# reject <version> <build> <expected error> [short version]
reject() {
  local output
  set_version "${4:-${1%%-*}}" "$2"
  if output=$("$check" "v$1" 2>&1); then
    echo "Unexpectedly accepted v$1 with build $2" >&2
    exit 1
  fi
  if [[ "$output" != *"$3"* ]]; then
    echo "Rejected v$1 with build $2 for another reason: $output" >&2
    exit 1
  fi
}

reject 0.0.5 1 "No previous release tags found."
publish 0.0.4 4
reject 0.0.0 5 "must exceed v0.0.4."
reject 0.0.4-rc.1 5 "must exceed v0.0.4."
reject 0.0.5 4 "must exceed build 4 from v0.0.4."
reject 0.0.5 5 "Set CFBundleShortVersionString to 0.0.5" 0.0.6
reject 0.0.5 05 "CFBundleVersion to a positive integer."
reject 0.0.5-beta.01 5 "Invalid release tag"
if output=$("$check" 0.0.5 2>&1) || [[ "$output" != *"Invalid release tag"* ]]; then
  echo "A tag without v was not rejected as invalid: $output" >&2
  exit 1
fi
accept 0.0.5-alpha.1 5
publish 0.0.5-beta.2 6
accept 0.0.5-beta.10 7
accept 0.0.5-rc.1 7
publish 0.0.5-rc.10 8
reject 0.0.5-rc.2 9 "must exceed v0.0.5-rc.10."
reject 0.0.5-beta.11 9 "must exceed v0.0.5-rc.10."
accept 0.0.5 9
publish 0.0.5 9
accept 0.0.5 9
accept 0.0.10 10
publish 0.9.0 10
accept 0.10.0 11
publish 0.10.1-rc.0 11
publish 1.2 11
publish next 11
reject 0.10.1 12 "Unexpected release tags: v0.10.1-rc.0 v1.2 vnext."
git tag -d v0.10.1-rc.0 v1.2 vnext > /dev/null
accept 0.10.1 12

git clone -q --depth 1 --no-tags "file://${check%/Scripts/*}" shallow
cd shallow
publish 0.0.4 4
reject 0.0.6 5 "Fetch the full release history"
