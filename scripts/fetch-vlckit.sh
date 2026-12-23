#!/usr/bin/env bash
# Fetches VLCKit (Live TV's playback engine) into Vendor/VLCKit/, verified and thinned.
#
#   VLCKit 4.0.0a26 -> Vendor/VLCKit/VLCKit.xcframework  (Finlet iOS/iPadOS AND FinletTV tvOS)
#
# VLCKit 4 is one framework for every Apple platform (VLCKit 3 shipped MobileVLCKit and
# TVVLCKit separately). Finlet moved to it on 2026-11-27 for Picture in Picture, which
# VLCKit 3 does not have. It is an ALPHA, from VideoLAN's "unstable"
# channel.
#
# Not committed: the archive is 910 MB and one binary is over GitHub's 100 MB file limit.
# The URL and SHA-256 are the official CocoaPods spec's (Specs/5/f/4/VLCKit/4.0.0a26).
# It is a dynamic framework, which is what LGPL-2.1 needs for App Store distribution.
#
# Thinning: only the iOS and tvOS slices are kept (macOS, watchOS, visionOS dropped), each
# reduced to arm64 (device, and Apple-silicon simulators); dSYMs are dropped. Xcode re-signs
# the framework on embed.
#
# Idempotent: does nothing when Vendor/VLCKit/VERSION.txt already names this version.
# VideoLAN's mirror can be slow: the download took about 15 minutes on 2026-11-27.
# VLCKIT_ZIP=<path> reuses an archive already downloaded (it is still checksummed).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/Vendor/VLCKit"
STAMP="VLCKit 4.0.0a26 20261109-1916 (iOS + tvOS, arm64 device + arm64 simulator)"
URL=https://download.videolan.org/cocoapods/unstable/VLCKit-4.0-20261109-1916.zip
SUM=1fec7232f88e706f44d9a015133e08d742166eb2666cb44915c9f570bf339463

if [[ -f "$DEST/VERSION.txt" ]] && grep -qF "$STAMP" "$DEST/VERSION.txt" \
   && [[ -d "$DEST/VLCKit.xcframework" ]]; then
  echo "VLCKit already present: $STAMP"
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

ZIP="${VLCKIT_ZIP:-$WORK/vlckit.zip}"
if [[ -z "${VLCKIT_ZIP:-}" ]]; then
  echo "Downloading VLCKit 4.0.0a26 (910 MB)…"
  curl -fsSL --retry 3 -o "$ZIP" "$URL"
fi
echo "$SUM  $ZIP" | shasum -a 256 -c - >/dev/null
mkdir -p "$WORK/x"
unzip -q "$ZIP" 'VLCKit.xcframework/*' COPYING.txt -d "$WORK/x"
XC="$WORK/x/VLCKit.xcframework"
PLIST="$XC/Info.plist"

# Drop every slice that is not iOS or tvOS, from the plist and from the disk.
i=0
while /usr/libexec/PlistBuddy -c "Print :AvailableLibraries:$i" "$PLIST" >/dev/null 2>&1; do
  platform=$(/usr/libexec/PlistBuddy -c "Print :AvailableLibraries:$i:SupportedPlatform" "$PLIST")
  if [[ "$platform" == ios || "$platform" == tvos ]]; then
    i=$((i + 1))
  else
    id=$(/usr/libexec/PlistBuddy -c "Print :AvailableLibraries:$i:LibraryIdentifier" "$PLIST")
    rm -rf "${XC:?}/$id"
    /usr/libexec/PlistBuddy -c "Delete :AvailableLibraries:$i" "$PLIST"
  fi
done

# Keep arm64 only, then rename the slice folders so they describe what is left.
find "$XC" -name dSYMs -type d -prune -exec rm -rf {} +
i=0
while /usr/libexec/PlistBuddy -c "Print :AvailableLibraries:$i" "$PLIST" >/dev/null 2>&1; do
  id=$(/usr/libexec/PlistBuddy -c "Print :AvailableLibraries:$i:LibraryIdentifier" "$PLIST")
  variant=$(/usr/libexec/PlistBuddy -c "Print :AvailableLibraries:$i:SupportedPlatformVariant" "$PLIST" 2>/dev/null || true)
  bin="$XC/$id/VLCKit.framework/VLCKit"
  if [[ "$(lipo -archs "$bin")" != "arm64" ]]; then
    lipo "$bin" -thin arm64 -output "$bin.thin"
    mv "$bin.thin" "$bin"
  fi
  rm -rf "$XC/$id/VLCKit.framework/_CodeSignature"
  newid="${id%%-*}-arm64${variant:+-$variant}"
  /usr/libexec/PlistBuddy -c "Delete :AvailableLibraries:$i:SupportedArchitectures" \
    -c "Add :AvailableLibraries:$i:SupportedArchitectures array" \
    -c "Add :AvailableLibraries:$i:SupportedArchitectures:0 string arm64" \
    -c "Set :AvailableLibraries:$i:LibraryIdentifier $newid" "$PLIST"
  /usr/libexec/PlistBuddy -c "Delete :AvailableLibraries:$i:DebugSymbolsPath" "$PLIST" 2>/dev/null || true
  [[ "$id" == "$newid" ]] || mv "$XC/$id" "$XC/$newid"
  i=$((i + 1))
done

rm -rf "$DEST"
mkdir -p "$DEST"
mv "$XC" "$DEST/"
cp "$WORK/x/COPYING.txt" "$DEST/COPYING.txt"
cat > "$DEST/VERSION.txt" <<EOF
$STAMP
Fetched by scripts/fetch-vlckit.sh (VideoLAN's CocoaPods binary, SHA-256 verified). LGPL-2.1.
EOF
du -sh "$DEST"/*.xcframework
ls "$DEST/VLCKit.xcframework"
echo "VLCKit ready in $DEST"
