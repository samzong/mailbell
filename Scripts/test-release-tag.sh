#!/usr/bin/env bash
set -euo pipefail

check="$PWD/Scripts/check-release-tag.sh"
sandbox=$(mktemp -d)
trap 'rm -r "$sandbox"' EXIT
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

reject() {
  set_version "${3:-${1%%-*}}" "$2"
  if "$check" "v$1" > /dev/null 2>&1; then
    echo "Unexpectedly accepted v$1 with build $2" >&2
    exit 1
  fi
}

reject 0.0.5 1
publish 0.0.4 4
reject 0.0.0 5
reject 0.0.4-rc.1 5
reject 0.0.5 4
reject 0.0.5 5 0.0.6
reject 0.0.5-beta.01 5
accept 0.0.5-alpha.1 5
publish 0.0.5-beta.2 6
accept 0.0.5-beta.10 7
accept 0.0.5-rc.1 7
publish 0.0.5-rc.10 8
reject 0.0.5-rc.2 9
reject 0.0.5-beta.11 9
accept 0.0.5 9
publish 0.0.5 9
accept 0.0.5 9
accept 0.0.10 10

git clone -q --depth 1 --no-tags "file://${check%/Scripts/*}" shallow
cd shallow
publish 0.0.4 4
reject 0.0.6 5
