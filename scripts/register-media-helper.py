#!/usr/bin/env python3
"""Add a verified private HAP/HDR helper to an existing portable preview app."""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

def run(*args):
    return subprocess.check_output([str(x) for x in args], text=True, stderr=subprocess.STDOUT)

def sha(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b''):
            h.update(chunk)
    return h.hexdigest()

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--helper', type=Path, required=True)
    parser.add_argument('--target', default='15.0')
    args = parser.parse_args()
    helper = args.helper.resolve(strict=True)
    notices = Path(str(helper) + '.provenance')
    if not helper.is_file() or not notices.is_dir() or notices.is_symlink():
        parser.error('expected signed helper and adjacent .provenance directory')
    for f in notices.rglob('*'):
        if f.is_symlink() or not (f.is_file() or f.is_dir()):
            parser.error(f'unsupported provenance item: {f}')
    proofs = (notices / 'SHA256SUMS.txt').read_text().splitlines()
    expected = [line.split()[0] for line in proofs if line.split() and
                Path(line.split(maxsplit=1)[-1].strip()).name == helper.name]
    digest = sha(helper)
    if expected != [digest]:
        parser.error('helper SHA256 does not match provenance')
    required = ('README.txt', 'COPYING.GPLv2', 'LICENSE.md', 'build-media-helper.sh',
                'x264/rondo-bottle.json', 'snappy/rondo-bottle.json',
                'zimg/rondo-bottle.json', 'pkgconf/rondo-bottle.json')
    if not all((notices / f).is_file() for f in required):
        parser.error('incomplete helper provenance/licenses')
    # Reuse the standalone static Mach-O audit parser.
    spec = importlib.util.spec_from_file_location('rondo_compat', Path(__file__).with_name('audit-macos-compat.py'))
    compat = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(compat)
    slices = compat.slices(helper)
    if len(slices) != 1 or slices[0]['cpu'] != compat.ARM64 or slices[0]['subtype'] == 2 or slices[0]['min'] is None:
        parser.error('helper must be a generic arm64 macOS executable')
    minimum = slices[0]['min']
    if minimum > compat.parse_version(args.target):
        parser.error(f'helper requires macOS {compat.version_str(minimum)}')
    for line in run('/usr/bin/otool','-L',helper).splitlines()[1:]:
        link = line.strip().split(' (compatibility version', 1)[0]
        if not link.startswith(('/usr/lib/', '/System/Library/')):
            parser.error(f'non-system linked library: {link}')
    run('/usr/bin/codesign','--verify','--strict',helper)
    encoders = run(helper,'-hide_banner','-encoders')
    filters = run(helper,'-hide_banner','-filters')
    if not all(re.search(r'\s'+name+r'\s', encoders) for name in ('hap','libx264')) or not all(
        re.search(r'\s'+name+r'\s', filters) for name in ('zscale','tonemap')):
        parser.error('missing required HAP/HDR capabilities')
    root = args.app / 'Contents/Helpers/RondoEngines'
    prov = args.app / 'Contents/Resources/RondoEngineProvenance'
    manifest = prov / 'manifest.json'
    m = json.loads(manifest.read_text())
    if m['architecture'] != 'arm64' or m['missing']:
        parser.error('requires complete arm64 portable engine bundle')
    dest = root / 'bin/ffmpeg-media'
    dest_notices = prov / 'media-helper'
    if dest.exists() or dest_notices.exists() or any(item['path'] == 'bin/ffmpeg-media' for item in m['files']):
        parser.error('helper already registered; use a clean portable bundle')
    m['minimum_macos'] = compat.version_str(max(minimum, compat.parse_version(m['minimum_macos'])))
    if compat.parse_version(m['minimum_macos']) > compat.parse_version(args.target):
        parser.error('portable bundle minimum exceeds requested target')
    m['files'].append({'path':'bin/ffmpeg-media','formula':'local-media-helper@8.0.1',
                       'minimum_macos':compat.version_str(minimum),'source_sha256':digest,'bundled_sha256':digest})
    m['files'].sort(key=lambda row: row['path'])
    m['media_helper'] = {'path':'bin/ffmpeg-media','provenance':'media-helper',
                         'sha256':digest,'capabilities':['hap','hap_alpha','hap_q','zscale','tonemap'],
                         'license':'GPL-2.0-or-later; local only; complete corresponding source not audited'}
    with tempfile.TemporaryDirectory(prefix='.media-helper-stage-', dir=prov) as tmp:
        stage = Path(tmp)
        shutil.copy2(helper, stage/'ffmpeg-media')
        shutil.copytree(notices, stage/'media-helper')
        (stage/'manifest.json').write_text(json.dumps(m,indent=2,ensure_ascii=False)+'\n')
        if sha(stage/'ffmpeg-media') != digest:
            parser.error('copied helper SHA mismatch')
        run('/usr/bin/codesign','--verify','--strict',stage/'ffmpeg-media')
        try:
            (stage/'ffmpeg-media').rename(dest)
            (stage/'media-helper').rename(dest_notices)
            (stage/'manifest.json').replace(manifest)
        except BaseException:
            if dest.exists(): dest.unlink()
            if dest_notices.exists(): shutil.rmtree(dest_notices)
            raise
    print(f'Registered optional media helper (ARM64 >= {compat.version_str(minimum)}, SHA256 {digest})')

if __name__ == '__main__':
    main()
