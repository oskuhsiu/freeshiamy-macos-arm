#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
root="$PWD"
mkdir -p "$root/.build/ModuleCache" "$root/dist"
export CLANG_MODULE_CACHE_PATH="$root/.build/ModuleCache"

swift build --build-system native --manifest-cache local --configuration release --arch arm64 "$@"
bin_path="$(swift build --build-system native --manifest-cache local --configuration release --arch arm64 "$@" --show-bin-path)"
stage="$(mktemp -d "$root/dist/.build.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app_name=FreeShiamy.app
bundle="$stage/$app_name"

mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
plutil -lint App/Info.plist App/Localizations/*.lproj/InfoPlist.strings
cp App/Info.plist "$bundle/Contents/Info.plist"
cp "$bin_path/FreeShiAMyIME" "$bundle/Contents/MacOS/FreeShiAMyIME"
cp docs/data/freeshiamy.cin docs/data/cht_spells.cin "$bundle/Contents/Resources/"
ditto docs/data/opencc "$bundle/Contents/Resources/opencc"
ditto App/Localizations "$bundle/Contents/Resources"
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
lipo -verify_arch arm64 "$bundle/Contents/MacOS/FreeShiAMyIME"

destination="$root/dist/$app_name"
rm -rf "$destination"
mv "$bundle" "$destination"
cp "$bin_path/FreeShiAMySetup" "$root/dist/FreeShiAMySetup"
printf 'Built %s\n' "$destination"
