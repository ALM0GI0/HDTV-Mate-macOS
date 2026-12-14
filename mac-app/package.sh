#!/bin/bash
# Builds a self-contained "HDTV Mate.app" in ./dist for the Mac it runs on
# (Apple Silicon or Intel, macOS 13 or newer). Everything is inside the app: the
# hdtvmate driver, tuner firmware, the Python tools plus a private Python, a small
# ffmpeg with the AC-4 decoder, and the mpv player libraries (taken from IINA's
# prebuilt release). Building needs only Apple's command line tools and internet;
# no Homebrew. Nothing needs to be installed on the Mac that runs the app.
#
#   bash package.sh                     personal build: stock firmware + AC-4 decoder built in
#   PUBLIC=1 bash package.sh            shareable build: generic firmware, AC-4 installed from Settings
#   SIGN_ID="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=hdtvmate bash package.sh
#   APP_VERSION=0.2 PUBLIC=1 bash package.sh   stamp a version number (the GitHub release workflow does this)
#                                       signed + notarized (opens normally on any Mac)
#
# To get an Intel version, run this script on the Intel Mac (see make-kit.sh).
set -euo pipefail
cd "$(dirname "$0")"
HERE="$PWD"
ROOT="$(cd .. && pwd)"
DRIVER="$ROOT/driver"
ARCH="$(uname -m)"                                   # arm64 or x86_64
PYARCH=$([ "$ARCH" = arm64 ] && echo aarch64 || echo x86_64)
BUILD="$HERE/.build/pkg-$ARCH"
OUT="$HERE/dist"
APP="$OUT/HDTV Mate.app"
PUBLIC="${PUBLIC:-0}"
NCPU="$(sysctl -n hw.ncpu)"
mkdir -p "$BUILD"

# Pinned downloads. Each cached copy lives in a folder named after its version, so
# changing a version here fetches it again instead of reusing an old copy.
LIBUSB_VERSION=1.0.27
MPV_HEADERS=v0.37.0                   # libmpv API headers (mpv-player/mpv tag)
IINA_VERSION=1.5.1                    # the mpv player libraries come from IINA's release
IINA_SHA256=f414507ec60bcfeda3a9f539f74470253e31b619d031e7a9e9a71519da1598cd   # IINA.v1.5.1.dmg
PBS_TAG=20261110                      # python-build-standalone release (checked against its SHA256SUMS)
PY_VERSION=3.13.18
FFMPEG_AC4_COMMIT=cd6bcf9b2b2ec74e1c9f588d181c295d56c9b19d   # ferrellsl/ffmpeg-ac4, branch ffmpeg-6.0.1

say() { echo "$*"; }
# On GitHub Actions, errors also go on the run's summary page as annotations, which
# anyone can read (the full log needs a sign-in with admin rights).
annotate() {
    [ -n "${GITHUB_ACTIONS:-}" ] || return 0
    printf '::error title=package.sh::%s\n' "$(printf '%s' "$*" | sed 's/%/%25/g' | tr '\n' ' ')"
}
annotate_log() {   # the first error lines of a build log, each as an annotation
    [ -n "${GITHUB_ACTIONS:-}" ] && [ -f "$1" ] || return 0
    { grep -E "error|Error|ERROR" "$1" || true; } | head -n 15 | while IFS= read -r l; do annotate "$l"; done
}
fail() { echo; echo "ERROR: $*"; annotate "$*"; exit 1; }
sha256_is() { [ "$(shasum -a 256 "$1" | awk '{print $1}')" = "$2" ]; }   # file expected-hash

say "1/8 Checking tools ($ARCH, macOS $(sw_vers -productVersion))"
xcode-select -p >/dev/null 2>&1 || { xcode-select --install || true; fail "Install Apple's command line tools (a window just opened), then run this again."; }
[ -f "$DRIVER/dvb-usb-it9303-01.fw" ] || fail "Missing $DRIVER/dvb-usb-it9303-01.fw"
DEPS="$BUILD/deps"
USB="$DEPS/libusb-$LIBUSB_VERSION"
MPVINC="$DEPS/mpv-headers-$MPV_HEADERS"
MPVLIBS="$DEPS/mpvlibs-iina-$IINA_VERSION"
mkdir -p "$MPVINC/mpv"

