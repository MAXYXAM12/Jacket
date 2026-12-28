#!/usr/bin/env python3
"""Remove makehybrid's synthetic FinderInfo from the signed app only.

makehybrid writes a nonzero extended location marker into every catalog
record, even when the staging bundle has no xattrs. This creates a FinderInfo
xattr on mount and breaks strict codesign. Never edit bundle contents or
resource forks. Refuse unknown image layouts and unexpected metadata.
"""
import argparse
import struct
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("image", type=Path)
parser.add_argument("app")
parser.add_argument("--verify", action="store_true")
args = parser.parse_args()
image = bytearray(args.image.read_bytes())
u16 = lambda b, i: struct.unpack_from(">H", b, i)[0]
u32 = lambda b, i: struct.unpack_from(">I", b, i)[0]
u64 = lambda b, i: struct.unpack_from(">Q", b, i)[0]
base = 0
if image[1024:1026] != b"H+":
    # makehybrid's Apple Partition Map uses 512-byte sectors.
    if image[:2] != b"ER" or image[512:514] != b"PM":
        raise ValueError("not a makehybrid HFS+ image")
    entries = u32(image, 516)
    if not 0 < entries <= 64:
        raise ValueError("invalid partition map")
    partitions = [i*512 for i in range(1, entries+1)]
    offsets = [u32(image, i+8)*512 for i in partitions
               if image[i+48:i+80].split(b"\0")[0] == b"Apple_HFS"]
    if len(offsets) != 1:
        raise ValueError("expected exactly one HFS+ partition")
    base = offsets[0]
v = image[base+1024:base+1536]
if v[:2] != b"H+" or u64(v,352) != 0:
    raise ValueError("unexpected HFS+ version or extended attribute tree")
block = u32(v,40)
fork = v[272:352]
extents = [(base+u32(fork,i)*block, u32(fork,i+4)*block)
           for i in range(16,80,8) if u32(fork,i+4)]
if not extents or sum(n for _,n in extents) < u64(fork,0):
    raise ValueError("catalog overflow extents unsupported")
catalog = bytearray().join(image[o:o+n] for o,n in extents)
node_size = u16(catalog,32)
leaf = u32(catalog,24)
if node_size not in (512,1024,2048,4096,8192,16384,32768):
    raise ValueError("unexpected B-tree node size")
records = []
visited = set()
while leaf:
    if leaf in visited or (leaf+1)*node_size > len(catalog):
        raise ValueError("broken catalog leaf chain")
    visited.add(leaf)
    off = leaf*node_size
    b = catalog[off:off+node_size]
    if b[8] != 255:
        raise ValueError("not a catalog leaf")
    for i in range(u16(b,10)):
        key = u16(b,node_size-2*(i+1))
        data = key+2+u16(b,key)
        kind = u16(b,data)
        if kind not in (1,2):
            continue
        name = b[key+8:key+8+2*u16(b,key+6)].decode("utf-16-be")
        records.append((u32(b,key+2),u32(b,data+8),name,kind,off+data))
    leaf = u32(b,0)
roots = [r for r in records if r[0] == 2 and r[2] == args.app and r[3] == 1]
if len(roots) != 1:
    raise ValueError("signed app not found at volume root")
ids = {roots[0][1]}
while True:
    new = {r[1] for r in records if r[0] in ids and r[3] == 1}
    if new <= ids:
        break
    ids |= new
zero = bytes(32)
synthetic = bytes.fromhex("00000000000000000000ffffffff000000000000000000000000000000000000")
count = 0
for parent, ident, name, kind, pos in records:
    if ident not in ids and parent not in ids:
        continue
    if kind == 2 and u64(catalog,pos+168) != 0:
        raise ValueError("resource fork in app: "+name)
    finder = catalog[pos+48:pos+80]
    if finder == zero:
        continue
    if args.verify or finder != synthetic:
        raise ValueError("unexpected FinderInfo in signed app: "+name)
    catalog[pos+48:pos+80] = zero
    count += 1
if not args.verify:
    cursor = 0
    for offset,size in extents:
        image[offset:offset+size] = catalog[cursor:cursor+size]
        cursor += size
    args.image.write_bytes(image)
print(f"PASS signed app HFS+ catalog: {len(ids)} directories; {count} synthetic FinderInfo records cleared")
