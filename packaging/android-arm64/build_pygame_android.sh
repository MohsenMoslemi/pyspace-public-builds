#!/usr/bin/env bash
# Build one pygame-ce Android ARM64 wheel for the selected CPython version.
#
# Usage: build_pygame_android.sh PYTHON_VERSION [PYGAME_CE_VERSION]
#   PYTHON_VERSION e.g. 3.13 (any 3.x with x >= 13; add newer CPython
#   versions as cibuildwheel and pygame-ce support them).
#
# The wheel must link the exact SDL2 build shipped in the published Kivy
# wheel (PySpace's SDL host verifies libSDL2.so by SHA-256 and installs
# its entry shim beside it), so the SDL libraries are taken verbatim
# from that wheel, not rebuilt. Headers come from the matching SDL
# release tarballs. cibuildwheel repair is disabled and the wheel layout
# is fixed by the surgery step below: plain-named SDL libraries in
# top-level `.libs/` and RUNPATH $ORIGIN/../.libs on every extension,
# which is the layout PySpace's SDL directory resolver and loader expect.
#
# Required environment:
#   KIVY_WHEEL_URL     URL of the published Kivy Android wheel (.whl)
# Optional:
#   SDL2_VERSION / SDL2_IMAGE_VERSION / SDL2_TTF_VERSION / SDL2_MIXER_VERSION
#   EXPECTED_SDL2_SHA256  default: the verified Kivy-wheel SDL2 hash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PACKAGING="$ROOT/packaging/android-arm64"
PY="${PYTHON:-python}"
command -v "$PY" >/dev/null 2>&1 || PY=python3

PYTHON_VERSION="${1:?Usage: build_pygame_android.sh PYTHON_VERSION [PYGAME_CE_VERSION]}"
PYGAME_VERSION="${2:-}"
if [[ ! "$PYTHON_VERSION" =~ ^3\.[0-9]+$ ]]; then
  echo "PYTHON_VERSION must look like 3.13 (got: $PYTHON_VERSION)" >&2
  exit 2
fi
PY_MINOR="${PYTHON_VERSION#3.}"
if (( PY_MINOR < 13 )); then
  echo "Only CPython 3.13+ wheels are supported (got: $PYTHON_VERSION)" >&2
  exit 2
fi
PY_TAG="cp3${PY_MINOR}"

: "${KIVY_WHEEL_URL:?Set KIVY_WHEEL_URL to the published Kivy Android wheel URL (its SDL2 libraries are reused verbatim)}"
EXPECTED_SDL2_SHA256="${EXPECTED_SDL2_SHA256:-353b916acf2faef30ab60b7277a70d4eeca55c335a6c75db60c3e81a2958d970}"
SDL2_VERSION="${SDL2_VERSION:-2.32.10}"
SDL2_IMAGE_VERSION="${SDL2_IMAGE_VERSION:-2.8.8}"
SDL2_TTF_VERSION="${SDL2_TTF_VERSION:-2.24.0}"
SDL2_MIXER_VERSION="${SDL2_MIXER_VERSION:-2.8.2}"

OUT="${WHEELHOUSE_DIR:-$ROOT/packaging/wheelhouse}"
WORK="${RUNNER_TEMP:-/tmp}/pyspace-pygame-build"
SYSROOT="$WORK/sdl-sysroot"
rm -rf "$WORK"
mkdir -p "$WORK/source" "$SYSROOT/include" "$SYSROOT/lib/pkgconfig" "$OUT"

for tool in curl unzip patchelf sha256sum; do
  command -v "$tool" >/dev/null 2>&1 || { echo "Missing required tool: $tool" >&2; exit 3; }
done
READELF="${READELF:-$(command -v llvm-readelf || command -v readelf || true)}"

