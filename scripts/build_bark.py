#!/usr/bin/env python3
"""Rebuild the closed 200,000-triangle golden retriever and all motion clips.
The original 300,000-face geometry was welded before reduction; the resulting mesh has zero boundary edges after position welding. The 46-joint skeleton and original textures are preserved. The audio is two bark excerpts from Sheyvan, Large Dog Barking (CC0), edited and pitch-adjusted: https://freesound.org/people/Sheyvan/sounds/522921/.
"""
import base64, bz2, hashlib, pathlib, struct, zipfile, zlib, json

ROOT=pathlib.Path(__file__).resolve().parent.parent
ASSETS=ROOT/"Assets"
AUDIO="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"

def sha(data):
    return hashlib.sha256(data).hexdigest()

def off(b):
    value=int.from_bytes(b, "little")
    return -(value & ((1<<63)-1)) if value & (1<<63) else value

def patch(old, delta):
    assert delta[:8]==b"BSDIFF40"
    ctrl_len,diff_len,size=[off(delta[i:i+8]) for i in (8,16,24)]
    ctrl=bz2.decompress(delta[32:32+ctrl_len])
    diff=bz2.decompress(delta[32+ctrl_len:32+ctrl_len+diff_len])
    extra=bz2.decompress(delta[32+ctrl_len+diff_len:])
    new=bytearray()
    old_pos=diff_pos=extra_pos=ctrl_pos=0
    while len(new)<size:
        x,y,z=[off(ctrl[i:i+8]) for i in range(ctrl_pos,ctrl_pos+24,8)]
        ctrl_pos+=24
        assert x>=0 and y>=0 and len(new)+x+y<=size
        new.extend(((diff[diff_pos+i]+(old[old_pos+i] if 0<=old_pos+i<len(old) else 0))&255) for i in range(x))
        diff_pos+=x
        old_pos+=x
        new.extend(extra[extra_pos:extra_pos+y])
        extra_pos+=y
        old_pos+=z
    assert len(new)==size
    return bytes(new)

def add_aligned(z,name,data):
    # USDZ requires each uncompressed ZIP member's data offset to be 64-byte aligned.
    info=zipfile.ZipInfo(name)
    info.compress_type=zipfile.ZIP_STORED
    offset=z.fp.tell()+30+len(name.encode("utf-8"))
    pad=(-offset)%64
    if pad and pad<4: pad+=64
    if pad: info.extra=struct.pack("<HH",0x1986,pad-4)+bytes(pad-4)
    z.writestr(info,data)

