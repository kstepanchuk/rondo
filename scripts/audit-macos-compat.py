#!/usr/bin/env python3
"""Read all nested Mach-O runtime slices; never modify a load command.
Fail closed for unsupported ARM64 runtimes or a minimum greater than --target.
This is a static deployment-target gate, not a substitute for testing on that OS.
"""
import argparse
import json
import os
import plistlib
import struct
import sys
from pathlib import Path

ARM64 = 0x0100000C
THIN = {b'\xcf\xfa\xed\xfe': ('<', 32), b'\xfe\xed\xfa\xcf': ('>', 32),
        b'\xce\xfa\xed\xfe': ('<', 28), b'\xfe\xed\xfa\xce': ('>', 28)}
FAT = {b'\xca\xfe\xba\xbe': ('>', False), b'\xbe\xba\xfe\xca': ('<', False),
       b'\xca\xfe\xba\xbf': ('>', True), b'\xbf\xba\xfe\xca': ('<', True)}
RUNTIME_TYPES = {2, 6, 7, 8, 11}  # executables, dylibs, dylinkers, bundles, kexts

def version(n):
    return (n >> 16, (n >> 8) & 255, n & 255)

def version_str(v):
    return '.'.join(map(str, v))

def parse_version(s):
    a = tuple(map(int, str(s).split('.')))
    if len(a) > 3 or not a:
        raise ValueError(f'Invalid version {s!r}')
    return a + (0,) * (3 - len(a))

def thin(f, off, size):
    f.seek(off)
    h = f.read(32)
    if len(h) < 28 or h[:4] not in THIN:
        return None
    endian, header = THIN[h[:4]]
    cpu, subtype, filetype, ncmds, nbytes, _ = struct.unpack_from(endian + '6I', h, 4)
    if filetype not in RUNTIME_TYPES:
        return None
    if nbytes > min(size - header, 16 * 1024 * 1024) or ncmds > nbytes // 8:
        raise ValueError('Malformed Mach-O command table')
    f.seek(off + header)
    cmds = f.read(nbytes)
    minima, platforms = [], []
    pos = 0
    for _ in range(ncmds):
        if pos + 8 > len(cmds):
            raise ValueError('Truncated load command')
        cmd, length = struct.unpack_from(endian + '2I', cmds, pos)
        if length < 8 or pos + length > len(cmds):
            raise ValueError('Invalid load command size')
        if cmd == 0x32 and length >= 24:  # LC_BUILD_VERSION
            platform, minimum = struct.unpack_from(endian+'2I', cmds, pos+8)
            platforms.append(platform)
            if platform == 1:
                minima.append(version(minimum))
        elif cmd == 0x24 and length >= 16:  # LC_VERSION_MIN_MACOSX
            platforms.append(1)
            minima.append(version(struct.unpack_from(endian+'I', cmds, pos+8)[0]))
        pos += length
    return {'cpu':cpu,'subtype':subtype & 0xFFFFFF,'min':max(minima) if minima else None,'platforms':platforms}

def slices(path):
    with path.open('rb') as f:
        magic = f.read(4)
        if magic not in THIN and magic not in FAT:
            return []
        size = path.stat().st_size
        if magic in THIN:
            t = thin(f, 0, size)
            return [t] if t else []
        endian, wide = FAT[magic]
        count_bytes = f.read(4)
        if len(count_bytes) != 4:
            return []
        count = struct.unpack(endian + 'I', count_bytes)[0]
        record = 32 if wide else 20
        if count < 1 or count > 64 or 8 + count * record > size:
            return [] # e.g. Java .class files share the FAT magic.
        table = f.read(count * record)
        ranges = []
        for i in range(count):
            offset = i * record
            if wide:
                _,_,off,sz,_,_ = struct.unpack_from(endian+'IIQQII', table, offset)
            else:
                _,_,off,sz,_ = struct.unpack_from(endian+'IIIII', table, offset)
            if off < 8 + count * record or off + sz > size:
                return []
            ranges.append((off,sz))
        return [v for off,sz in ranges if (v := thin(f,off,sz))]

def audit(app, target):
    bad, unknown, good = [], [], []
    all_mins = []
    for root,dirs,files in os.walk(app, followlinks=False):
        for name in files:
            p = Path(root) / name
            if p.is_symlink() or not p.is_file():
                continue
            rel = str(p.relative_to(app))
            if name == 'Info.plist' and p.parent.name == 'Contents' and p.parent.parent.suffix == '.app':
                try:
                    plist=plistlib.loads(p.read_bytes())
                    declared=plist.get('LSMinimumSystemVersion')
                    if declared:
                        v=parse_version(declared)
                        all_mins.append(v)
                        if v>target: bad.append({'path':rel,'reason':'bundle minimum','min':version_str(v)})
                except (ValueError,plistlib.InvalidFileException, OSError) as exc:
                    unknown.append({'path':rel,'reason':str(exc)})
            try:
                found = slices(p)
            except (ValueError, OSError, struct.error) as exc:
                unknown.append({'path':rel,'reason':str(exc)})
                continue
            if not found: continue
            arm = [s for s in found if s['cpu'] == ARM64 and s['subtype'] != 2]
            if not arm:
                bad.append({'path':rel,'reason':'no generic arm64 runtime slice'})
                continue
            if any(s['min'] is None for s in arm):
                unknown.append({'path':rel,'reason':'missing macOS deployment target'})
                continue
            m=max(s['min'] for s in arm)
            all_mins.append(m)
            good.append({'path':rel,'min':version_str(m)})
            if m > target: bad.append({'path':rel,'reason':'Mach-O minimum','min':version_str(m)})
    return {'target':version_str(target),'runtime_files':len(good),'maximum_minimum':version_str(max(all_mins)) if all_mins else None,'incompatible':bad,'unverified':unknown,'files':good}

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--app',type=Path,required=True)
    p.add_argument('--target',default='15.0')
    p.add_argument('--json',type=Path)
    a=p.parse_args()
    if not (a.app/'Contents/MacOS/Rondo').is_file(): p.error('not a Rondo app')
    r=audit(a.app,parse_version(a.target))
    if a.json: a.json.write_text(json.dumps(r,ensure_ascii=False,indent=2)+'\n')
    print(f"Audited {r['runtime_files']} arm64 runtime files; max minimum {r['maximum_minimum']}, target {r['target']}")
    for row in r['incompatible'] + r['unverified']:
        print(f"FAIL: {row['path']} ({row['reason']}{': '+row['min'] if 'min' in row else ''})", file=sys.stderr)
    return 0 if r['runtime_files'] and not r['incompatible'] and not r['unverified'] else 1

if __name__=='__main__': sys.exit(main())
