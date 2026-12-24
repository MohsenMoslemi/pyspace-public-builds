#!/usr/bin/env python3
"""Apply narrowly scoped Android fixes to pygame-ce's sdist.

Upstream meson.build explicitly rejects Android:

    elif host_machine.system() == 'android'
        plat = 'android'
        error(
            'The meson buildconfig of pygame-ce does not support android for now.',
            'However it may be added in the future',
        )

PySpace's embedded SDL host, NDK cross compiler and pkg-config SDL
sysroot already provide everything the Linux path needs, so the
rejection is removed and Android follows the common (non-Windows,
non-Emscripten) dependency path. Fails loudly if the expected upstream
text is not found exactly once, so an upstream change cannot silently
skip the patch.
"""
from __future__ import annotations

import pathlib
import sys

if len(sys.argv) != 2:
    raise SystemExit("Usage: patch_pygame_android.py PYGAME_CE_SOURCE_DIR")

source = pathlib.Path(sys.argv[1])
meson_file = source / "meson.build"
content = meson_file.read_text(encoding="utf-8")

rejected = (
    "elif host_machine.system() == 'android'\n"
    "    plat = 'android'\n"
    "    error(\n"
    "        'The meson buildconfig of pygame-ce does not support android for now.',\n"
    "        'However it may be added in the future',\n"
    "    )\n"
)
allowed = (
    "elif host_machine.system() == 'android'\n"
    "    plat = 'android'\n"
)
count = content.count(rejected)
if count != 1:
    raise SystemExit(
        f"Expected exactly one Android rejection block in meson.build, found {count}."
    )
meson_file.write_text(content.replace(rejected, allowed), encoding="utf-8")
print("patched pygame-ce meson.build: Android platform allowed")

# The pypm (portmidi) extension is built whenever a portmidi dependency
# is found, including a host one leaking into the cross build (its
# glibc headers then break the Android compile). PySpace does not ship
# portmidi, so never build pypm on Android; pygame.midi stays unavailable
# rather than failing the whole wheel.
src_c_file = source / "src_c" / "meson.build"
src_c_content = src_c_file.read_text(encoding="utf-8")
pypm_guard = "if portmidi_dep.found()\n    pypm = py.extension_module("
pypm_allowed = "if portmidi_dep.found() and plat != 'android'\n    pypm = py.extension_module("
count = src_c_content.count(pypm_guard)
if count != 1:
    raise SystemExit(
        f"Expected exactly one pypm guard in src_c/meson.build, found {count}."
    )
src_c_file.write_text(src_c_content.replace(pypm_guard, pypm_allowed), encoding="utf-8")
print("patched src_c/meson.build: pypm (portmidi) skipped on Android")

# The _camera extension always links on non-Windows (only its V4L2
# backend file is Linux-gated), leaving undefined v4l2_* symbols on
# Android, which has no V4L2 devices (PySpace camera access is CameraX
# through its own bridge). Skip the whole _camera block on Android;
# pygame.camera then simply reports no camera module, as on platforms
# built without it.
src_c_content = src_c_file.read_text(encoding="utf-8")
camera_open = "# pygame._camera\npg_camera_sources = ['_camera.c']"
camera_open_patched = "# pygame._camera\nif plat != 'android'\npg_camera_sources = ['_camera.c']"
camera_close = (
    "_camera = py.extension_module(\n"
    "    '_camera',\n"
    "    pg_camera_sources,\n"
    "    c_args: warnings_error,\n"
    "    dependencies: pg_base_deps,\n"
    "    link_args: pg_camera_link,\n"
    "    install: true,\n"
    "    subdir: pg,\n"
    ")\n"
)
camera_close_patched = camera_close + "endif\n"
for label, needle in (("open", camera_open), ("close", camera_close)):
    count = src_c_content.count(needle)
    if count != 1:
        raise SystemExit(
            f"Expected exactly one _camera {label} in src_c/meson.build, found {count}."
        )
src_c_content = src_c_content.replace(camera_open, camera_open_patched)
src_c_content = src_c_content.replace(camera_close, camera_close_patched)
src_c_file.write_text(src_c_content, encoding="utf-8")
print("patched src_c/meson.build: _camera (V4L2) skipped on Android")
