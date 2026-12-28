#!/usr/bin/env bash
# Builds an app and a zip for distribution in dist/.
#
#   ./scripts/bundle.sh [--dev] [version]     version defaults to the latest git tag, without the leading "v"
#
# Without --dev: D-Shift.app, a release build. With --dev: "D-Shift Dev.app", a debug build with its own bundle
# identifier, data folder, and API keys, so it can be installed next to the release app.
#
# ARCHS picks the architectures (default "arm64 x86_64", a universal app).
# Signing: set CODESIGN_IDENTITY to a "Developer ID Application: ..." identity to sign for distribution.
# Without it the app is ad-hoc signed, which runs fine locally but makes Gatekeeper warn on other Macs.
# Notarization (optional): also set NOTARY_PROFILE to a profile created with `xcrun notarytool store-credentials`.
set -euo pipefail

cd "$(dirname "$0")/.."

name="D-Shift"
identifier="com.kylejeong2.dshift"
configuration="release"
icon_flags=()
if [[ "${1:-}" == "--dev" ]]; then
  shift
  name="D-Shift Dev"
  identifier="com.kylejeong2.dshift.dev"
  configuration="debug"
  icon_flags=(--dev)
fi

version="${1:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
version="${version:-0.0.0}"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]]; then
  echo "Not a version number: $version" >&2
  exit 1
fi

read -ra archs <<<"${ARCHS:-arm64 x86_64}"
dist="dist"
app="$dist/$name.app"
zip="$dist/${name// /-}-$version.zip"

echo "Building $name $version ($configuration, ${archs[*]})"
rm -rf "$app" "$zip"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

# Build each architecture separately and merge, which works with the Command Line Tools alone. Copy each binary out
# before the next build, because newer toolchains put every architecture at the same path.
slices="$(mktemp -d)"
trap 'rm -rf "$slices"' EXIT
for arch in "${archs[@]}"; do
  swift build -c "$configuration" --arch "$arch" --product DShift
  cp "$(swift build -c "$configuration" --arch "$arch" --show-bin-path)/DShift" "$slices/$arch"
done
lipo -create -output "$app/Contents/MacOS/DShift" "$slices"/*

sed -e "s/__VERSION__/$version/g" -e "s/__NAME__/$name/g" -e "s/__IDENTIFIER__/$identifier/g" \
  Packaging/Info.plist > "$app/Contents/Info.plist"

iconset="$dist/AppIcon.iconset"
swift scripts/make-icon.swift "$iconset" ${icon_flags[@]+"${icon_flags[@]}"}
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
rm -rf "$iconset"

# Notarization rejects signatures without a secure timestamp, and ad-hoc signatures can't have one.
identity="${CODESIGN_IDENTITY:--}"
timestamp="--timestamp"
if [[ "$identity" == "-" ]]; then timestamp="--timestamp=none"; fi
codesign --force --options runtime --entitlements Packaging/DShift.entitlements "$timestamp" --sign "$identity" "$app"
codesign --verify --strict "$app"

ditto -c -k --keepParent "$app" "$zip"

if [[ -n "${NOTARY_PROFILE:-}" && "$identity" != "-" ]]; then
  xcrun notarytool submit "$zip" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$app"
  rm "$zip" && ditto -c -k --keepParent "$app" "$zip"
fi

echo "Built $app and $zip"
