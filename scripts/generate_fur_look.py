"""Offline look-map generator from the existing gold USDZ texture atlas.
Requires numpy and pillow for offline use; app's prebuild only joins verified data.
Usage: python scripts/generate_fur_look.py Assets/idle.usdz RenderData
"""
from pathlib import Path
import io, json, hashlib, sys, zipfile
import numpy as np
from PIL import Image
source=Path(sys.argv[1]); target=Path(sys.argv[2]);target.mkdir(parents=True,exist_ok=True)
with zipfile.ZipFile(source) as z:
    base=np.asarray(Image.open(io.BytesIO(z.read("0/gold-base.jpg"))).convert("RGB")).astype(np.float32)/255
    normal=np.asarray(Image.open(io.BytesIO(z.read("0/gold-normal.jpg"))).convert("RGB")).astype(np.float32)/255
lum=base[:,:,0]*.2126+base[:,:,1]*.7152+base[:,:,2]*.0722
weight=np.clip((lum-.17)/.25,0,1);weight=weight**2*(3-2*weight)
rough=.72+.20*weight
v=normal*2-1;n=v.copy();n[:,:,:2]*=(1-.55*weight)[:,:,None];n[:,:,2]=np.maximum(n[:,:,2],.15);n/=np.maximum(np.linalg.norm(n,axis=2,keepdims=True),1e-6)
out=np.clip((n+1)/2,0,1);out=normal*(1-weight[:,:,None])+out*weight[:,:,None]
maps={"arpet-fur-roughness.png":Image.fromarray(np.round(rough*255).astype("uint8"),"L"),"arpet-fur-normal-soft.png":Image.fromarray(np.round(out*255).astype("uint8"),"RGB")}
manifest={}
for name,image in maps.items():
    buf=io.BytesIO();image.save(buf,format="PNG",optimize=True);raw=buf.getvalue();parts=[]
    for i in range(0,len(raw),384*1024):
        part=f"{name[:-4]}-{i//(384*1024):02d}.bin";(target/part).write_bytes(raw[i:i+384*1024]);parts.append(part)
    manifest[name]={"sha256":hashlib.sha256(raw).hexdigest(),"pieces":parts,"bytes":len(raw)}
(target/"manifest.json").write_text(json.dumps(manifest,separators=(",",":"))+"\n")
