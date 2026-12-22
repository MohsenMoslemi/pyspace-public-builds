#!/usr/bin/env bash
set -euo pipefail

PYTHON_VERSION="${PYTHON_VERSION:?Set PYTHON_VERSION}"
PYTHON_PREFIX="${PYTHON_PREFIX:?Set PYTHON_PREFIX}"
CPYTHON_SOURCE="${CPYTHON_SOURCE:?Set CPYTHON_SOURCE}"
TCL_SOURCE="${TCL_SOURCE:?Set TCL_SOURCE}"
TK_SOURCE="${TK_SOURCE:?Set TK_SOURCE}"
TK_RUNTIME_DIR="${TK_RUNTIME_DIR:?Set TK_RUNTIME_DIR}"
ANDROID_NDK_HOME="${ANDROID_NDK_HOME:?Set ANDROID_NDK_HOME}"
OUTPUT_DIR="${OUTPUT_DIR:?Set OUTPUT_DIR}"

[[ "$PYTHON_VERSION" =~ ^3\.[0-9]+\.[0-9]+$ ]] || {
  echo "Invalid CPython version: $PYTHON_VERSION" >&2
  exit 2
}
PYTHON_MINOR="${PYTHON_VERSION%.*}"
PYTHON_LIB="libpython$PYTHON_MINOR.so"
HOST_TAG="linux-x86_64"
TOOLCHAIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/$HOST_TAG/bin"
CLANG="$TOOLCHAIN/aarch64-linux-android30-clang"
READELF="$TOOLCHAIN/llvm-readelf"
NM="$TOOLCHAIN/llvm-nm"
PYTHON_INCLUDE="$PYTHON_PREFIX/include/python$PYTHON_MINOR"
PYTHON_LIB_DIR="$PYTHON_PREFIX/lib"
TK_LIB_DIR="$TK_RUNTIME_DIR/lib"
CPYTHON_PATCHLEVEL="$CPYTHON_SOURCE/Include/patchlevel.h"

for required in \
  "$CLANG" "$READELF" "$NM" \
  "$PYTHON_INCLUDE/Python.h" "$PYTHON_INCLUDE/pyconfig.h" \
  "$PYTHON_LIB_DIR/$PYTHON_LIB" \
  "$CPYTHON_SOURCE/Modules/_tkinter.c" \
  "$CPYTHON_SOURCE/Modules/tkappinit.c" \
  "$CPYTHON_SOURCE/Modules/tkinter.h" \
  "$CPYTHON_SOURCE/Modules/clinic/_tkinter.c.h" \
  "$CPYTHON_SOURCE/Include/internal/pycore_long.h" \
  "$CPYTHON_SOURCE/Include/internal/pycore_sysmodule.h" \
  "$TCL_SOURCE/generic/tcl.h" "$TCL_SOURCE/generic/tclTomMath.h" \
  "$TK_SOURCE/generic/tk.h" \
  "$TK_LIB_DIR/libtcl.so" "$TK_LIB_DIR/libtk.so"; do
  test -s "$required" || { echo "Missing build input: $required" >&2; exit 3; }
done

grep -Eq "^[[:space:]]*#[[:space:]]*define[[:space:]]+PY_VERSION[[:space:]]+\"$PYTHON_VERSION\"" "$CPYTHON_PATCHLEVEL" || {
  echo "CPython source tag does not match $PYTHON_VERSION" >&2
  grep 'define PY_VERSION' "$CPYTHON_PATCHLEVEL" >&2 || true
  exit 4
}
grep -Eq '^[[:space:]]*#[[:space:]]*define[[:space:]]+TCL_PATCH_LEVEL[[:space:]]+"9[.]1[.]0"' "$TCL_SOURCE/generic/tcl.h" || {
  echo "Tcl headers are not the pinned 9.1.0 release" >&2
  exit 4
}
grep -Eq '^[[:space:]]*#[[:space:]]*define[[:space:]]+TK_PATCH_LEVEL[[:space:]]+"9[.]1[.]0"' "$TK_SOURCE/generic/tk.h" || {
  echo "Tk headers are not the pinned 9.1.0 release" >&2
  exit 4
}
test -s "$TK_RUNTIME_DIR/share/tcl9.1/init.tcl"
find "$TK_RUNTIME_DIR/share/sdl2tk9.1" -type f -name tk.tcl -print -quit | grep -q .

mkdir -p "$OUTPUT_DIR/prefix/lib/python$PYTHON_MINOR/lib-dynload"
MODULE="$OUTPUT_DIR/prefix/lib/python$PYTHON_MINOR/lib-dynload/_tkinter.so"

