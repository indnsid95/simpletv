#!/usr/bin/env bash
# Packs the Linux build into one double-click file: SimpleTV-linux-x86_64.AppImage
# The video library (libmpv) and the codecs it needs are packed inside,
# so nothing has to be installed on the computer that runs it.
#
#   bash packaging/make_appimage.sh [bundle_dir] [output_file]
set -euo pipefail

BUNDLE="${1:-build/linux/x64/release/bundle}"
OUT="${2:-SimpleTV-linux-x86_64.AppImage}"
HERE="$(cd "$(dirname "$0")" && pwd)"
APPDIR="$(pwd)/AppDir"

rm -rf "$APPDIR"
mkdir -p "$APPDIR/usr/lib"
cp -r "$BUNDLE"/. "$APPDIR/"

# --- the video library and everything it needs, except basic system parts
MPV="${MPV_PATH:-}"
if [ -z "$MPV" ]; then MPV="$(ldconfig -p | awk '/libmpv\.so\.2 /{print $NF; exit}')"; fi
if [ -z "$MPV" ]; then MPV="$(ldconfig -p | awk '/libmpv\.so/{print $NF; exit}')"; fi
if [ -z "$MPV" ]; then echo "libmpv not found (install libmpv-dev)"; exit 1; fi
cp -L "$MPV" "$APPDIR/usr/lib/"
# keep the usual name too, for programs that look for it
( cd "$APPDIR/usr/lib" && ln -sf "$(basename "$MPV")" libmpv.so )

SKIP='^(linux-vdso|ld-linux|libc\.so|libm\.so|libdl\.so|libpthread|librt\.so|libresolv|libutil|libgcc_s|libstdc\+\+|libGL|libEGL|libGLX|libGLdispatch|libOpenGL|libX11|libxcb|libXau|libXdmcp|libXext|libXrender|libXfixes|libXi|libXrandr|libXinerama|libXcursor|libXss|libXv|libxkbcommon|libdrm|libwayland|libgbm|libvulkan|libva|libvdpau|libOpenCL|libnvidia|libcuda|libasound|libpulse|libjack|libpipewire|libglib|libgobject|libgio|libgmodule|libgtk|libgdk|libpango|libcairo|libharfbuzz|libfontconfig|libfreetype|libexpat|libz\.so|libsystemd|libudev|libdbus|libselinux|libmount|libblkid|libffi|libpcre|libuuid|libcap|libgcrypt|libgpg-error|liblzma|libzstd|libbz2)'
ldd "$MPV" | awk '/=> \//{print $1" "$3}' | while read -r name path; do
  if ! printf '%s\n' "$name" | grep -Eq "$SKIP"; then
    cp -Ln "$path" "$APPDIR/usr/lib/" 2>/dev/null || true
  fi
done
echo "Packed $(ls "$APPDIR/usr/lib" | wc -l) libraries"

# --- how the file starts
cat > "$APPDIR/AppRun" <<'EOF'
#!/bin/sh
HERE="$(dirname "$(readlink -f "$0")")"
export LD_LIBRARY_PATH="$HERE/usr/lib:$HERE/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
cd "$HERE"
exec "$HERE/simple_tv" "$@"
EOF
chmod +x "$APPDIR/AppRun" "$APPDIR/simple_tv"

cp "$HERE/simpletv.png" "$APPDIR/simpletv.png"
cp "$HERE/simpletv.png" "$APPDIR/.DirIcon"
cat > "$APPDIR/simpletv.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=SimpleTV
Comment=Simple IPTV player
Exec=simple_tv
Icon=simpletv
Categories=AudioVideo;Video;TV;
Terminal=false
EOF

# --- wrap it into one file
if [ "${SKIP_PACK:-0}" = "1" ]; then echo "AppDir ready (packing skipped)"; exit 0; fi
if [ ! -x ./appimagetool ]; then
  wget -q -O appimagetool https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage
  chmod +x appimagetool
fi
ARCH=x86_64 ./appimagetool --appimage-extract-and-run --no-appstream "$APPDIR" "$OUT"
echo "Made $OUT"
