# PySpace Tkinter Android build candidate

## Scope

The manual workflow `.github/workflows/build-tkinter-android.yml` prepares a shared
Tcl/Tk payload and cross-compiles CPython's own `Modules/_tkinter.c` separately
for every CPython runtime currently published by PySpace:

- CPython 3.13.18
- CPython 3.14.11
- CPython 3.15.3

All outputs target Android ARM64 (`arm64-v8a`) with minimum API 30, using NDK
27.3.13750724. The workflow is manual-only, uploads temporary Actions artifacts,
does not publish to the Wheelhouse, and requires no repository secrets.

## Pinned inputs

- AndroWish Tcl/Tk 9.1.0 reference APK: `johnbuckman/androwish-tcl91` v1.0b2,
  SHA-256 `e0e91ad91186f415223f7998b23187a9ed006115da3ba7cf419b1b835f8ad80f`.
- Tcl 9.1.0 source headers: `tcltk/tcl`, commit
  `8cd214142108c3620d23a5bda1d928ddb0e4e7b8`.
- Tk 9.1.0 source headers: `tcltk/tk`, commit
  `3f45110c0a568b70f2ebd5412f215e87d199bc7d`.
- Each CPython prefix is downloaded from the matching PySpace runtime release
  and verified against the SHA-256 in `PySpace-Python-Runtimes/catalog.json`.

## Artifacts

1. `pyspace-tk-runtime-tcltk-9.1.0-android30-arm64`
   - `tk-runtime/lib/`: ARM64 native Tcl/Tk, SDL2/AGG and companion libraries.
   - `tk-runtime/share/tcl9.1/` and `tk-runtime/share/sdl2tk9.1/`: Tcl/Tk script
     libraries and fonts extracted from the pinned AndroWish APK.
2. One version-specific `pyspace-tkinter-cpX.Y.Z-android30-arm64` artifact per
   CPython runtime.
   - `prefix/lib/pythonX.Y/lib-dynload/_tkinter.so`: the compiled extension,
     laid out as an overlay for the matching CPython prefix.
   - Build manifest and SHA-256 checksum.

When assembled for further testing, keep `prefix/` and `tk-runtime/` as sibling
directories. The extension's relative RUNPATH is built for that layout.

## Important integration boundary

This first build reuses the already-working AndroWish Tcl/Tk 9.1.0 Android
native payload and compiles the Python-to-Tcl/Tk binding for each PySpace
CPython ABI. It does **not** rebuild the SDL/AGG Tk backend from source.

AndroWish's current Android launcher owns an SDLActivity-based lifecycle. That
is not the same as PySpace's shared FrameView rendering contract. Therefore
these outputs are compile/link candidates only; they must not be treated as
production-ready or added to the Wheelhouse until the SDL lifecycle, event
thread, and rendering target have been adapted and validated inside PySpace.

The next engineering stage after a successful Actions build is an Android
runtime probe, followed by a deliberate FrameView-compatible Tk backend
integration. A separate Activity/window is not an acceptable final solution.
