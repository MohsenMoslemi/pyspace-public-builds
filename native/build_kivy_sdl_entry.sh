#!/usr/bin/env bash
# Build PySpace's tiny SDL2 SDL_main entry library for Android ARM64/API 30+.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
API_LEVEL="${ANDROID_API_LEVEL:-30}"
OUTPUT_DIR="${OUTPUT_DIR:?Set OUTPUT_DIR to a dedicated output directory}"
SDL2_LIB_DIR="${SDL2_LIB_DIR:?Set SDL2_LIB_DIR to the Kivy wheel .libs directory}"
ANDROID_NDK_HOME="${ANDROID_NDK_HOME:?Set ANDROID_NDK_HOME to an installed Android NDK}"

[[ "$API_LEVEL" =~ ^[0-9]+$ ]] && (( API_LEVEL >= 30 )) || {
  echo "ANDROID_API_LEVEL must be >= 30" >&2; exit 2;
}
SDL2_LIB="$SDL2_LIB_DIR/libSDL2.so"
[[ -f "$SDL2_LIB" ]] || { echo "Missing matching SDL2 library: $SDL2_LIB" >&2; exit 3; }

HOST_TAG="${NDK_HOST_TAG:-linux-x86_64}"
TOOLCHAIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/$HOST_TAG"
CLANG="${CLANG:-$TOOLCHAIN/bin/clang}"
JNI_INCLUDE="$TOOLCHAIN/sysroot/usr/include"
READELF="${READELF:-$TOOLCHAIN/bin/llvm-readelf}"
NM="${NM:-$TOOLCHAIN/bin/llvm-nm}"
[[ -x "$CLANG" ]] || { echo "Missing NDK clang: $CLANG" >&2; exit 3; }
[[ -x "$READELF" ]] || { echo "Missing NDK llvm-readelf: $READELF" >&2; exit 3; }
[[ -x "$NM" ]] || { echo "Missing NDK llvm-nm: $NM" >&2; exit 3; }
[[ -f "$JNI_INCLUDE/jni.h" ]] || { echo "Missing NDK jni.h: $JNI_INCLUDE/jni.h" >&2; exit 3; }

python3 - "$SDL2_LIB" <<'PY'
import pathlib, struct, sys
path = pathlib.Path(sys.argv[1])
header = path.read_bytes()[:20]
valid = (
    len(header) == 20
    and header[:4] == b"\x7fELF"
    and header[4] == 2
    and header[5] == 1
    and struct.unpack_from("<H", header, 18)[0] == 183
)
if not valid:
    print("SDL2 ELF header rejected:", path, file=sys.stderr)
    raise SystemExit(5)
print("Verified SDL2 ELF64 little-endian AArch64:", path)
PY
"$READELF" -d "$SDL2_LIB" | grep -Fq 'Library soname: [libSDL2.so]' || {
  echo "SDL2 must declare DT_SONAME=libSDL2.so" >&2; exit 5;
}
# The shim obtains JNIEnv through the JavaVM passed to JNI_OnLoad.
# Do not require SDL_AndroidGetJNIEnv: p4a's SDL2 shared object does not export it.

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(realpath "$OUTPUT_DIR")"
case "$OUTPUT_DIR" in
  "$ROOT"|"$ROOT"/*|"$SDL2_LIB_DIR"|"$SDL2_LIB_DIR"/*)
    echo "Refusing unsafe output directory: $OUTPUT_DIR" >&2; exit 4;;
esac

"$CLANG" --target="aarch64-linux-android${API_LEVEL}" -O2 -fPIC -shared \
  -I"$JNI_INCLUDE" \
  -Wl,-soname,libpyspace_kivy_main.so \
  -Wl,-rpath,'$ORIGIN' \
  -Wl,--no-undefined -Wl,--build-id=sha1 -Wl,-z,max-page-size=16384 \
  -o "$OUTPUT_DIR/libpyspace_kivy_main.so" \
  "$ROOT/native/kivy_sdl_main.c"

ENTRY_LIB="$OUTPUT_DIR/libpyspace_kivy_main.so"
"$READELF" -h "$ENTRY_LIB" | grep -q 'Machine:.*AArch64'
"$READELF" -d "$ENTRY_LIB" | grep -Fq 'Library runpath: [$ORIGIN]'
# This shim intentionally has no DT_NEEDED entry for SDL2: it calls only JNI
# functions. SDL2 is loaded by SdlKivyActivity before SDLActivity invokes SDL_main.
"$NM" -D --defined-only "$ENTRY_LIB" | grep -Eq ' [T] SDL_main$'
"$NM" -D --defined-only "$ENTRY_LIB" | grep -Eq ' [T] JNI_OnLoad$'
"$NM" -D --defined-only "$ENTRY_LIB" | grep -Eq ' [T] JNI_OnUnload$'

"$READELF" -lW "$ENTRY_LIB" | awk '
  function hexnum(value,    i, digit, result) {
    sub(/^0x/, "", value); result = 0
    for (i = 1; i <= length(value); i++) {
      digit = index("0123456789abcdef", tolower(substr(value, i, 1))) - 1
      if (digit < 0) return -1
      result = result * 16 + digit
    }
    return result
  }
  function is_power_of_two(value) {
    if (value < 1) return 0
    while (value > 1) { if (value % 2 != 0) return 0; value = int(value / 2) }
    return 1
  }
  $1 == "LOAD" {
    count++; alignment = hexnum($NF)
    if (alignment < 16384 || !is_power_of_two(alignment)) bad = 1
  }
  END { if (count == 0 || bad) exit 1 }
'
chmod 644 "$ENTRY_LIB"
sha256sum "$ENTRY_LIB" > "$OUTPUT_DIR/SHA256SUMS"
if [[ "${INSTALL_TO_SDL2_LIBS:-1}" == "1" ]]; then
  install -m 644 "$ENTRY_LIB" "$SDL2_LIB_DIR/libpyspace_kivy_main.so"
  sha256sum "$SDL2_LIB_DIR/libpyspace_kivy_main.so" > "$SDL2_LIB_DIR/libpyspace_kivy_main.SHA256"
fi
echo "Built and verified $ENTRY_LIB"
