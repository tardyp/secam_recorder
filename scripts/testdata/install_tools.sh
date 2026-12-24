#!/bin/sh
# Installs vhs-decode into test_data/tools, behind the wrapper test_data/tools/vhs-decode.
# Release 0.4.0 has no SECAM mode, hence a pinned nightly build.
set -e
cd "$(dirname "$0")/../.."
tools="$PWD/test_data/tools"
build=nightly-2026-12-08 commit=15e480ac00941d135f283fbfa1b98dd420097a74
mkdir -p "$tools"

works() { "$tools/vhs-decode" --system SECAM --help 2>/dev/null | grep -q -- --tape_format; }
wrap() { printf '#!/bin/sh\nexec %s "$@"\n' "$1" > "$tools/vhs-decode"; chmod +x "$tools/vhs-decode"; }

if [ -x "$tools/vhs-decode" ] && works; then exit 0; fi

if [ ! -d "$tools/decode.app" ]; then
    dmg="$tools/decode.dmg" mount="$(mktemp -d)"
    curl -fL -o "$dmg" "https://github.com/oyvindln/vhs-decode/releases/download/$build/decode_${build}_macos_arm64.dmg" &&
        hdiutil attach -nobrowse -readonly -mountpoint "$mount" "$dmg" >/dev/null &&
        { cp -R "$mount"/*.app "$tools/"; hdiutil detach "$mount" >/dev/null; }
    rm -f "$dmg"
fi
exe="$(find "$tools"/*.app -type f -perm +111 -path '*Contents/MacOS/*' | head -1)"
if [ -n "$exe" ]; then
    wrap "'$exe' vhs"
    if works; then exit 0; fi
fi

echo "the prebuilt binary does not run here, building vhs-decode from source" >&2
uv venv "$tools/vhs-venv"
uv pip install --python "$tools/vhs-venv" "git+https://github.com/oyvindln/vhs-decode@$commit"
wrap "'$tools/vhs-venv/bin/vhs-decode'"
works || { echo "vhs-decode could not be installed" >&2; exit 1; }
