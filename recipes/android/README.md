# PySpace Android Kivy wheel build

This recipe produces **pip-installable** Kivy 2.3.2 wheels for PySpace.

Target matrix:
- CPython 3.13 ABI: `cp313-cp313-android_30_arm64_v8a`
- CPython 3.14 ABI: `cp314-cp314-android_30_arm64_v8a`

The wheel contains Kivy's compiled extension modules and a flat `.libs/`
directory with the SDL2, SDL2_image, SDL2_mixer and SDL2_ttf shared libraries.
The recipe builds SDL2 from hash-pinned upstream release tarballs and Kivy
from its hash-pinned PyPI source distribution. It uses cibuildwheel's Android
cross-compilation backend, not python-for-android's application Distribution.

## Run

Open the GitHub Actions workflow **Build Kivy 2.3.2 Android ARM64 pip wheels**
and run it manually, or push a change to the `kivy-wheels-android-api30`
branch. Each matrix job uploads a separate wheel artifact and SHA256SUMS.

## Acceptance gates

- Wheel filename and embedded WHEEL tag match CPython minor + Android API 30 + ARM64.
- Kivy metadata is version 2.3.2.
- The four SDL libraries are present under a flat `.libs/`.
- Every ELF is ELF64/AArch64 and 16 KB page-aligned.
- Every `DT_NEEDED` dependency is supplied by the wheel or Android's stable system ABI.

A successful wheel build is **not yet proof of successful installation and
runtime loading in PySpace**. The app must still load the wheel's native
libraries and provide the SDL2 Android Java/Activity integration before Kivy
can render. The SDL Java glue is included in the workflow artifact separately.