# Build the CPython extension against the exact CPython prefix and the
# Tcl/Tk 9.1.0 ABI. The relative RUNPATH preserves the expected sibling layout:
#   prefix/lib/pythonX.Y/lib-dynload/_tkinter.so
#   prefix/lib/libpythonX.Y.so
#   tk-runtime/lib/{libtk.so,libtcl.so,SDL2 and dependencies}
"$CLANG" \
  --target=aarch64-linux-android30 \
  -std=c11 -O2 -fPIC -shared \
  -DWITH_APPINIT=1 \
  -I"$PYTHON_INCLUDE" \
  -I"$CPYTHON_SOURCE/Include" \
  -I"$CPYTHON_SOURCE/Include/internal" \
  -I"$CPYTHON_SOURCE/Include/cpython" \
  -I"$CPYTHON_SOURCE/Modules" \
  -I"$CPYTHON_SOURCE/Modules/clinic" \
  -I"$TCL_SOURCE/generic" -I"$TCL_SOURCE/unix" \
  -I"$TK_SOURCE/generic" -I"$TK_SOURCE/unix" \
  -L"$PYTHON_LIB_DIR" -L"$TK_LIB_DIR" \
  -Wl,-soname,_tkinter.so \
  -Wl,-rpath,'$ORIGIN/../../:$ORIGIN/../../../../tk-runtime/lib' \
  -Wl,-rpath-link,"$PYTHON_LIB_DIR" \
  -Wl,-rpath-link,"$TK_LIB_DIR" \
  -Wl,--no-undefined -Wl,--no-as-needed \
  -Wl,-z,max-page-size=16384 \
  -o "$MODULE" \
  "$CPYTHON_SOURCE/Modules/_tkinter.c" \
  "$CPYTHON_SOURCE/Modules/tkappinit.c" \
  -lpython"${PYTHON_MINOR}" -ltk -ltcl -llog -ldl -lm

"$READELF" -h "$MODULE" | grep -q 'Machine:.*AArch64' || {
  echo "_tkinter.so is not AArch64" >&2
  exit 5
}
"$READELF" -d "$MODULE" | grep -Fq 'Library runpath: [$ORIGIN/../../:$ORIGIN/../../../../tk-runtime/lib]' || {
  echo "_tkinter.so has an unexpected RUNPATH" >&2
  "$READELF" -d "$MODULE" >&2
  exit 5
}
"$READELF" -d "$MODULE" | grep -Fq "Shared library: [$PYTHON_LIB]" || {
  echo "_tkinter.so is not linked to $PYTHON_LIB" >&2
  "$READELF" -d "$MODULE" >&2
  exit 5
}
"$READELF" -d "$MODULE" | grep -Fq 'Shared library: [libtk.so]' || {
  echo "_tkinter.so is not linked to libtk.so" >&2
  "$READELF" -d "$MODULE" >&2
  exit 5
}
"$READELF" -d "$MODULE" | grep -Fq 'Shared library: [libtcl.so]' || {
  echo "_tkinter.so is not linked to libtcl.so" >&2
  "$READELF" -d "$MODULE" >&2
  exit 5
}
"$NM" -D --defined-only "$MODULE" | grep -Eq '[[:space:]]PyInit__tkinter$' || {
  echo "Python module initializer PyInit__tkinter is missing" >&2
  exit 6
}

test -s "$PYTHON_PREFIX/lib/python$PYTHON_MINOR/tkinter/__init__.py" || {
  echo "The CPython prefix is missing the tkinter Python package" >&2
  exit 6
}
test -s "$PYTHON_PREFIX/lib/python$PYTHON_MINOR/tkinter/ttk.py" || {
  echo "The CPython prefix is missing tkinter.ttk" >&2
  exit 6
}

python3 - "$MODULE" "$PYTHON_VERSION" "$PYTHON_LIB" "$OUTPUT_DIR" <<'PY'
import hashlib
import json
import pathlib
import sys

module = pathlib.Path(sys.argv[1])
version = sys.argv[2]
python_lib = sys.argv[3]
out = pathlib.Path(sys.argv[4])
sha = hashlib.sha256(module.read_bytes()).hexdigest()
manifest = {
    "schemaVersion": 1,
    "component": "_tkinter CPython extension",
    "pythonVersion": version,
    "pythonAbi": f"CPython {version} / Android ARM64 / API 30",
    "tclVersion": "9.1.0",
    "tkVersion": "9.1.0",
    "architecture": "aarch64",
    "minimumAndroidApi": 30,
    "module": "prefix/lib/python" + version.rsplit(".", 1)[0] + "/lib-dynload/_tkinter.so",
    "pythonLibrary": python_lib,
    "nativeDependencies": ["libtk.so", "libtcl.so"],
    "moduleSha256": sha,
    "linkValidation": "ELF64/AArch64; no undefined symbols; PyInit__tkinter exported",
    "status": "compile-and-link candidate; Android runtime and FrameView rendering still require device validation",
}
(out / "tkinter-build-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
(out / "README.txt").write_text(
    "CPython " + version + " _tkinter extension for Android ARM64/API 30.\n"
    "Overlay the prefix/ directory onto the matching CPython runtime prefix.\n"
    "Keep tk-runtime/ beside prefix/ so the extension's relative RUNPATH resolves.\n"
    "This artifact has been cross-compiled and link-audited, not yet exercised on-device.\n"
)
(out / "SHA256SUMS").write_text(f"{sha}  {module.relative_to(out)}\n")
PY

echo "Built _tkinter for CPython $PYTHON_VERSION: $MODULE"
