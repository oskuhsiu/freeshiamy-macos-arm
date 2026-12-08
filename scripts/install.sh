#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
action=register
if [[ $# -eq 1 && "$1" == --select ]]; then
    action=select
elif [[ $# -ne 0 ]]; then
    printf 'Usage: %s [--select]\n' "$0" >&2
    exit 2
fi

app_name=FreeShiamy.app
bundle="$PWD/dist/$app_name"
setup="$PWD/dist/FreeShiAMySetup"
if [[ ! -d "$bundle" || ! -x "$setup" ]]; then
    printf 'Build FreeShiamy with ./scripts/build.sh first.\n' >&2
    exit 1
fi
codesign --verify --strict "$bundle"

input_methods="$HOME/Library/Input Methods"
destination="$input_methods/$app_name"
mkdir -p "$input_methods"

# Hold the lock through registration so a failed run cannot undo a newer installation.
lock="$input_methods/.freeshiamy-install.lock"
if ! mkdir "$lock"; then
    printf 'Could not acquire the installation lock at %s.\n' "$lock" >&2
    exit 1
fi
stage=
backup=
cleanup() {
    if [[ -d "$backup" ]]; then
        printf 'Previous installation retained at %s.\n' "$backup" >&2
    elif [[ -n "$stage" ]]; then
        rm -rf "$stage" || :
    fi
    rmdir "$lock"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

previous=
shopt -s nocasematch
for installed in "$input_methods"/*; do
    case "${installed##*/}" in
        "$app_name")
            if [[ -n "$previous" ]]; then
                printf 'Both %s and %s exist.\n' "$previous" "$installed" >&2
                exit 1
            fi
            previous="$installed"
            ;;
    esac
done
shopt -u nocasematch
if [[ ( -e "$destination" || -L "$destination" ) && ! "$destination" -ef "$previous" ]]; then
    printf 'A different app already exists at %s.\n' "$destination" >&2
    exit 1
fi
if [[ -n "$previous" ]]; then
    if [[ -L "$previous" ]] ||
       ! old_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$previous/Contents/Info.plist" 2>/dev/null)" ||
       [[ "$old_id" != org.freeshiamy.inputmethod.macos ]]; then
        printf 'A different app already exists at %s.\n' "$previous" >&2
        exit 1
    fi
fi

stage="$(mktemp -d "$input_methods/.freeshiamy-install.XXXXXXXX")"
staged_bundle="$stage/$app_name"

# Pass the parent directory to mv so an existing bundle cannot become a container.
place_bundle() {
    mv -n "$1" "$input_methods/" && [[ ! -e "$1" ]]
}

ditto "$bundle" "$staged_bundle"
codesign --verify --strict "$staged_bundle"
staged_identity="$(stat -f '%d:%i' "$staged_bundle")"
owns_destination() {
    [[ ! -L "$destination" && "$(stat -f '%d:%i' "$destination" 2>/dev/null)" == "$staged_identity" ]]
}

if [[ -n "$previous" ]]; then
    mkdir "$stage/previous"
    backup="$stage/previous/${previous##*/}"
    mv "$previous" "$backup"
fi
if ! place_bundle "$staged_bundle" || ! owns_destination; then
    printf 'Could not install at %s.\n' "$destination" >&2
    if [[ -n "$previous" ]]; then
        place_bundle "$backup"
    fi
    exit 1
fi
if ! "$setup" register "$destination" || ! owns_destination; then
    if ! owns_destination; then
        printf 'Installation changed at %s during registration.\n' "$destination" >&2
        exit 1
    fi
    mv "$destination" "$stage/failed.app"
    if [[ -n "$previous" ]]; then
        place_bundle "$backup"
        if ! "$setup" register "$previous"; then
            printf 'Restored %s but could not register it.\n' "$previous" >&2
        fi
    fi
    exit 1
fi
if [[ -n "$backup" ]]; then
    rm -rf "$backup"
fi
printf 'Installed %s\n' "$destination"
if [[ "$action" == select ]]; then
    "$setup" select "$destination"
fi
