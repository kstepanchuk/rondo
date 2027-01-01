#!/usr/bin/env python3
"""Synthetic small uncompressed Bayer DNG; no camera capture or personal metadata."""
import array,struct,sys
from pathlib import Path
w,h=800,600
def shorts(*v):return struct.pack('<'+'H'*len(v),*v)
def longs(*v):return struct.pack('<'+'I'*len(v),*v)
def rationals(*v):return b''.join(struct.pack('<ii',a,b) for a,b in v)
def ascii(v):return v.encode()+b'\0'
tags={
  254:(4,1,longs(0)),256:(4,1,longs(w)),257:(4,1,longs(h)),
  258:(3,1,shorts(16)),259:(3,1,shorts(1)),262:(3,1,shorts(32803)),
  271:(2,len(ascii('Rondo')),ascii('Rondo')),272:(2,len(ascii('QA Synthetic')),ascii('QA Synthetic')),
  273:(4,1,longs(0)),274:(3,1,shorts(1)),277:(3,1,shorts(1)),278:(4,1,longs(h)),
  279:(4,1,longs(w*h*2)),284:(3,1,shorts(1)),33421:(3,2,shorts(2,2)),33422:(1,4,bytes([0,1,1,2])),
  50706:(1,4,bytes([1,4,0,0])),50707:(1,4,bytes([1,1,0,0])),
  50708:(2,len(ascii('Rondo QA Synthetic DNG')),ascii('Rondo QA Synthetic DNG')),
  50710:(1,3,bytes([0,1,2])),50711:(3,1,shorts(1)),50713:(3,2,shorts(1,1)),
  50714:(3,1,shorts(16)),50717:(4,1,longs(4095)),50718:(5,2,rationals((1,1),(1,1))),
  50719:(4,2,longs(0,0)),50720:(4,2,longs(w,h)),
  50721:(10,9,rationals((1,1),(0,1),(0,1),(0,1),(1,1),(0,1),(0,1),(0,1),(1,1))),
  50728:(5,3,rationals((1,1),(1,1),(1,1))),50778:(3,1,shorts(21)),
  50829:(4,4,longs(0,0,h,w))
}
off=8+2+len(tags)*12+4
extras=bytearray(); entries=bytearray()
for tag,(typ,n,data) in sorted(tags.items()):
    entries+=struct.pack('<HHI',tag,typ,n)
    if len(data)<=4: entries+=data.ljust(4,b'\0')
    else:
        entries+=longs(off+len(extras)); extras+=data
        if len(extras)%2:extras+=b'\0'
strip=off+len(extras)
idx=list(sorted(tags)).index(273)*12+8
entries[idx:idx+4]=longs(strip)
samples=array.array('H',(128+(x*3+y*2)%3600 for y in range(h) for x in range(w)))
assert sys.byteorder=='little'
Path(sys.argv[1]).write_bytes(b'II'+shorts(42)+longs(8)+shorts(len(tags))+entries+longs(0)+extras+samples.tobytes())