def main():
    # Only extract the shipped animations. A missing transition must fail the
    # build even on a machine that has stale files from a previous checkout.
    required = {"Assets/spaniel-" + clip + ".usdz" for clip in
                ("idle", "walk", "run", "sit", "eat", "sit-down", "sit-idle", "stand-up")}
    ASSETS.mkdir(exist_ok=True)
    # Normalize the spaniel's body material to the same native USD Preview
    # Surface network used by the working golden retriever. Keep the rig,
    # motion, fur meshes and original image textures unchanged.
    material_patches=json.loads((ROOT/"ModelData/spaniel-material-patches.json").read_text())
    with zipfile.ZipFile(ROOT / "Assets-part3.zip") as archive:
        names = archive.namelist()
        missing = sorted(name for name in required if names.count(name) != 1)
        if missing:
            raise ValueError(f"Missing or duplicate spaniel clips: {missing}")
        for name in sorted(required):
            target = ROOT / name
            original=archive.read(name)
            spec=material_patches[pathlib.Path(name).stem]
            import io
            with zipfile.ZipFile(io.BytesIO(original)) as source:
                members=source.namelist()
                root=members[0]
                layer=source.read(root)
                assert sha(layer)==spec["original_sha256"], "Unexpected spaniel source layer"
                fixed=patch(layer,base64.b64decode(spec["delta"]))
                assert sha(fixed)==spec["patched_sha256"], "Spaniel material patch mismatch"
                # RealityKit receives separate image resources as well as the
                # skinned USDZ. This avoids relying on the USD importer for
                # the coat material. The patched layer excludes loose fur
                # meshes that produced broken dark geometry on device.
                for member, digest in {
                    "0/spaniel-coat.jpg": "cabba2aa5f7864e0df95c1f0ac87fe178fd87153837813a645ba90fe0dda7a35",
                    "0/spaniel-normal.jpg": "67555cc201e64e124dbecdf3244dba94ef019db8f512e4f8ecb00ad1d9b44d6a",
                }.items():
                    image=source.read(member)
                    assert sha(image)==digest, "Spaniel texture mismatch"
                    (ASSETS/pathlib.PurePosixPath(member).name).write_bytes(image)
                tmp=target.with_suffix(".usdz.tmp")
                with zipfile.ZipFile(tmp,"w") as output:
                    add_aligned(output,root,fixed)
                    for member in members[1:]:
                        add_aligned(output,member,source.read(member))
            tmp.replace(target)
            with zipfile.ZipFile(target) as model:
                layers = model.namelist()
                if not layers or not layers[0].endswith((".usdc", ".usda", ".usd")):
                    raise ValueError(f"No USD root in {name}")
                if not any(path.lower().endswith((".png", ".jpg", ".jpeg")) for path in layers):
                    raise ValueError(f"No embedded textures in {name}")
                if model.testzip() is not None:
                    raise ValueError(f"Damaged spaniel clip: {name}")
            print("Verified spaniel asset:", name)
    # Rebuild the retriever from the checked mesh and original textures.
    model_dir=ROOT/"ModelData"
    manifest=json.loads((model_dir/"manifest.json").read_text())
    with zipfile.ZipFile(ASSETS/"idle.usdz") as z:
        textures={name:z.read(name) for name in manifest["textures"]}
        for name,data in textures.items():
            assert sha(data)==manifest["textures"][name], "Texture revision mismatch"
    base=zlib.decompress(b"".join((model_dir/name).read_bytes() for name in manifest["pieces"]))
    assert sha(base)==manifest["baseHash"], "Repaired mesh checksum incorrect"
    for name in ["idle"] + list(manifest["animations"]):
        if name=="idle":
            layer=base
        else:
            spec=manifest["animations"][name]
            layer=patch(base,base64.b64decode(spec["delta"]))
            assert sha(layer)==spec["sha256"], "Motion layer checksum incorrect"
        output=ASSETS/(name+".usdz")
        tmp=ASSETS/(name+".usdz.tmp")
        with zipfile.ZipFile(tmp,"w") as z:
            add_aligned(z,"gold-"+name+".usdc",layer)
            for path,data in textures.items():
                add_aligned(z,path,data)
        with zipfile.ZipFile(tmp) as z:
            for info in z.infolist():
                z.fp.seek(info.header_offset)
                header=z.fp.read(30)
                name_len,extra_len=struct.unpack_from("<HH",header,26)
                assert (info.header_offset+30+name_len+extra_len)%64==0
            assert z.testzip() is None
        tmp.replace(output)
        print("Verified closed mesh motion asset:",name)
    bark=base64.b64decode(AUDIO)
    assert sha(bark)=="a87f6a092769cd244ca1cce1aa63b278beffb2bbda4d82fbcd19a0e80e1d338e"
    (ASSETS/"bark.m4a").write_bytes(bark)
    icon_dir=ROOT/"IconData"
    icon_bytes=base64.b64decode("".join(p.read_text() for p in sorted(icon_dir.glob("icon-*.b64"))))
    assert sha(icon_bytes)=="91a8ed493c63a421dc1bdc8f6b311017062fe73920667be9537a16136e724489"
    app_icon=ROOT/"Assets.xcassets"/"AppIcon.appiconset"
    app_icon.mkdir(parents=True,exist_ok=True)
    for old in app_icon.glob("*.png"): old.unlink()
    (app_icon/"AppIcon.png").write_bytes(icon_bytes)
    (app_icon/"Contents.json").write_text(json.dumps({"images":[{"filename":"AppIcon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}))
    motion_dir=ROOT/"MotionData"
    catalog=json.loads((motion_dir/"catalog.json").read_text())
    assert len(catalog["clips"])==20 and len(catalog["joints"])==46
    for clip in catalog["clips"]:
        name=clip["id"]
        source=motion_dir/(name+".json")
        data=json.loads(source.read_text())
        assert data["id"]==name and len(base64.b64decode(data["data"]))==data["frameCount"]*46*14
        (ASSETS/("motion-"+name+".json")).write_bytes(source.read_bytes())
    (ASSETS/"motion-catalog.json").write_bytes((motion_dir/"catalog.json").read_bytes())
    print("Verified compact 20-clip canine motion bank")
    render_dir=ROOT/"RenderData"
    look_manifest=json.loads((render_dir/"manifest.json").read_text())
    for name,spec in look_manifest.items():
        data=b"".join((render_dir/piece).read_bytes() for piece in spec["pieces"])
        assert len(data)==spec["bytes"] and sha(data)==spec["sha256"], "Look texture revision mismatch"
        (ASSETS/name).write_bytes(data)
        print("Verified look texture:",name)

if __name__=="__main__":
    main()