say "2/8 Getting libusb and the mpv player libraries (first time only)"
if [ ! -f "$USB/lib/libusb-1.0.a" ]; then
    ( cd "$BUILD" && rm -rf "libusb-$LIBUSB_VERSION" \
      && curl -fsSL "https://github.com/libusb/libusb/releases/download/v$LIBUSB_VERSION/libusb-$LIBUSB_VERSION.tar.bz2" | tar -xj \
      && cd "libusb-$LIBUSB_VERSION" && ./configure --prefix="$USB" --disable-shared --enable-static >"$BUILD/libusb-build.log" 2>&1 \
      && make -j"$NCPU" >>"$BUILD/libusb-build.log" 2>&1 && make install >>"$BUILD/libusb-build.log" 2>&1 ) \
      || { tail -n 30 "$BUILD/libusb-build.log" 2>/dev/null || true; annotate_log "$BUILD/libusb-build.log"; fail "libusb build failed"; }
fi
for h in client.h render.h render_gl.h; do
    [ -f "$MPVINC/mpv/$h" ] || curl -fsSL "https://raw.githubusercontent.com/mpv-player/mpv/$MPV_HEADERS/libmpv/$h" -o "$MPVINC/mpv/$h" \
        || fail "couldn't download mpv header $h"
done
if ! ls "$MPVLIBS"/libmpv*.dylib >/dev/null 2>&1; then
    DMGURL="https://github.com/iina/iina/releases/download/v$IINA_VERSION/IINA.v$IINA_VERSION.dmg"
    say "   downloading $(basename "$DMGURL")…"
    curl -fsSL "$DMGURL" -o "$BUILD/iina.dmg" || fail "couldn't download $DMGURL (it provides the mpv player libraries)"
    sha256_is "$BUILD/iina.dmg" "$IINA_SHA256" \
        || { rm -f "$BUILD/iina.dmg"; fail "$(basename "$DMGURL") doesn't match its pinned SHA-256"; }
    rm -rf "$MPVLIBS" "$MPVLIBS.tmp"; mkdir -p "$MPVLIBS.tmp"
    MNT="$(mktemp -d)"
    hdiutil attach -nobrowse -readonly -noautoopen -mountpoint "$MNT" "$BUILD/iina.dmg" >/dev/null
    IINA="$(find "$MNT" -maxdepth 1 -name '*.app' | head -1)"
    cp "$IINA"/Contents/Frameworks/*.dylib "$MPVLIBS.tmp/" 2>/dev/null || true
    hdiutil detach "$MNT" -quiet || true
    rm -f "$BUILD/iina.dmg"
    ls "$MPVLIBS.tmp"/libmpv*.dylib >/dev/null 2>&1 || fail "IINA's download didn't contain libmpv"
    mv "$MPVLIBS.tmp" "$MPVLIBS"
fi
LIBMPV="$(ls "$MPVLIBS"/libmpv*.dylib | head -1)"
lipo -archs "$LIBMPV" | grep -q "$ARCH" || fail "IINA's libmpv has no $ARCH slice ($(lipo -archs "$LIBMPV"))"
mkdir -p "$DEPS/mpvlink"; ln -sf "$LIBMPV" "$DEPS/mpvlink/libmpv.dylib"

say "3/8 Building the hdtvmate driver and the app"
CFL=(-O2 -std=gnu11 -I"$DRIVER/shim" -I"$DRIVER/vendor" -I"$USB/include/libusb-1.0"
     -Wno-switch -Wno-incompatible-pointer-types-discards-qualifiers -Wno-unused-value
     -Wno-sometimes-uninitialized -Wno-parentheses -Wno-enum-compare -Wno-unknown-warning-option)
clang "${CFL[@]}" "$DRIVER/src/hdtvmate.c" "$DRIVER/vendor/cxd2878.c" "$DRIVER/vendor/alp_user.c" \
      -o "$BUILD/hdtvmate" "$USB/lib/libusb-1.0.a" -lz -lpthread -lobjc \
      -framework IOKit -framework CoreFoundation -framework Security >"$BUILD/hdtvmate-build.log" 2>&1 \
      || { cat "$BUILD/hdtvmate-build.log"; annotate_log "$BUILD/hdtvmate-build.log"; fail "hdtvmate build failed"; }
SFLAGS=(-c release --scratch-path "$HERE/.build/swift-$ARCH"
        -Xcc "-I$MPVINC" -Xcc -DGL_SILENCE_DEPRECATION
        -Xswiftc -Xcc -Xswiftc "-I$MPVINC"
        -Xlinker "-L$DEPS/mpvlink" -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
# A failed build must stop here: otherwise an older binary left in .build would be packaged.
SWLOG="$BUILD/swift-build.log"
if ! swift build "${SFLAGS[@]}" >"$SWLOG" 2>&1; then
    grep -E "error|warning: unable" "$SWLOG" || tail -n 40 "$SWLOG"
    annotate_log "$SWLOG"
    fail "the app didn't build (full log: $SWLOG)"
fi
grep -E "error|warning: unable" "$SWLOG" || true
SWBIN="$(swift build "${SFLAGS[@]}" --show-bin-path)/HDTVMate"
[ -x "$SWBIN" ] || fail "the app didn't build (run: cd $HERE && swift build ${SFLAGS[*]})"

say "4/8 Building a small ffmpeg$([ "$PUBLIC" = 1 ] || echo " with the AC-4 decoder") (first time takes a few minutes)"
FFREV="${FFMPEG_AC4_COMMIT:0:12}"
FFSRC="$HERE/.build/src/ffmpeg-ac4-$FFREV"
FFB="$BUILD/ffmpeg-min5-$FFREV-$PUBLIC"   # bump min5 when the configure options change
if [ ! -x "$FFB/ffmpeg" ]; then
    if [ "$(git -C "$FFSRC" rev-parse HEAD 2>/dev/null || true)" != "$FFMPEG_AC4_COMMIT" ]; then
        rm -rf "$FFSRC"; mkdir -p "$FFSRC"
        # exactly the pinned commit (git checks it by its hash), not whatever the branch has now
        ( cd "$FFSRC" && git init -q \
          && git fetch -q --depth 1 https://github.com/ferrellsl/ffmpeg-ac4 "$FFMPEG_AC4_COMMIT" \
          && git checkout -q FETCH_HEAD ) || fail "couldn't get ffmpeg-ac4 commit $FFMPEG_AC4_COMMIT"
        [ "$(git -C "$FFSRC" rev-parse HEAD)" = "$FFMPEG_AC4_COMMIT" ] || fail "ffmpeg-ac4 checkout isn't $FFMPEG_AC4_COMMIT"
    fi
    chmod +x "$FFSRC/configure"; find "$FFSRC" -name '*.sh' -exec chmod +x {} +
    EXTRA=(); [ "$PUBLIC" = 1 ] || EXTRA+=(--enable-decoder=ac4)
    [ "$ARCH" = x86_64 ] && EXTRA+=(--disable-x86asm)
    rm -rf "$FFB"; mkdir -p "$FFB"
    ( cd "$FFB" && "$FFSRC/configure" --cc=clang --disable-everything --disable-doc --disable-network \
        --disable-autodetect --disable-ffprobe --disable-ffplay \
        --enable-demuxer=mpegts,mov,nut --enable-muxer=mpegts,nut,wav,mp4,mov \
        --enable-parser=mpegvideo,ac3,h264,hevc,aac \
        --enable-decoder=mpeg2video,ac3,eac3,h264,hevc,aac,pcm_s16le --enable-encoder=pcm_s16le,aac,h264_videotoolbox --enable-videotoolbox \
        --enable-filter=aresample,aformat,anull,bwdif,yadif,format,scale --enable-protocol=file,pipe,fd \
        --enable-bsf=aac_adtstoasc,extract_extradata,h264_mp4toannexb,hevc_mp4toannexb ${EXTRA[@]+"${EXTRA[@]}"} >"$FFB/configure.log" 2>&1 \
      && make -j"$NCPU" ffmpeg >"$FFB/make.log" 2>&1 ) \
      || { tail -n 30 "$FFB/make.log" 2>/dev/null || tail -n 30 "$FFB/configure.log" 2>/dev/null || true
           annotate_log "$FFB/configure.log"; annotate_log "$FFB/make.log"
           fail "ffmpeg build failed (see $FFB/ffbuild/config.log)"; }
fi

say "5/8 Fetching a private Python (first time only)"
PY="$BUILD/python-$PY_VERSION-$PBS_TAG"
if [ ! -x "$PY/bin/python3" ]; then
    PBS="https://github.com/astral-sh/python-build-standalone/releases/download/$PBS_TAG"
    NAME="cpython-$PY_VERSION+$PBS_TAG-$PYARCH-apple-darwin-install_only.tar.gz"
    SUM=$(curl -fsSL "$PBS/SHA256SUMS" | awk -v n="$NAME" '$2 == n {print $1}' || true)
    [ -n "$SUM" ] || fail "Couldn't find $NAME in the SHA256SUMS of Python release $PBS_TAG"
    say "   downloading ${NAME}…"
    TGZ="$BUILD/python.tar.gz"
    curl -fsSL "$PBS/$NAME" -o "$TGZ" || fail "couldn't download $NAME"
    sha256_is "$TGZ" "$SUM" || { rm -f "$TGZ"; fail "$NAME doesn't match its SHA-256 in SHA256SUMS"; }
    rm -rf "$PY" "$PY.tmp"; mkdir -p "$PY.tmp"
    tar -xzf "$TGZ" -C "$PY.tmp" && mv "$PY.tmp/python" "$PY" || fail "couldn't unpack $NAME"
    rm -rf "$PY.tmp" "$TGZ"
    rm -rf "$PY"/lib/python3.*/{test,idlelib,tkinter,turtledemo,ensurepip} "$PY"/include "$PY"/share \
           "$PY"/lib/{tcl,tk,itcl,thread}* "$PY"/lib/python3.*/lib-dynload/_tkinter* 2>/dev/null || true
