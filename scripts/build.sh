#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
root="$PWD"
mkdir -p "$root/.build/obj" "$root/dist"

stage="$(mktemp -d "$root/dist/.build.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT

fsdb="$root/.build/freeshiamy.fsdb"
python3 scripts/compile_dict.py docs/data "$fsdb"

embed_s="$stage/fs_embedded_dict.S"
cat > "$embed_s" <<EOF
.section __TEXT,__const
.globl _fs_embedded_dict_start
.globl _fs_embedded_dict_end
.p2align 3
_fs_embedded_dict_start:
.incbin "$fsdb"
_fs_embedded_dict_end:
EOF

clang -Oz -flto -fobjc-arc -fno-exceptions -fno-unwind-tables -fno-asynchronous-unwind-tables \
    -fno-objc-msgsend-selector-stubs -fvisibility=hidden \
    -arch arm64 -mmacosx-version-min=12.0 -DFS_NO_TEXT_LOADER \
    -Wl,-dead_strip -Wl,-no_data_const \
    -framework AppKit -framework InputMethodKit -framework Foundation -lcompression \
    Sources/CFreeShiAMyCore/fs_dict.c \
    Sources/CFreeShiAMyCore/fs_engine.c \
    Sources/FreeShiAMyIME/FreeShiAMyApp.m \
    Sources/FreeShiAMyIME/FreeShiAMyInputController.m \
    Sources/FreeShiAMyIME/CandidatePanel.m \
    "$embed_s" \
    -o "$stage/FreeShiAMyIME"
strip "$stage/FreeShiAMyIME"

clang -Oz -flto -fno-exceptions -fno-unwind-tables -fno-asynchronous-unwind-tables \
    -fvisibility=hidden -arch arm64 -mmacosx-version-min=12.0 \
    -Wl,-dead_strip -Wl,-no_data_const \
    -framework Carbon -framework CoreFoundation \
    Sources/FreeShiAMySetup/main.m \
    -o "$stage/FreeShiAMySetup"
strip "$stage/FreeShiAMySetup"

app_name=FreeShiamy.app
bundle="$stage/$app_name"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources/opencc"

plutil -lint App/Info.plist App/Localizations/*.lproj/InfoPlist.strings
plutil -convert binary1 -o "$bundle/Contents/Info.plist" App/Info.plist
cp "$stage/FreeShiAMyIME" "$bundle/Contents/MacOS/FreeShiAMyIME"
cp docs/data/opencc/LICENSE docs/data/opencc/SOURCE "$bundle/Contents/Resources/opencc/"
ditto App/Localizations "$bundle/Contents/Resources"

codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
lipo -verify_arch arm64 "$bundle/Contents/MacOS/FreeShiAMyIME"

destination="$root/dist/$app_name"
rm -rf "$destination"
mv "$bundle" "$destination"
cp "$stage/FreeShiAMySetup" "$root/dist/FreeShiAMySetup"
printf 'Built %s\n' "$destination"
