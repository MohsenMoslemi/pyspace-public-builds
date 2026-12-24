#!/usr/bin/env bash
set -euo pipefail

APK_PATH="${1:?usage: package_androwish_tk_runtime.sh <apk> <output-dir> <ndk-dir>}"
OUTPUT_DIR="${2:?missing output directory}"
NDK_DIR="${3:?missing Android NDK directory}"
HOST_TAG="linux-x86_64"
READELF="$NDK_DIR/toolchains/llvm/prebuilt/$HOST_TAG/bin/llvm-readelf"
NM="$NDK_DIR/toolchains/llvm/prebuilt/$HOST_TAG/bin/llvm-nm"

for tool in unzip patchelf sha256sum python3; do
  command -v "$tool" >/dev/null || { echo "Missing host tool: $tool" >&2; exit 2; }
done
for tool in "$READELF" "$NM"; do
  test -x "$tool" || { echo "Missing NDK tool: $tool" >&2; exit 2; }
done
test -s "$APK_PATH" || { echo "AndroWish APK not found: $APK_PATH" >&2; exit 2; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
RUNTIME_DIR="$OUTPUT_DIR/tk-runtime"
TCL_SOURCE="${TCL_SOURCE:-}"
TK_SOURCE="${TK_SOURCE:-}"
ANDROWISH_SOURCE="${ANDROWISH_SOURCE:-}"
mkdir -p "$RUNTIME_DIR/lib" "$RUNTIME_DIR/share" "$RUNTIME_DIR/licenses"

python3 - "$APK_PATH" "$WORK" <<'PY'
import pathlib
import sys
import zipfile

apk = pathlib.Path(sys.argv[1])
destination = pathlib.Path(sys.argv[2])
prefixes = ("lib/arm64-v8a/", "assets/tcl9.1/", "assets/sdl2tk9.1/")
with zipfile.ZipFile(apk) as archive:
    for name in archive.namelist():
        if name.endswith("/") or not name.startswith(prefixes):
            continue
        archive.extract(name, destination)
PY
LIB_SOURCE="$WORK/lib/arm64-v8a"
test -d "$LIB_SOURCE" || { echo "APK has no lib/arm64-v8a directory" >&2; exit 3; }

for required in libtcl.so libtk.so libSDL2.so; do
  test -s "$LIB_SOURCE/$required" || {
    echo "Required AndroWish native library is missing: $required" >&2
    find "$LIB_SOURCE" -maxdepth 1 -type f -printf '%f\n' | sort >&2
    exit 3
  }
done

test -s "$WORK/assets/tcl9.1/init.tcl" || {
  echo "Tcl 9.1 init.tcl missing from APK assets" >&2
  exit 3
}
find "$WORK/assets/sdl2tk9.1" -type f -name tk.tcl -print -quit | grep -q . || {
  echo "Tk 9.1 tk.tcl missing from APK assets" >&2
  exit 3
}
find "$WORK/assets/sdl2tk9.1" -type f \( -iname '*.ttf' -o -iname '*.otf' \) -print -quit | grep -q . || {
  echo "AndroWish Tk font payload missing from APK assets" >&2
  exit 3
}

# APK ABI folders are not always perfectly clean: some optional plug-ins may
# have been copied into arm64-v8a despite being built for another architecture.
# Keep only verified AArch64 ELF files. The core Tcl/Tk/SDL2 libraries remain
# mandatory and are checked again after filtering.
SKIPPED_LIBRARIES="$WORK/non-aarch64-libraries.txt"
: > "$SKIPPED_LIBRARIES"
while IFS= read -r -d '' library; do
  header="$("$READELF" -h "$library")"
  machine="$(printf '%s\n' "$header" | sed -n 's/^[[:space:]]*Machine:[[:space:]]*//p' | head -n 1)"
  if [[ "$machine" == "AArch64" ]]; then
    cp -a "$library" "$RUNTIME_DIR/lib/"
  else
    printf '%s (%s)\n' "$(basename "$library")" "${machine:-unknown}" | tee -a "$SKIPPED_LIBRARIES"
    case "$(basename "$library")" in
      libtcl.so|libtk.so|libSDL2.so)
        echo "Required core library is not AArch64: $library ($machine)" >&2
        exit 4
        ;;
      *)
        echo "Skipping optional non-AArch64 APK library: $library ($machine)" >&2
        ;;
    esac
  fi