echo "==> Extracting exact SDL libraries from the Kivy wheel"
curl -fL --retry 3 -o "$WORK/kivy.whl" "$KIVY_WHEEL_URL"
mkdir -p "$WORK/kivy-wheel"
unzip -qo "$WORK/kivy.whl" -d "$WORK/kivy-wheel"
SDL_LIBS="$(find "$WORK/kivy-wheel" -path '*/.libs/*.so' -print -quit)"
test -n "$SDL_LIBS" || { echo "No .libs/*.so found in the Kivy wheel" >&2; exit 4; }
SDL_LIBS_DIR="$(dirname "$SDL_LIBS")"
cp -a "$SDL_LIBS_DIR"/*.so "$SYSROOT/lib/"
echo "SDL libraries taken from: $SDL_LIBS_DIR"
ls -l "$SYSROOT/lib"
ACTUAL_SDL2_SHA256="$(sha256sum "$SYSROOT/lib/libSDL2.so" | awk '{print $1}')"
if [[ "$ACTUAL_SDL2_SHA256" != "$EXPECTED_SDL2_SHA256" ]]; then
  echo "libSDL2.so SHA-256 mismatch:" >&2
  echo "  expected (verified PySpace glue): $EXPECTED_SDL2_SHA256" >&2
  echo "  actual:                            $ACTUAL_SDL2_SHA256" >&2
  echo "The Kivy wheel must ship the exact SDL2 build PySpace verified." >&2
  exit 5
fi
echo "libSDL2.so SHA-256 OK"

fetch_headers() {
  local url="$1"
  echo "==> Headers: $url"
  curl -fL --retry 3 -o "$WORK/headers.tar.gz" "$url"
  rm -rf "$WORK/headers-src"
  mkdir -p "$WORK/headers-src"
  tar -xzf "$WORK/headers.tar.gz" -C "$WORK/headers-src"
  mkdir -p "$SYSROOT/include/SDL2"
  # All headers, not just SDL*.h: SDL_platform.h includes
  # <SDL2/begin_code.h> and <SDL2/close_code.h>, which do not match SDL*.
  find "$WORK/headers-src" -name '*.h' -exec cp -a {} "$SYSROOT/include/SDL2/" \;
}
fetch_headers "https://github.com/libsdl-org/SDL/releases/download/release-${SDL2_VERSION}/SDL2-${SDL2_VERSION}.tar.gz"
fetch_headers "https://github.com/libsdl-org/SDL_image/releases/download/release-${SDL2_IMAGE_VERSION}/SDL2_image-${SDL2_IMAGE_VERSION}.tar.gz"
fetch_headers "https://github.com/libsdl-org/SDL_ttf/releases/download/release-${SDL2_TTF_VERSION}/SDL2_ttf-${SDL2_TTF_VERSION}.tar.gz"
fetch_headers "https://github.com/libsdl-org/SDL_mixer/releases/download/release-${SDL2_MIXER_VERSION}/SDL2_mixer-${SDL2_MIXER_VERSION}.tar.gz"
test -f "$SYSROOT/include/SDL2/SDL.h" || { echo "SDL.h missing after header fetch" >&2; exit 6; }

write_pc() {
  local name="$1" lib="-l$2"
  cat > "$SYSROOT/lib/pkgconfig/$name.pc" <<EOF
prefix=$SYSROOT
exec_prefix=\${prefix}
libdir=\${exec_prefix}/lib
includedir=\${prefix}/include

Name: $name
Description: PySpace SDL sysroot (libraries from the Kivy wheel)
Version: $SDL2_VERSION
Libs: -L\${libdir} $lib
Cflags: -I\${includedir} -I\${includedir}/SDL2
EOF
}
write_pc sdl2 SDL2
# Meson looks up dependency('SDL2') by that exact pkg-config name.
cp -a "$SYSROOT/lib/pkgconfig/sdl2.pc" "$SYSROOT/lib/pkgconfig/SDL2.pc"
write_pc SDL2_image SDL2_image
write_pc SDL2_ttf SDL2_ttf
write_pc SDL2_mixer SDL2_mixer

# FreeType is not part of the Kivy wheel's SDL payload (SDL_ttf links it
# statically), but pygame's _freetype module links it directly. Build it
# for Android into the same sysroot so meson finds our freetype2.pc and
# the surgery step bundles libfreetype.so alongside the SDL libraries.
# Host pkg-config must not leak in: a host FreeType was found in an
# earlier run and its glibc headers broke the Android cross compile
# (bits/wordsize.h). PKG_CONFIG_LIBDIR below restricts the search to
# this sysroot only.
FREETYPE_VERSION="${FREETYPE_VERSION:-2.13.3}"
echo "==> Building FreeType $FREETYPE_VERSION for Android"
: "${ANDROID_NDK_HOME:?ANDROID_NDK_HOME is required to build FreeType}"
command -v cmake >/dev/null 2>&1 || { echo "cmake is required (install it in the workflow host-tools step)" >&2; exit 3; }
curl -fL --retry 3 -o "$WORK/freetype.tar.gz" "https://download.savannah.gnu.org/releases/freetype/freetype-$FREETYPE_VERSION.tar.gz"
rm -rf "$WORK/freetype-src" "$WORK/freetype-build"
mkdir -p "$WORK/freetype-src"
tar -xzf "$WORK/freetype.tar.gz" -C "$WORK/freetype-src" --strip-components=1
cmake -S "$WORK/freetype-src" -B "$WORK/freetype-build" \
  -DCMAKE_TOOLCHAIN_FILE="$ANDROID_NDK_HOME/build/cmake/android.toolchain.cmake" \
  -DANDROID_ABI=arm64-v8a \
  -DANDROID_PLATFORM=android-30 \
  -DCMAKE_INSTALL_PREFIX="$SYSROOT" \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=ON \
  -DFREETYPE_DISABLE_HARFBUZZ=ON \
  -DFT_DISABLE_HARFBUZZ=ON \
  -DFT_DISABLE_BROTLI=ON \
  -DFT_DISABLE_BZIP2=ON \
  -DFT_DISABLE_PNG=ON \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON
cmake --build "$WORK/freetype-build" -j"$(nproc)"
cmake --install "$WORK/freetype-build"
test -f "$SYSROOT/lib/pkgconfig/freetype2.pc" || { echo "freetype2.pc missing after FreeType install" >&2; exit 6; }
if [[ ! -f "$SYSROOT/include/ft2build.h" && ! -f "$SYSROOT/include/freetype2/ft2build.h" ]]; then
  echo "ft2build.h missing after FreeType install" >&2
  exit 6
fi
# FreeType's generated freetype2.pc declares Requires.private: zlib.
# With pkg-config restricted to this sysroot that requirement cannot
# resolve, so provide the NDK's zlib.pc and drop the private requirement
# (the Android linker finds -lz in the NDK sysroot regardless).
ZLIB_PC="$(find "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/sysroot" -name 'zlib.pc' -print -quit)"
if [[ -n "$ZLIB_PC" ]]; then
  cp -a "$ZLIB_PC" "$SYSROOT/lib/pkgconfig/zlib.pc"
fi
sed -i '/^Requires\.private:/d' "$SYSROOT/lib/pkgconfig/freetype2.pc"
echo "FreeType installed into sysroot"

echo "==> Fetching pygame-ce sdist"
META="$("$PY" "$PACKAGING/fetch_sdist.py" pygame-ce "$PYGAME_VERSION" "$WORK/source")"
SDIST="$("$PY" -c 'import json,sys; print(json.loads(sys.argv[1])["path"])' "$META")"
"$PY" - "$SDIST" "$WORK/unpacked" <<'PY'
import pathlib, sys, tarfile, zipfile
archive = pathlib.Path(sys.argv[1])
target = pathlib.Path(sys.argv[2]); target.mkdir(parents=True, exist_ok=True)
if tarfile.is_tarfile(archive):
    with tarfile.open(archive) as stream:
        stream.extractall(target, filter="data")
elif zipfile.is_zipfile(archive):
    with zipfile.ZipFile(archive) as stream:
        root = target.resolve()
        for item in stream.infolist():
            destination = (target / item.filename).resolve()
            if root not in destination.parents and destination != root:
                raise SystemExit("Unsafe path in source archive")
        stream.extractall(target)
else:
    raise SystemExit(f"Unsupported source archive: {archive}")
PY
SOURCE_DIR="$(find "$WORK/unpacked" -mindepth 1 -maxdepth 1 -type d -print -quit)"
test -n "$SOURCE_DIR" || { echo "pygame-ce source unpack failed" >&2; exit 7; }
echo "pygame-ce source: $SOURCE_DIR"

# Upstream meson.build rejects Android outright; patch that one block
# (fails loudly if upstream text changes). Freetype and MIDI are disabled
# below because no Android builds of those libraries are provisioned;
# pygame.font still works through SDL_ttf.
"$PY" "$PACKAGING/patch_pygame_android.py" "$SOURCE_DIR"

echo "==> Building wheel with cibuildwheel (android/arm64_v8a, $PY_TAG)"
"$PY" -c 'import cibuildwheel' 2>/dev/null || "$PY" -m pip install --disable-pip-version-check 'cibuildwheel==4.2.1'
"$PY" -c 'import wheel' 2>/dev/null || "$PY" -m pip install --disable-pip-version-check wheel
export ANDROID_API_LEVEL=30
export CIBW_BUILD="${PY_TAG}-*"
export CIBW_ARCHS_ANDROID='arm64_v8a'
export CIBW_BUILD_FRONTEND='build'
export CIBW_TEST_SKIP='*'
export CIBW_BUILD_VERBOSITY=1
# Repair is disabled on purpose: the layout is fixed by the surgery step
# below (plain .libs/*.so + $ORIGIN/../.libs RUNPATH), which cibuildwheel's
# auditwheel-style repair would rename to hashed library file names.
export CIBW_REPAIR_WHEEL_COMMAND=''
export CIBW_XBUILD_TOOLS_ANDROID='ninja'
export CIBW_CONFIG_SETTINGS_ANDROID='setup-args=-Dmidi=disabled'
export CIBW_ENVIRONMENT_ANDROID="PKG_CONFIG_PATH=$SYSROOT/lib/pkgconfig PKG_CONFIG_LIBDIR=$SYSROOT/lib/pkgconfig SDL2_DIR=$SYSROOT"
# cibuildwheel downloads the target CPython from Maven Central, which
# intermittently rate-limits CI runners (HTTP 429); a failure there
# happens seconds in, before any real compile work, so retry the whole
# invocation a few times instead of failing the run on a transient.
attempt=1
until "$PY" -m cibuildwheel "$SOURCE_DIR" --platform android --archs arm64_v8a --output-dir "$OUT"; do
  if (( attempt >= 3 )); then
    echo "cibuildwheel failed after $attempt attempts" >&2
    exit 1
  fi
  echo "cibuildwheel attempt $attempt failed; retrying in 30s..."
  attempt=$((attempt + 1))
  sleep 30
done

echo "==> Wheel surgery: exact SDL .libs layout + RUNPATH"
"$PY" - "$OUT" "$SYSROOT/lib" "$EXPECTED_SDL2_SHA256" <<'PY'
import hashlib, pathlib, re, shutil, subprocess, sys, zipfile

out = pathlib.Path(sys.argv[1])
sysroot_lib = pathlib.Path(sys.argv[2])
expected_sha = sys.argv[3]
wheels = sorted(out.glob("pygame_ce-*-android*.whl")) + sorted(out.glob("pygame-*-android*.whl"))
if len(wheels) != 1:
    raise SystemExit(f"Expected exactly one android wheel in {out}, found: {wheels}")
wheel_path = wheels[0]
print(f"wheel: {wheel_path.name}")
work = wheel_path.parent / ".pygame-wheel-fix"
if work.exists():
    shutil.rmtree(work)
work.mkdir()
with zipfile.ZipFile(wheel_path) as zf:
    zf.extractall(work)
libs_dir = work / ".libs"
libs_dir.mkdir(exist_ok=True)
for so in sorted(p for p in sysroot_lib.iterdir() if ".so" in p.name):
    shutil.copy2(so, libs_dir / so.name)
    print(f"  .libs/{so.name}")
    if so.is_symlink():
        resolved = so.resolve()
        if resolved.name != so.name and not (libs_dir / resolved.name).exists():
            shutil.copy2(resolved, libs_dir / resolved.name)
            print(f"  .libs/{resolved.name} (versioned soname target)")
digest = hashlib.sha256((libs_dir / "libSDL2.so").read_bytes()).hexdigest()
if digest != expected_sha:
    raise SystemExit(f".libs/libSDL2.so SHA-256 mismatch after surgery: {digest} != {expected_sha}")
canonical = {p.name for p in libs_dir.iterdir() if p.is_file() and ".so" in p.name}

def canonical_target(lib):
    if lib in canonical:
        return lib
    matches = [c for c in canonical if lib.startswith(c + ".") or c.startswith(lib + ".")]
    return sorted(matches, key=len)[0] if matches else None

extensions = sorted(work.rglob("*.so"))
if not extensions:
    raise SystemExit("no extension modules found in wheel")
for ext in extensions:
    # Never patchelf the bundled libraries themselves: libSDL2.so is
    # verified by exact SHA-256 in the app at load time.
    if libs_dir in ext.parents:
        continue
    needed = subprocess.run(
        ["readelf", "-d", str(ext)], capture_output=True, text=True, check=False
    ).stdout
    for lib in re.findall(r"\(NEEDED\)\s+Shared library: \[([^\]]+)\]", needed):
        target = canonical_target(lib)
        if target and target != lib:
            print(f"  {ext.name}: {lib} -> {target}")
            subprocess.run(["patchelf", "--replace-needed", lib, target, str(ext)], check=True)
    subprocess.run(
        ["patchelf", "--set-rpath", "$ORIGIN/../.libs", str(ext)], check=True
    )
    print(f"  {ext.relative_to(work)}: RUNPATH=$ORIGIN/../.libs")

(work / "packed").mkdir(parents=True, exist_ok=True)
subprocess.run([sys.executable, "-m", "wheel", "pack", str(work), "--dest-dir", str(work / "packed")], check=True)
packed = sorted((work / "packed").glob("*.whl"))
if len(packed) != 1:
    raise SystemExit(f"wheel pack produced {packed}")
wheel_path.unlink()
packed[0].rename(wheel_path)
shutil.rmtree(work)
print(f"repacked: {wheel_path.name}")
PY

echo "==> Verification"
shopt -s nullglob
final_wheels=("$OUT"/pygame_ce-*android*.whl "$OUT"/pygame-*android*.whl)
test "${#final_wheels[@]}" -eq 1 || { echo "Expected one final wheel, found ${#final_wheels[@]}" >&2; exit 8; }
FINAL="${final_wheels[0]}"
unzip -l "$FINAL" | grep -E '\.libs/libSDL2\.so$' >/dev/null || { echo ".libs/libSDL2.so missing in final wheel" >&2; exit 9; }
VERIFY_DIR="$WORK/verify"
mkdir -p "$VERIFY_DIR"
unzip -qo "$FINAL" -d "$VERIFY_DIR"
ACTUAL="$(sha256sum "$VERIFY_DIR/.libs/libSDL2.so" | awk '{print $1}')"
test "$ACTUAL" = "$EXPECTED_SDL2_SHA256" || { echo "Final libSDL2.so SHA-256 mismatch: $ACTUAL" >&2; exit 10; }
if [[ -n "$READELF" ]]; then
  for so in "$VERIFY_DIR"/pygame/*.so; do
    [[ -f "$so" ]] || continue
    "$READELF" -d "$so" | grep -F 'Library runpath: [$ORIGIN/../.libs]' >/dev/null \
      || { echo "RUNPATH missing on $so" >&2; exit 11; }
  done
fi
sha256sum "$FINAL" > "$OUT/$(basename "$FINAL").sha256"
echo "OK: $FINAL"
ls -lh "$FINAL"
