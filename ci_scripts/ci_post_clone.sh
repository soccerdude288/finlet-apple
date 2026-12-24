#!/bin/bash
# Xcode Cloud runs this after cloning. It fetches the two SDKs that aren't in git (only the ones
# the scheme links) and writes the signing file from the workflow's environment variables.
#
# Optional workflow variable:
#   APP_BUNDLE_ID   your bundle ID; without it the build uses the example one in App.xcconfig
set -euo pipefail

cd "${CI_PRIMARY_REPOSITORY_PATH:?this script is for Xcode Cloud}"

case "${CI_XCODE_SCHEME:-}" in
  MovieTime*) sdks=(googlecast) ;;
  FinletTV*)  sdks=(vlckit) ;;
  *)          sdks=(googlecast vlckit) ;;
esac
for sdk in "${sdks[@]}"; do
  "scripts/fetch-$sdk.sh"
done

if [[ -n "${APP_BUNDLE_ID:-}" ]]; then
  {
    echo "APP_BUNDLE_ID = $APP_BUNDLE_ID"
    echo "DEVELOPMENT_TEAM = ${CI_TEAM_ID:-}"
  } > Config/Signing.xcconfig
fi
