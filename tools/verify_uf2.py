"""Validate all blocks before relying on the application-only UF2 layout."""
import struct
import sys
import hashlib
from pathlib import Path

image = Path(sys.argv[1]).read_bytes()
if not image or len(image)%512:
    raise ValueError('bad UF2 size')
for i in range(len(image)//512):
    a,b,flags,address,n,index,total,family = struct.unpack_from('<8I',image,i*512)
    end, = struct.unpack_from('<I',image,i*512+508)
    if (a,b,flags,index,total,family,end)!=(0x0a324655,0x9e5d5157,0x2000,i,len(image)//512,0xada52840,0x0ab16f30):
        raise ValueError(f'bad UF2 block {i}')
    if n!=256 or address!=0x27000+i*256 or address+n>0xec000:
        raise ValueError(f'outside application or noncontiguous at {i}')
print(f'{total} blocks [0x27000,{address+n:#x})',hashlib.sha256(image).hexdigest())
