#!/usr/bin/env python3
"""Fetch a verified PyPI sdist without relying on host-platform wheels."""
from __future__ import annotations
import hashlib
import json
import os
import pathlib
import sys
import urllib.request
from packaging.version import InvalidVersion, Version

name = sys.argv[1]
requested = sys.argv[2] if len(sys.argv) > 2 and sys.argv[2] else None
out = pathlib.Path(sys.argv[3]).resolve()
out.mkdir(parents=True, exist_ok=True)
headers = {"User-Agent": "PySpace-Android-Wheelhouse/1.0"}
if requested:
    req = urllib.request.Request(f"https://pypi.org/pypi/{name}/{requested}/json", headers=headers)
    with urllib.request.urlopen(req, timeout=45) as response:
        data = json.load(response)
    version = data["info"]["version"]
    files = [item for item in data.get("urls", []) if item.get("packagetype") == "sdist" and not item.get("yanked", False)]
else:
    req = urllib.request.Request(f"https://pypi.org/pypi/{name}/json", headers=headers)
    with urllib.request.urlopen(req, timeout=45) as response:
        data = json.load(response)
    candidates = []
    for candidate_version, release_files in data.get("releases", {}).items():
        try:
            parsed = Version(candidate_version)
        except InvalidVersion:
            continue
        sdists = [item for item in release_files if item.get("packagetype") == "sdist" and not item.get("yanked", False)]
        if not parsed.is_prerelease and not parsed.is_devrelease and sdists:
            candidates.append((parsed, candidate_version, sdists))
    if not candidates:
        raise SystemExit(f"No stable source release is published for {name}.")
    _, version, files = max(candidates, key=lambda item: item[0])
if not files:
    raise SystemExit(f"No source distribution is published for {name}=={version}; refusing to build from a host wheel.")
source = files[0]
filename = source["filename"]
destination = out / filename
with urllib.request.urlopen(source["url"], timeout=120) as response, destination.open("wb") as target:
    digest = hashlib.sha256()
    while chunk := response.read(1024 * 1024):
        digest.update(chunk)
        target.write(chunk)
expected = source["digests"]["sha256"]
if digest.hexdigest() != expected:
    destination.unlink(missing_ok=True)
    raise SystemExit(f"SHA256 mismatch for {filename}; source archive rejected.")
print(json.dumps({"name": name, "version": version, "filename": filename, "sha256": expected, "path": str(destination)}, sort_keys=True))