fi

say "6/8 Assembling the bundle"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
R="$APP/Contents/Resources"
FW="$APP/Contents/Frameworks"
cp "$SWBIN" "$APP/Contents/MacOS/HDTVMate"
cp Info.plist "$APP/Contents/Info.plist"
if [ -n "${APP_VERSION:-}" ]; then                    # e.g. APP_VERSION=0.2 (the release workflow sets it from the tag)
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $APP_VERSION" "$APP/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER:-$APP_VERSION}" "$APP/Contents/Info.plist"
fi
if [ -f AppIcon.png ]; then
    ICONSET="$BUILD/AppIcon.iconset"; rm -rf "$ICONSET"; mkdir -p "$ICONSET"
    for sz in 16 32 128 256 512; do
        sips -z $sz $sz AppIcon.png --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
        sips -z $((sz * 2)) $((sz * 2)) AppIcon.png --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o "$R/AppIcon.icns" || true
fi
mkdir -p "$R/driver/tools" "$R/bin"
cp "$BUILD/hdtvmate" "$R/driver/hdtvmate"
if [ "$PUBLIC" != 1 ] && [ -f "$DRIVER/dvb-usb-hdtvmate.fw" ] && ! cmp -s "$DRIVER/dvb-usb-hdtvmate.fw" "$DRIVER/dvb-usb-it9303-01.fw"; then
    cp "$DRIVER/dvb-usb-hdtvmate.fw" "$R/driver/dvb-usb-hdtvmate.fw"
    touch "$R/driver/firmware-stock"
    FWNOTE="stock HDTV Mate firmware"
