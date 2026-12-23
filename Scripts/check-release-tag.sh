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

export LC_ALL=C

greater_number() {
  [[ ${#1} -gt ${#2} || ( ${#1} -eq ${#2} && "$1" > "$2" ) ]]
}

newer_version() {
  local -a next prior
  local i
  IFS=.- read -ra next <<< "$1"
  IFS=.- read -ra prior <<< "$2"
  for i in 0 1 2; do
    if [[ "${next[i]}" != "${prior[i]}" ]]; then
      greater_number "${next[i]}" "${prior[i]}"
      return
    fi
  done
  [[ "$2" == *-* ]] || return 1
  [[ "$1" == *-* ]] || return 0
  if [[ "${next[3]}" != "${prior[3]}" ]]; then
    [[ "${next[3]}" > "${prior[3]}" ]]
    return
  fi
  greater_number "${next[4]}" "${prior[4]}"
}

shallow=$(git rev-parse --is-shallow-repository)
if [[ "$shallow" == true ]]; then
  echo "Fetch the full release history with git fetch --unshallow --tags." >&2
  exit 1
fi

tags=$(git tag --list --sort=refname 'v*')
unexpected=""
for previous in $tags; do
  if [[ "$previous" != "$tag" && ! "$previous" =~ $pattern ]]; then
    unexpected="$unexpected $previous"
  fi
done
if [[ -n "$unexpected" ]]; then
  echo "Unexpected release tags:$unexpected. Rename or delete them so versions can be compared." >&2
  exit 1
fi

found_previous=false
for previous in $tags; do
  [[ "$previous" != "$tag" ]] || continue
  found_previous=true
  if ! newer_version "$version" "${previous#v}"; then
    echo "The release version must exceed $previous." >&2
    exit 1
  fi
  previous_build=$(git show "refs/tags/$previous:$plist" | plutil -extract CFBundleVersion raw -)
  if [[ ! "$previous_build" =~ ^[1-9][0-9]*$ ]] || ! greater_number "$build" "$previous_build"; then
    echo "CFBundleVersion must exceed build $previous_build from $previous." >&2
    exit 1
  fi
done
if [[ "$found_previous" == false ]]; then
  echo "No previous release tags found. Run git fetch --tags." >&2
  exit 1
fi

echo "version=$version"
