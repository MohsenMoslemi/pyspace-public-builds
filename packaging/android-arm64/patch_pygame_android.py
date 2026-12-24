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
