#!/usr/bin/env bash
set -euo pipefail

tag="${1:?Pass a release tag such as v1.2.3 or v1.2.3-rc.1}"
pattern='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-(alpha|beta|rc)\.[1-9][0-9]*)?$'
if [[ ! "$tag" =~ $pattern ]]; then
  echo "Invalid release tag: $tag" >&2
  exit 1
fi

version="${tag#v}"
plist=Resources/Info.plist
short_version=$(plutil -extract CFBundleShortVersionString raw "$plist")
build=$(plutil -extract CFBundleVersion raw "$plist")
if [[ "$short_version" != "${version%%-*}" || ! "$build" =~ ^[1-9][0-9]*$ ]]; then
  echo "Set CFBundleShortVersionString to ${version%%-*} and CFBundleVersion to a positive integer." >&2
  exit 1
fi

tags=$(git tag --list 'v[0-9]*')
for previous in $tags; do
  [[ "$previous" != "$tag" && "$previous" =~ $pattern ]] || continue
  previous_build=$(git show "refs/tags/$previous:$plist" | plutil -extract CFBundleVersion raw -)
  if [[ ! "$previous_build" =~ ^[1-9][0-9]*$ || "$build" -le "$previous_build" ]]; then
    echo "CFBundleVersion must exceed build $previous_build from $previous." >&2
    exit 1
  fi
done

echo "version=$version"
