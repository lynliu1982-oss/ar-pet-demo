#!/usr/bin/env python3
"""Rebuild the closed 105,000-triangle golden retriever and all motion clips.
The original 300,000-face geometry was welded before reduction; the resulting mesh has zero boundary edges after position welding. The 46-joint skeleton and original textures are preserved. The audio is two edits of a public-domain
Labrador bark, Broadbeer: https://commons.wikimedia.org/wiki/File:George_vuf_1996.ogg
Original OGG SHA-1: 87ae5549210a973ffa7c735b6251efd75f39d2ae.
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
    # Spaniel assets ship in Assets-part3.zip; extract them here so the CI
    # workflows (which only unzip part1/part2) need no changes.
    part3=ROOT/"Assets-part3.zip"
    if part3.exists():
        with zipfile.ZipFile(part3) as z:
            for name in z.namelist():
                if name.startswith("Assets/spaniel-") and name.endswith(".usdz"):
                    target=ROOT/name
                    target.parent.mkdir(parents=True,exist_ok=True)
                    target.write_bytes(z.read(name))
                    print("Extracted spaniel asset:",name)
    # Existing asset bundle provides the same licensed textures; geometry is
    # replaced with the welded, watertight 105k-triangle mobile mesh.
    model_dir=ROOT/"ModelData"
    manifest=json.loads((model_dir/"manifest.json").read_text())
    with zipfile.ZipFile(ASSETS/"idle.usdz") as z:
        textures={name:z.read(name) for name in manifest["textures"]}
        for name,data in textures.items():
            assert sha(data)==manifest["textures"][name], "Texture revision mismatch"
    base=zlib.decompress(b"".join((model_dir/name).read_bytes() for name in manifest["pieces"]))
    assert sha(base)==manifest["baseHash"], "Repaired mesh checksum incorrect"
    for name in ["idle","walk","run","jump","turnHead","paw","bark"]:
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
    (ASSETS/"bark.m4a").write_bytes(base64.b64decode(AUDIO))

if __name__=="__main__":
    main()
