#!/usr/bin/env python3
"""Verify packaged spaniel texture layers and the pinned material fixes."""
import hashlib
import json
import pathlib
import struct
import zipfile

root = pathlib.Path(__file__).resolve().parents[1]
patches = json.loads((root / "ModelData/spaniel-material-patches.json").read_text())
assert len(patches) == 8
for name, spec in sorted(patches.items()):
    with zipfile.ZipFile(root / "Assets" / (name + ".usdz")) as archive:
        members = archive.infolist()
        assert members[0].filename.endswith(".usdc"), name
        assert hashlib.sha256(archive.read(members[0])).hexdigest() == spec["patched_sha256"], name
        for texture in ("0/spaniel-coat.jpg", "0/spaniel-normal.jpg"):
            assert archive.read(texture).startswith(bytes.fromhex("ffd8")), (name, texture)
        for member in members:
            archive.fp.seek(member.header_offset)
            header = archive.fp.read(30)
            name_len, extra_len = struct.unpack_from("<HH", header, 26)
            assert member.compress_type == zipfile.ZIP_STORED
            assert (member.header_offset + 30 + name_len + extra_len) % 64 == 0, name
        assert archive.testzip() is None, name
    print("Verified spaniel material, textures and alignment:", name)
