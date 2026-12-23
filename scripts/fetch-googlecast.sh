#!/usr/bin/env bash
# Fetches the Google Cast iOS sender SDK 4.8.4 into Vendor/GoogleCast/, verified.
#
# Google's SDK has its own terms (https://developers.google.com/cast/docs/terms) and contains
# Google's fonts and logos, so it isn't in this repository. MovieTime and Finlet need it;
# FinletTV doesn't.
#
# The download is SRG SSR's repackaged copy of Google's dynamic SDK. That is the archive this app
# was built with, and its SHA-256 is published in their Package.swift. Google's own download is
#   https://dl.google.com/dl/chromecast/sdk/ios/GoogleCastSDK-ios-4.8.4_dynamic.zip
# but Google publishes no checksum for it. To use an archive you already have, from either place:
#   GOOGLECAST_ZIP=<path> scripts/fetch-googlecast.sh
#
# Either way the extracted files must match TREE, a hash of every file in the framework the app
# was built with. Idempotent: does nothing when that framework is already in place.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/Vendor/GoogleCast"
URL=https://github.com/SRGSSR/google-cast-sdk/releases/download/4.8.4/GoogleCast.xcframework.zip
SUM=c9c3a794e8585198b59c6bb7da5418a3194ffa1ffa6f9a1cbdf4dc0ea26dc6cf
TREE=f0af38783b075c32a78226adb6b416113000d9c2804bec418b35298e9b8f998c

# One hash over the sorted "<sha256>  ./<path>" list of every file.
tree_hash() {
  (cd "$1" && find . -type f ! -name .DS_Store -print0 | LC_ALL=C sort -z \
    | xargs -0 shasum -a 256 | shasum -a 256 | cut -d' ' -f1)
}

if [[ -d "$DEST/GoogleCast.xcframework" && "$(tree_hash "$DEST/GoogleCast.xcframework")" == "$TREE" ]]; then
  echo "Google Cast SDK 4.8.4 already present"
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

ZIP="${GOOGLECAST_ZIP:-$WORK/googlecast.zip}"
if [[ -z "${GOOGLECAST_ZIP:-}" ]]; then
  echo "Downloading the Google Cast SDK 4.8.4…"
  curl -fsSL --retry 3 -o "$ZIP" "$URL"
  echo "$SUM  $ZIP" | shasum -a 256 -c - >/dev/null
fi

unzip -q "$ZIP" -d "$WORK/x"
XC="$(find "$WORK/x" -name GoogleCast.xcframework -type d ! -path '*/__MACOSX/*' -print -quit)"
[[ -n "$XC" ]] || { echo "no GoogleCast.xcframework in the archive" >&2; exit 1; }
GOT="$(tree_hash "$XC")"
if [[ "$GOT" != "$TREE" ]]; then
  echo "the extracted SDK is not the one this app was built with (got $GOT)" >&2
  exit 1
fi

mkdir -p "$DEST"
rm -rf "$DEST/GoogleCast.xcframework"
mv "$XC" "$DEST/"
echo "Google Cast SDK 4.8.4 ready in $DEST"