else
    cp "$DRIVER/dvb-usb-it9303-01.fw" "$R/driver/dvb-usb-hdtvmate.fw"
    FWNOTE="generic IT9303 firmware"
fi
cp "$DRIVER"/tools/{atsc3play,tvui,psip,guide,extract_fw}.py "$DRIVER/tools/install_ac4.sh" "$R/driver/tools/"
cp "$FFB/ffmpeg" "$R/bin/ffmpeg"
[ "$PUBLIC" = 1 ] || cp "$FFB/ffmpeg" "$R/bin/ffmpeg-ac4"
cp -R "$PY" "$R/python"
# IINA also ships Swift runtime libraries (libswift*.dylib); macOS 13+ has those built in.
for d in "$MPVLIBS"/*.dylib; do
    case "$(basename "$d")" in libswift*) ;; *) cp "$d" "$FW/" ;; esac
done
# Every library reference must resolve inside the app: rewrite anything absolute to @rpath.
for f in "$FW"/*.dylib "$APP/Contents/MacOS/HDTVMate"; do
    otool -L "$f" | tail -n +2 | awk '{print $1}' | while read -r dep; do
        case "$dep" in /usr/lib/*|/System/*|@*) ;; *) install_name_tool -change "$dep" "@rpath/$(basename "$dep")" "$f" 2>/dev/null || true ;; esac
    done
done

# Nothing may still point at Homebrew, or it won't run on a Mac without it.
LEAKS=$(find "$APP" -type f \( -perm -111 -o -name '*.dylib' -o -name '*.so' \) | while read -r f; do
    { file -b "$f" | grep -q Mach-O && otool -L "$f" | grep -E '/opt/homebrew|/opt/local|/usr/local/' | sed "s|^|$f: |"; } || true
done)
[ -z "$LEAKS" ] || { echo "$LEAKS"; fail "Some files are still linked to Homebrew (listed above)."; }

MISSING=$(for f in "$FW"/*.dylib "$APP/Contents/MacOS/HDTVMate"; do
    otool -L "$f" | tail -n +2 | awk '{print $1}' | { grep '^@rpath/' || true; } | while read -r dep; do
        [[ "${dep#@rpath/}" == libswift* ]] && continue   # provided by macOS (/usr/lib/swift)
        [ -f "$FW/${dep#@rpath/}" ] || echo "$(basename "$f") needs ${dep#@rpath/}"
    done
done | sort -u)
[ -z "$MISSING" ] || { echo "$MISSING"; fail "Some libraries are missing from the app (listed above)."; }

MINOS=$(find "$APP" -type f \( -perm -111 -o -name '*.dylib' -o -name '*.so' \) | while read -r f; do
    { file -b "$f" | grep -q Mach-O && otool -l "$f" 2>/dev/null | awk '/minos/{print $2}'; } || true
done | sort -V | tail -1)

say "7/8 Quick self-test"
"$R/bin/ffmpeg" -hide_banner -version >/dev/null || fail "bundled ffmpeg doesn't run"
PROTOS="$("$R/bin/ffmpeg" -hide_banner -protocols 2>/dev/null || true)"
grep -qw fd <<<"$PROTOS" || fail "bundled ffmpeg can't read from a pipe (fd protocol missing)"
if [ "$PUBLIC" != 1 ]; then
    DECS="$("$R/bin/ffmpeg-ac4" -hide_banner -decoders 2>/dev/null || true)"
    grep -q ac4 <<<"$DECS" || fail "AC-4 decoder missing from ffmpeg"
fi
"$R/python/bin/python3" -c "import zlib, json, http.server" || fail "bundled Python doesn't run"
for t in atsc3play tvui psip guide; do      # every tool the app runs is present and parses
    "$R/python/bin/python3" -c "import ast, sys; ast.parse(open(sys.argv[1]).read())" "$R/driver/tools/$t.py" \
        || fail "driver/tools/$t.py missing or broken in the bundle"
done
USAGE="$("$R/driver/hdtvmate" 2>&1 || true)"
grep -q "Usage" <<<"$USAGE" || fail "bundled hdtvmate doesn't run"

say "8/8 Signing"
sign() {
    if [ -n "${SIGN_ID:-}" ]; then
        codesign --force --timestamp --options runtime --entitlements "$HERE/entitlements.plist" -s "$SIGN_ID" "$1"
    else
        codesign --force -s - "$1"
    fi
}
find "$APP/Contents" -type f | while read -r f; do
    if file -b "$f" | grep -q Mach-O; then sign "$f" >/dev/null 2>&1 || echo "   couldn't sign $f"; fi
done
sign "$APP" >/dev/null
codesign --verify --deep --strict "$APP"

KIND=$([ "$ARCH" = arm64 ] && echo "Apple-Silicon" || echo "Intel")
ZIP="$OUT/HDTV-Mate-$KIND.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
if [ -n "${SIGN_ID:-}" ] && [ -n "${NOTARY_PROFILE:-}" ]; then
    say "   notarizing (a few minutes)…"
    xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP"
    rm -f "$ZIP"; ditto -c -k --keepParent "$APP" "$ZIP"
fi

echo
echo "Done: $ZIP  ($(du -sh "$APP" | cut -f1) unzipped)"
echo "For $KIND Macs with macOS ${MINOS:-14} or newer. Includes $FWNOTE$([ "$PUBLIC" = 1 ] && echo "." || echo " and the AC-4 decoder.")"
[ -z "${SIGN_ID:-}" ] && echo "Not notarized: on another Mac, right-click the app and choose Open the first time (or allow it in System Settings > Privacy & Security)."
exit 0