done < <(find "$LIB_SOURCE" -maxdepth 1 -type f -name '*.so' -print0)

for required in libtcl.so libtk.so libSDL2.so; do
  test -s "$RUNTIME_DIR/lib/$required" || {
    echo "Required AArch64 runtime library missing after ABI filtering: $required" >&2
    exit 4
  }
done

cp -a "$WORK/assets/tcl9.1" "$RUNTIME_DIR/share/"
cp -a "$WORK/assets/sdl2tk9.1" "$RUNTIME_DIR/share/"

# All native libraries are now verified AArch64. Give each one a self-relative
# search path; Android system libraries remain provided by bionic.
ELF_COUNT=0
while IFS= read -r -d '' library; do
  "$READELF" -h "$library" | grep -q 'Machine:.*AArch64' || {
    echo "Non-AArch64 ELF reached runtime staging: $library" >&2
    exit 4
  }
  patchelf --set-rpath '$ORIGIN' "$library"
  "$READELF" -d "$library" | grep -Fq 'Library runpath: [$ORIGIN]' || {
    echo "Failed to set ORIGIN RUNPATH: $library" >&2
    exit 4
  }
  ELF_COUNT=$((ELF_COUNT + 1))
done < <(find "$RUNTIME_DIR/lib" -maxdepth 1 -type f -name '*.so' -print0)
test "$ELF_COUNT" -ge 3

# Record the actual public dynamic symbols for diagnosis. Do not reject a
# candidate solely because llvm-nm formats/version-suffixes a symbol name
# differently; the subsequent _tkinter link with --no-undefined is the
# authoritative test that every symbol required by CPython is linkable.
TCL_SYMBOLS="$WORK/tcl-dynamic-symbols.txt"
TK_SYMBOLS="$WORK/tk-dynamic-symbols.txt"
"$NM" -D --defined-only "$RUNTIME_DIR/lib/libtcl.so" > "$TCL_SYMBOLS"
"$NM" -D --defined-only "$RUNTIME_DIR/lib/libtk.so" > "$TK_SYMBOLS"
echo "Tcl dynamic symbols matching Tcl_Init / Tcl_CreateInterp:"
grep -E 'Tcl_(Init|CreateInterp)(@[^[:space:]]*)?$' "$TCL_SYMBOLS" || true
echo "Tk dynamic symbols matching Tk_Init / Tk_CreateInterp:"
grep -E 'Tk_(Init|CreateInterp)(@[^[:space:]]*)?$' "$TK_SYMBOLS" || true

if [[ -n "$TCL_SOURCE" ]]; then
  test -s "$TCL_SOURCE/license.terms"
  cp "$TCL_SOURCE/license.terms" "$RUNTIME_DIR/licenses/Tcl-license.terms"
fi
if [[ -n "$TK_SOURCE" ]]; then
  test -s "$TK_SOURCE/license.terms"
  cp "$TK_SOURCE/license.terms" "$RUNTIME_DIR/licenses/Tk-license.terms"
fi
if [[ -n "$ANDROWISH_SOURCE" ]]; then
  test -s "$ANDROWISH_SOURCE/LICENSE"
  cp "$ANDROWISH_SOURCE/LICENSE" "$RUNTIME_DIR/licenses/AndroWish-LICENSE"
fi

printf '%s\n' \
  'AndroWish Tcl/Tk 9.1.0 source project: https://github.com/johnbuckman/androwish-tcl91' \
  'Binary source: AndroWish-tcl91-1.0b2-arm64.apk' \
  'License terms are those of Tcl/Tk; see the upstream project and Tcl/Tk source distributions.' \
  > "$RUNTIME_DIR/licenses/ANDROWISH-SOURCE-NOTICE.txt"
