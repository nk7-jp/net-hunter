#!/bin/sh
# Builds Net Hunter. Run from anywhere; the app ends up in build/Build/Products/Debug/.
# If .signing-team (one line: your Apple Development team ID) exists, the app is signed with it,
# so macOS keeps permissions such as location across rebuilds. Otherwise it is signed ad hoc.
set -e
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
xcodegen generate
if [ -s .signing-team ]; then
  set -- DEVELOPMENT_TEAM="$(cat .signing-team)" CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development"
else
  echo "note: .signing-team がないので ad hoc 署名でビルドします（作り直すたびに位置情報の許可が外れます）" >&2
  set --
fi
xcodebuild -project NetHunter.xcodeproj -scheme NetHunter -configuration Debug -derivedDataPath build "$@" build
