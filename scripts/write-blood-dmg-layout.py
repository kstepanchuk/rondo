#!/usr/bin/env python3
"""Build a fresh Finder layout on a mounted preview disk (no Finder automation)."""
import argparse
from pathlib import Path
from ds_store import DSStore
from mac_alias import Alias, Bookmark

p=argparse.ArgumentParser(description=__doc__)
p.add_argument('--volume',type=Path,required=True)
p.add_argument('--template',type=Path,required=True)
a=p.parse_args()
vol=a.volume
bg=vol/'.background/background.tiff'
assert bg.is_file(),bg
assert (vol/'Rondo Blood Preview.app').is_dir()
assert (vol/'Applications').is_symlink()
assert (vol/'Начало работы.html').is_file()
with DSStore.open(str(a.template),'r') as original:
    bwsp=original['.']['bwsp'].copy()
    icvp=original['.']['icvp'].copy()
# Preserve the original Rondo layout and spacing, but recreate both background
# pointers against this HFS+ volume. Never reuse the template's developer paths.
bwsp.update(WindowBounds='{{200, 200}, {660, 692}}',ShowTabView=False,
            ShowStatusBar=False,ShowToolbar=False,ShowSidebar=False,ContainerShowSidebar=False)
icvp['backgroundImageAlias']=Alias.for_file(str(bg)).to_bytes()
icvp.update(iconSize=128.0,textSize=13.0,arrangeBy='none',showItemInfo=False,
            backgroundType=2,labelOnBottom=True)
bookmark=Bookmark.for_file(str(bg))
with DSStore.open(str(vol/'.DS_Store'),'w+') as store:
    store['.']['bwsp']=bwsp
    store['.']['icvp']=icvp
    store['.']['pBBk']=bookmark
    store['.']['vSrn']=('long',1)
    store['.']['icvl']=('type',b'icnv')
    store['Rondo Blood Preview.app']['Iloc']=(170,170)
    store['Applications']['Iloc']=(490,170)
    store['Начало работы.html']['Iloc']=(330,430)
print('Rondo preview Finder layout: app (170,170), Applications (490,170), guide (330,430)')