printf '%s  %s\n' "$(sha256sum "$APK_PATH" | awk '{print $1}')" \
  'AndroWish-tcl91-1.0b2-arm64.apk' > "$RUNTIME_DIR/licenses/ANDROWISH-APK-SHA256.txt"

python3 - "$RUNTIME_DIR" "$APK_PATH" "$ELF_COUNT" "$SKIPPED_LIBRARIES" <<'PY'
import hashlib
import json
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
apk = pathlib.Path(sys.argv[2])
elf_count = int(sys.argv[3])
skipped_file = pathlib.Path(sys.argv[4])

def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()

files = sorted(p for p in root.rglob("*") if p.is_file())
manifest = {
    "schemaVersion": 1,
    "component": "AndroWish Tcl/Tk 9.1.0 Android ARM64 runtime candidate",
    "sourceRelease": "johnbuckman/androwish-tcl91 v1.0b2",
    "sourceApkSha256": digest(apk),
    "architecture": "arm64-v8a",
    "minimumAndroidApi": 21,
    "intendedPySpaceMinimumAndroidApi": 30,
    "nativeLibraryCount": elf_count,
    "nativeLibraries": [
        {"file": p.name, "sha256": digest(p)}
        for p in sorted((root / "lib").glob("*.so"))
    ],
    "excludedNonAarch64Libraries": [
        line.strip() for line in skipped_file.read_text().splitlines() if line.strip()
    ],
    "scriptDirectories": ["share/tcl9.1", "share/sdl2tk9.1"],
    "status": "candidate-only; standalone AndroWish SDL lifecycle is not yet integrated with PySpace FrameView",
}
(root / "runtime-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
with (root / "SHA256SUMS").open("w") as stream:
    for path in files + [root / "runtime-manifest.json"]:
        stream.write(f"{digest(path)}  {path.relative_to(root)}\n")
PY

cat > "$OUTPUT_DIR/README.txt" <<'EOF'
PySpace Tkinter native dependency candidate
===========================================

This package contains the ARM64 Tcl/Tk 9.1.0, SDL2/AGG, font and script payload
extracted from the signed AndroWish 1.0b2 release APK. It is a reproducible
bootstrap candidate for compiling CPython's matching _tkinter extension.

Important:
- This is NOT yet a production PySpace GUI runtime.
- AndroWish starts Tk through its own SDLActivity / SDL native lifecycle.
- That lifecycle has not been embedded into PySpace's shared FrameView.
- Do not load this candidate into the app until the SDL/FrameView integration
  and Android process/thread ownership have been validated.
- The Python _tkinter extension is built separately for each CPython version.

All native libraries included here are verified ELF64 AArch64 and have
$ORIGIN RUNPATH. Optional APK libraries for other architectures are excluded
and recorded in runtime-manifest.json.

Install this directory beside the CPython prefix as: tk-runtime/
EOF

echo "Packaged $ELF_COUNT verified ARM64 native libraries and Tcl/Tk script assets into $RUNTIME_DIR"
 "$TCL_SYMBOLS" || {
  echo "NOTE: Tcl_Init/CreateInterp not matched by the strict symbol-name probe; full symbol table follows."
  cat "$TCL_SYMBOLS"
}
echo "Tk dynamic symbols matching Tk_Init:"
grep -E 'Tk_Init(@[^[:space:]]*)?

if [[ -n "$TCL_SOURCE" ]]; then
  test -s "$TCL_SOURCE/license.terms"
  cp "$TCL_SOURCE/license.terms" "$RUNTIME_DIR/licenses/Tcl-license.terms"
fi
if [[ -n "$TK_SOURCE" ]]; then
  test -s "$TK_SOURCE/license.terms"
  cp "$TK_SOURCE/license.terms" "$RUNTIME_DIR/licenses/Tk-license.terms"
fi
if [[ -n "$ANDROWISH_SOURCE" ]]; then
  test -s "$ANDROWISH_SOURCE/LICENSE"
  cp "$ANDROWISH_SOURCE/LICENSE" "$RUNTIME_DIR/licenses/AndroWish-LICENSE"
fi

printf '%s\n' \
  'AndroWish Tcl/Tk 9.1.0 source project: https://github.com/johnbuckman/androwish-tcl91' \
  'Binary source: AndroWish-tcl91-1.0b2-arm64.apk' \
  'License terms are those of Tcl/Tk; see the upstream project and Tcl/Tk source distributions.' \
  > "$RUNTIME_DIR/licenses/ANDROWISH-SOURCE-NOTICE.txt"
printf '%s  %s\n' "$(sha256sum "$APK_PATH" | awk '{print $1}')" \
  'AndroWish-tcl91-1.0b2-arm64.apk' > "$RUNTIME_DIR/licenses/ANDROWISH-APK-SHA256.txt"

python3 - "$RUNTIME_DIR" "$APK_PATH" "$ELF_COUNT" "$SKIPPED_LIBRARIES" <<'PY'
import hashlib
import json
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
apk = pathlib.Path(sys.argv[2])
elf_count = int(sys.argv[3])
skipped_file = pathlib.Path(sys.argv[4])

def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()

files = sorted(p for p in root.rglob("*") if p.is_file())
manifest = {
    "schemaVersion": 1,
    "component": "AndroWish Tcl/Tk 9.1.0 Android ARM64 runtime candidate",
    "sourceRelease": "johnbuckman/androwish-tcl91 v1.0b2",
    "sourceApkSha256": digest(apk),
    "architecture": "arm64-v8a",
    "minimumAndroidApi": 21,
    "intendedPySpaceMinimumAndroidApi": 30,
    "nativeLibraryCount": elf_count,
    "nativeLibraries": [
        {"file": p.name, "sha256": digest(p)}
        for p in sorted((root / "lib").glob("*.so"))
    ],
    "excludedNonAarch64Libraries": [
        line.strip() for line in skipped_file.read_text().splitlines() if line.strip()
    ],
    "scriptDirectories": ["share/tcl9.1", "share/sdl2tk9.1"],
    "status": "candidate-only; standalone AndroWish SDL lifecycle is not yet integrated with PySpace FrameView",
}
(root / "runtime-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
with (root / "SHA256SUMS").open("w") as stream:
    for path in files + [root / "runtime-manifest.json"]:
        stream.write(f"{digest(path)}  {path.relative_to(root)}\n")
PY

cat > "$OUTPUT_DIR/README.txt" <<'EOF'
PySpace Tkinter native dependency candidate
===========================================

This package contains the ARM64 Tcl/Tk 9.1.0, SDL2/AGG, font and script payload
extracted from the signed AndroWish 1.0b2 release APK. It is a reproducible
bootstrap candidate for compiling CPython's matching _tkinter extension.

Important:
- This is NOT yet a production PySpace GUI runtime.
- AndroWish starts Tk through its own SDLActivity / SDL native lifecycle.
- That lifecycle has not been embedded into PySpace's shared FrameView.
- Do not load this candidate into the app until the SDL/FrameView integration
  and Android process/thread ownership have been validated.
- The Python _tkinter extension is built separately for each CPython version.

All native libraries included here are verified ELF64 AArch64 and have
$ORIGIN RUNPATH. Optional APK libraries for other architectures are excluded
and recorded in runtime-manifest.json.

Install this directory beside the CPython prefix as: tk-runtime/
EOF

echo "Packaged $ELF_COUNT verified ARM64 native libraries and Tcl/Tk script assets into $RUNTIME_DIR"
 "$TK_SYMBOLS" || {
  echo "NOTE: Tk_Init not matched by the strict symbol-name probe; full symbol table follows."
  cat "$TK_SYMBOLS"
}

if [[ -n "$TCL_SOURCE" ]]; then
  test -s "$TCL_SOURCE/license.terms"
  cp "$TCL_SOURCE/license.terms" "$RUNTIME_DIR/licenses/Tcl-license.terms"
fi
if [[ -n "$TK_SOURCE" ]]; then
  test -s "$TK_SOURCE/license.terms"
  cp "$TK_SOURCE/license.terms" "$RUNTIME_DIR/licenses/Tk-license.terms"
fi
if [[ -n "$ANDROWISH_SOURCE" ]]; then
  test -s "$ANDROWISH_SOURCE/LICENSE"
  cp "$ANDROWISH_SOURCE/LICENSE" "$RUNTIME_DIR/licenses/AndroWish-LICENSE"
fi

printf '%s\n' \
  'AndroWish Tcl/Tk 9.1.0 source project: https://github.com/johnbuckman/androwish-tcl91' \
  'Binary source: AndroWish-tcl91-1.0b2-arm64.apk' \
  'License terms are those of Tcl/Tk; see the upstream project and Tcl/Tk source distributions.' \
  > "$RUNTIME_DIR/licenses/ANDROWISH-SOURCE-NOTICE.txt"
printf '%s  %s\n' "$(sha256sum "$APK_PATH" | awk '{print $1}')" \
  'AndroWish-tcl91-1.0b2-arm64.apk' > "$RUNTIME_DIR/licenses/ANDROWISH-APK-SHA256.txt"

python3 - "$RUNTIME_DIR" "$APK_PATH" "$ELF_COUNT" "$SKIPPED_LIBRARIES" <<'PY'
import hashlib
import json
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
apk = pathlib.Path(sys.argv[2])
elf_count = int(sys.argv[3])
skipped_file = pathlib.Path(sys.argv[4])

def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()

files = sorted(p for p in root.rglob("*") if p.is_file())
manifest = {
    "schemaVersion": 1,
    "component": "AndroWish Tcl/Tk 9.1.0 Android ARM64 runtime candidate",
    "sourceRelease": "johnbuckman/androwish-tcl91 v1.0b2",
    "sourceApkSha256": digest(apk),
    "architecture": "arm64-v8a",
    "minimumAndroidApi": 21,
    "intendedPySpaceMinimumAndroidApi": 30,
    "nativeLibraryCount": elf_count,
    "nativeLibraries": [
        {"file": p.name, "sha256": digest(p)}
        for p in sorted((root / "lib").glob("*.so"))
    ],
    "excludedNonAarch64Libraries": [
        line.strip() for line in skipped_file.read_text().splitlines() if line.strip()
    ],
    "scriptDirectories": ["share/tcl9.1", "share/sdl2tk9.1"],
    "status": "candidate-only; standalone AndroWish SDL lifecycle is not yet integrated with PySpace FrameView",
}
(root / "runtime-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
with (root / "SHA256SUMS").open("w") as stream:
    for path in files + [root / "runtime-manifest.json"]:
        stream.write(f"{digest(path)}  {path.relative_to(root)}\n")
PY

cat > "$OUTPUT_DIR/README.txt" <<'EOF'
PySpace Tkinter native dependency candidate
===========================================

This package contains the ARM64 Tcl/Tk 9.1.0, SDL2/AGG, font and script payload
extracted from the signed AndroWish 1.0b2 release APK. It is a reproducible
bootstrap candidate for compiling CPython's matching _tkinter extension.

Important:
- This is NOT yet a production PySpace GUI runtime.
- AndroWish starts Tk through its own SDLActivity / SDL native lifecycle.
- That lifecycle has not been embedded into PySpace's shared FrameView.
- Do not load this candidate into the app until the SDL/FrameView integration
  and Android process/thread ownership have been validated.
- The Python _tkinter extension is built separately for each CPython version.

All native libraries included here are verified ELF64 AArch64 and have
$ORIGIN RUNPATH. Optional APK libraries for other architectures are excluded
and recorded in runtime-manifest.json.

Install this directory beside the CPython prefix as: tk-runtime/
EOF

echo "Packaged $ELF_COUNT verified ARM64 native libraries and Tcl/Tk script assets into $RUNTIME_DIR"
