#!/usr/bin/env bash
set -euo pipefail

tools=$(mktemp -d)
trap 'rm -rf "$tools"' EXIT

install_tool() {
  local asset=$1 checksum=$2 binary=$3
  curl -fsSL --retry 3 "https://github.com/$asset" -o "$tools/archive"
  printf '%s  %s\n' "$checksum" "$tools/archive" | shasum -a 256 -c -
  tar -xf "$tools/archive" -C "$tools" --strip-components "$4" "$binary"
}

install_tool realm/SwiftLint/releases/download/0.65.1/portable_swiftlint.zip \
  c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0 swiftlint 0
install_tool nicklockwood/SwiftFormat/releases/download/0.64.8/swiftformat.zip \
  0e72c4bbd35c795723fcb1d9baf672eecac1a9569fed1bd8afc2f79f0c0ce67b swiftformat 0
install_tool rhysd/actionlint/releases/download/v1.7.12/actionlint_1.7.12_darwin_arm64.tar.gz \
  aba9ced2dee8d27fecca3dc7feb1a7f9a52caefa1eb46f3271ea66b6e0e6953f actionlint 0
install_tool koalaman/shellcheck/releases/download/v0.12.0/shellcheck-v0.12.0.darwin.aarch64.tar.gz \
  c014f7e5f766d68c9ce6f2cd322f8c2b7e531dc7ad7f008b30ec76b6d606a307 shellcheck-v0.12.0/shellcheck 1

export PATH="$tools:$PATH"
actionlint
shellcheck Scripts/*.sh
Scripts/test-release-tag.sh
make check
Scripts/test-install.sh
Scripts/test-sign-release.sh
