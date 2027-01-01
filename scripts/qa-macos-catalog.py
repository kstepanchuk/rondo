#!/usr/bin/env python3
"""Exercise all advertised non-interactive CLI/catalog operations on synthetic fixtures.
Does not read or change live user files, pasteboard, Finder, external apps or settings.
Reports each fixture/operation pair independently; doesn't equate menus with success.
"""
import argparse, hashlib, json, os, pathlib, re, shutil, subprocess, tempfile, time, zipfile
from pathlib import Path

def digest(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app',type=Path,required=True)
    parser.add_argument('--report-dir',type=Path,required=True)
    parser.add_argument('--reuse-fixtures',type=Path)
    parser.add_argument('--only',nargs='*',help='Only run named fixture kinds (skip batch/special)')
    args=parser.parse_args()
    root=args.report_dir.resolve()
    root.mkdir(parents=True,exist_ok=False)
    fixture=root/'fixtures'; fixture.mkdir()
    results=root/'cases'; results.mkdir()
    env=os.environ.copy()
    home=root/'home'; home.mkdir()
    env.update(HOME=str(home), CFFIXED_USER_HOME=str(home), PATH='/usr/bin:/bin:/usr/sbin:/sbin', CALIBRE_CONFIG_DIRECTORY=str(home/'calibre'))
    app=args.app.resolve()
    r=app/'Contents/MacOS/Rondo'
    e=app/'Contents/Helpers/RondoEngines/bin'
    f=e/'ffmpeg'; p=e/'ffprobe'; pandoc=e/'pandoc'; z=e/'7zz'
    lo=app/'Contents/Helpers/RondoEngines/apps/LibreOffice.app/Contents/MacOS/soffice'
    calibre=app/'Contents/Helpers/RondoEngines/apps/calibre.app/Contents/MacOS/ebook-convert'
    def cmd(*a,timeout=60,ok=True):
        result=subprocess.run([str(x) for x in a],env=env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=timeout)
        if ok and result.returncode:
            raise RuntimeError(f'{a[0]} rc={result.returncode}: {result.stdout[-3000:]}')
        return result
    def ff(*a): return cmd(f,'-nostdin','-v','error','-y',*a)
    if args.reuse_fixtures:
        for item in args.reuse_fixtures.iterdir():
            if item.is_dir(): shutil.copytree(item,fixture/item.name)
            elif item.is_file(): shutil.copy2(item,fixture/item.name)
    else:
        # Fixture generation is independent of the operation being tested.
        cmd('/usr/bin/swift',Path(__file__).with_name('qa-fixture-images.swift'),fixture)
        (fixture/'document.md').write_text('# RONDO QA\n\nПривет, Курган!\n\n- Один\n- Два\n')
        (fixture/'slides.md').write_text('# Slide 1\n\nFirst slide\n\n# Slide 2\n\nВторой слайд\n')
        (fixture/'team.csv').write_text('name,age\nАнна,31\nBob,42\n')
        (fixture/'team.json').write_text('[{"name":"Анна","age":31},{"name":"Bob","age":42}]')
        (fixture/'team.yaml').write_text('- name: Анна\n  age: 31\n- name: Bob\n  age: 42\n')
        (fixture/'legacy.txt').write_bytes('Привет, Курган!'.encode('cp1251'))
        (fixture/'captions.srt').write_text('1\n00:00:00,000 --> 00:00:02,000\nПривет, Курган\n')
        for ext in ('docx','html','epub'):
            cmd(pandoc,'--sandbox',fixture/'document.md','-o',fixture/f'document.{ext}')
        cmd(pandoc,'--sandbox',fixture/'slides.md','-o',fixture/'slides.pptx')
        cmd(r,'convert','--to','xlsx',fixture/'team.json','--out',fixture)
        cmd(lo,'--headless','--nologo','--nodefault','--nolockcheck','--norestore',f'-env:UserInstallation=file://{root}/lo','--convert-to','pdf','--outdir',fixture,fixture/'document.docx',timeout=120)
        cmd('/usr/bin/sips','-s','format','pdf',fixture/'photo.png','--out',fixture/'scan.pdf')
        cmd(calibre,fixture/'document.epub',fixture/'book.mobi',timeout=120)
        ff('-f','lavfi','-i','testsrc=size=320x240:rate=25','-f','lavfi','-i','sine=frequency=440:duration=2.5','-i',fixture/'captions.srt','-t','2.5','-c:v','libx264','-pix_fmt','yuv420p','-c:a','aac','-c:s','mov_text',fixture/'video.mp4')
        ff('-f','lavfi','-i','sine=frequency=440:duration=2.5','-ac','2','-af','adelay=500|500,apad=pad_dur=0.8','-c:a','pcm_s16le',fixture/'voice.wav')
        ff('-i',fixture/'voice.wav','-c:a','libmp3lame',fixture/'song.mp3')
        ff('-f','lavfi','-i','testsrc=size=320x240:rate=30','-t','1','-c:v','libx264','-pix_fmt','yuv420p','-f','h264',fixture/'camera.h264')
        ff('-f','lavfi','-i','testsrc=size=320x240:rate=24','-t','1','-c:v','libx265','-pix_fmt','yuv420p','-x265-params','log-level=error','-f','hevc',fixture/'camera.h265')
        ff('-f','lavfi','-i','testsrc2=size=160x96:rate=10','-t','0.6','-c:v','libx265','-pix_fmt','yuv420p10le','-x265-params','log-level=error:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:range=limited','-color_primaries','bt2020','-color_trc','smpte2084','-colorspace','bt2020nc','-color_range','tv',fixture/'hdr.mov')
        (fixture/'folder').mkdir(); shutil.copy2(fixture/'legacy.txt',fixture/'folder'/'note.txt')
        with zipfile.ZipFile(fixture/'sample.zip','w') as archive: archive.writestr('folder/note.txt','fixture content')
        cmd(z,'a',fixture/'sample.7z',fixture/'legacy.txt')
        (fixture/'svg.svg').write_text('<svg xmlns="http://www.w3.org/2000/svg" width="100" height="80"><rect width="100" height="80" fill="red"/></svg>')
    if not (fixture/'camera.dng').exists():
        cmd('/usr/bin/python3',Path(__file__).with_name('qa-fixture-dng.py'),fixture/'camera.dng')
    fixtures={
        'image':fixture/'photo.png','raw':fixture/'camera.dng','video':fixture/'video.mp4','audio':fixture/'voice.wav',
        'pdf':fixture/'document.pdf','document':fixture/'document.docx','markdown':fixture/'document.md',
        'spreadsheet':fixture/'team.xlsx','csv':fixture/'team.csv','presentation':fixture/'slides.pptx',
        'subtitle':fixture/'captions.srt','data':fixture/'team.json','yaml':fixture/'team.yaml',
        'text':fixture/'legacy.txt','ebook':fixture/'book.mobi','archive':fixture/'sample.zip',
        'folder':fixture/'folder','other':fixture/'unknown.foo'
    }
    fixtures['other'].write_text('Unrecognized type fixture')
    # No clipboard or real UI effects. Special operations have independently
    # tested cores/fixtures in the separate QA/test-media scripts.
    skipped={
        'path':'would modify user clipboard','sha':'would modify user clipboard',
        'ocr':'writes clipboard on success; direct OCR core QA separate',
        'qr':'writes clipboard; direct QR core QA separate','raw-info':'writes clipboard',
        'reveal':'opens user Finder','airdrop':'external sharing UI','share':'external sharing UI',
        'shelf':'floating window','move':'destination dialog','terminal':'opens Terminal',
        'meta':'metadata window','phone':'starts a LAN sharing service','stt':'requires Speech permission / on-device language',
        'arena-deck':'would modify live Resolume deck','icon-reset':'changes custom icon state; separate synthetic fixture',
        'hdr-sdr':'needs HDR fixture, covered below and by dedicated test',
        'img-bg':'needs a real foreground/person fixture; synthetic text image not sufficient',
        'to-live':'separate direct Live Photo fixture',
        'live-video':'requires actual Live/Motion Photo pair; no suitable fixture'
    }
    # Avoid pretending that converting a format to itself is a success.
    def validation(path):
        ext=path.suffix.lower()
        if path.is_dir():
            files=[x for x in path.rglob('*') if x.is_file()]
            if not files: raise RuntimeError('empty output directory')
            for x in files: validation(x)
            return
        if path.stat().st_size==0: raise RuntimeError(f'empty output {path.name}')
        if ext in ('.png','.jpg','.jpeg','.heic','.avif','.tiff','.gif','.webp','.ico','.icns'):
            cmd('/usr/bin/sips','-g','format',path)
        elif ext in ('.mp4','.mov','.webm','.mp3','.wav','.m4a','.flac','.ogg'):
            j=json.loads(cmd(p,'-v','error','-show_entries','stream=codec_name','-of','json',path).stdout)
            if not j.get('streams'): raise RuntimeError('no media streams')
        elif ext in ('.docx','.xlsx','.pptx','.epub','.zip','.odt'):
            with zipfile.ZipFile(path) as a:
                if a.testzip() is not None: raise RuntimeError('bad zip member')
                if ext in ('.docx','.xlsx','.pptx') and '[Content_Types].xml' not in a.namelist():
                    raise RuntimeError('missing OOXML content types')
        elif ext=='.7z': cmd(z,'t',path)
        elif ext=='.pdf':
            if not path.read_bytes().startswith(b'%PDF'): raise RuntimeError('bad PDF header')
            info=cmd(r,'info',path).stdout
            if not re.search(r'(?:Pages|Страниц):\s*[1-9]',info): raise RuntimeError('PDF page count absent')
        elif ext=='.json': json.loads(path.read_text())
        elif ext=='.srt':
            if '-->' not in path.read_text(): raise RuntimeError('no SRT timings')
        elif ext=='.vtt':
            if not path.read_text().lstrip().startswith('WEBVTT'): raise RuntimeError('invalid VTT')
    report=[]
    def record(case, category, op, status, note, stdout=''):
        row={'fixture':case,'category':category,'id':op,'status':status,'note':note}
        report.append(row)
        print(f'{status:7} {case:14} {category:12} {op:20} {note[:180]}',flush=True)
        (root/'report.json').write_text(json.dumps(report,indent=2,ensure_ascii=False)+'\n')
        if stdout: (results/f'{len(report):03d}-{case}-{op}.log').write_text(stdout)
    def copy_fixture(src,d):
        target=d/src.name
        if src.is_dir(): shutil.copytree(src,target)
        else: shutil.copy2(src,target)
        return target
    def execute(case,category,op,source_list):
        d=results/f'{len(report)+1:03d}-{case}-{op}'; d.mkdir()
        work=d/'input'; work.mkdir(); out=d/'out'; out.mkdir()
        files=[]
        for i,s in enumerate(source_list):
            par=work/str(i);par.mkdir()
            files.append(copy_fixture(s,par))
        originals={x:digest(x) for f in files for x in ([f] if f.is_file() else f.rglob('*')) if x.is_file()}
        before=set(work.rglob('*'))
        try:
            resp=cmd(r,'run',op,*files,'--out',out,timeout=150,ok=False)
            (d/'command.log').write_text(resp.stdout)
            if resp.returncode:
                raise RuntimeError(f'exit {resp.returncode}: {resp.stdout[-350:].strip()}')
            created=[x for x in out.iterdir()]
            created += [x for x in work.rglob('*') if x not in before and x.is_file()]
            if not created:
                # The only legal no-output result is already-UTF-8.
                if op=='utf8' and all(f.is_file() and f.read_bytes().decode('utf-8',errors='strict') is not None for f in files):
                    record(case,category,op,'PASS','already UTF-8 no-op',resp.stdout);return
                raise RuntimeError('no output produced')
            for x in created: validation(x)
            if op=='img-bg':
                cmd('/usr/bin/swift',Path(__file__).with_name('qa-alpha-check.swift'),created[0])
            if any(not x.is_file() or digest(x)!=h for x,h in originals.items()):
                raise RuntimeError('source content changed')
            record(case,category,op,'PASS',f'{len(created)} independently checked output(s)',resp.stdout)
        except Exception as exc:
            record(case,category,op,'FAIL',str(exc))
    for case,src in fixtures.items():
        if args.only and case not in args.only: continue
        listing=cmd(r,'list',src).stdout
        (root/f'catalog-{case}.txt').write_text(listing)
        category=''
        for line in listing.splitlines():
            if line.endswith(':') and not line.startswith(' '):
                category=line.rstrip(':')
            elif line.startswith('  '):
                op=line.strip().split()[0]
                if op in skipped: record(case,category,op,'SKIP',skipped[op]);continue
                if op=='d-json' and case=='data' or op=='d-yaml' and case=='yaml' or op=='d-csv' and case=='csv':
                    record(case,category,op,'SKIP','same-format conversion; refusal deliberate');continue
                # Don't interpret a binary container as a plain text fixture.
                if op=='utf8' and case in ('document','spreadsheet','presentation','ebook'):
                    record(case,category,op,'SKIP','binary fixture: text conversion is unsafe/irrelevant');continue
                execute(case,category,op,[src])
    for case,op,srcs in (
        ('merge-pdf','merge',[fixture/'document.pdf',fixture/'scan.pdf']),
        ('collage','collage',[fixture/'photo.png',fixture/'photo.png']),
        ('join-video','join',[fixture/'video.mp4',fixture/'video.mp4']),
        ('join-audio','join',[fixture/'voice.wav',fixture/'voice.wav']),
        ('picture-audio','picture-audio-video',[fixture/'photo.png',fixture/'voice.wav']),
        ('hdr','hdr-sdr',[fixture/'hdr.mov']),
        ('raw-h264','ff-mp4',[fixture/'camera.h264']),
        ('raw-h265','ff-mp4',[fixture/'camera.h265']),
        ('live-photo','to-live',[fixture/'video.mp4']),
        ('zip-mixed','zip-all',[fixture/'photo.png',fixture/'voice.wav']),
        ('archive-7z','unpack',[fixture/'sample.7z']),
        ('svg','img-PNG',[fixture/'svg.svg']),
        ('object-bg','img-bg',[fixture/'object.png']),
    ):
        if not args.only and all(x.exists() for x in srcs): execute(case,'batch/special',op,srcs)
    from collections import Counter
    print(dict(Counter(row['status'] for row in report)),flush=True)
    return 1 if any(row['status']=='FAIL' for row in report) else 0
if __name__=='__main__': raise SystemExit(main())
