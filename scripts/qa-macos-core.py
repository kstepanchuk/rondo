#!/usr/bin/env python3
"""Exercise private/offscreen QA entrypoints with prepared synthetic fixtures."""
import argparse,hashlib,json,os,subprocess,stat,zipfile
from pathlib import Path
p=argparse.ArgumentParser(description=__doc__)
p.add_argument('--binary',type=Path,required=True)
p.add_argument('--fixture-root',type=Path,required=True)
a=p.parse_args()
root=a.fixture_root.resolve(); fixture=root/'fixtures'
assert (fixture/'photo.png').is_file()
assert (fixture/'camera.dng').is_file()
env=os.environ.copy()
home=root/'core-home';home.mkdir(exist_ok=True)
env.update(HOME=str(home),CFFIXED_USER_HOME=str(home),PATH='/usr/bin:/bin:/usr/sbin:/sbin')
binary=a.binary.resolve()
report=[]
def test(id, args, check=lambda result:None, expected=0, timeout=60):
    try:
        r=subprocess.run([str(binary),*map(str,args)],env=env,capture_output=True,text=True,timeout=timeout)
        (root/f'core-{id}.log').write_text(r.stdout+'\n'+r.stderr)
        assert r.returncode==expected,(r.returncode,r.stdout[-500:],r.stderr[-500:])
        check(r)
        status='PASS';note='verified'
    except Exception as e:
        status='FAIL';note=str(e)
    print(status,id,note,flush=True)
    report.append({'id':id,'status':status,'note':note})
    (root/'core-report.json').write_text(json.dumps(report,indent=2,ensure_ascii=False)+'\n')
def catalog(r):
    j=json.loads(r.stdout)
    assert any(o['interactive'] for o in j)
    (root/'full-catalog.json').write_text(json.dumps(j,indent=2,ensure_ascii=False)+'\n')
test('catalog',['--qa-catalog'],catalog)
for op in ['ocr-image','ocr-pdf','qr-image','qr-pdf','sha','raw-info','crop','edit','mosaic','v-edit','a-edit','preset','pdf-pages','tags','icon','move','metadata','live-video','wheel']:
    def verify(r):
        assert 'PASS '+op in r.stdout
        if op=='sha': assert hashlib.sha256((fixture/'photo.png').read_bytes()).hexdigest() in r.stdout
    test(op,['--qa-core',op,root],verify,timeout=80 if op.startswith('ocr') else 40)
bad=root/'binary-encoding-refusal';bad.mkdir(exist_ok=True)
test('utf8-binary-refusal',['run','utf8',fixture/'document.docx','--out',bad],
     lambda r: (not list(bad.iterdir())) or (_ for _ in ()).throw(AssertionError('unexpected binary output')),expected=1)
fake=fixture/'binary.txt';fake.write_bytes((fixture/'document.docx').read_bytes())
test('utf8-signature-refusal',['run','utf8',fake,'--out',bad],lambda r: (not list(bad.iterdir())) or (_ for _ in ()).throw(AssertionError('unexpected binary output')),expected=1)
archives=root/'unsafe-archives';archives.mkdir(exist_ok=True)
outside=archives/'escape';outside.mkdir(exist_ok=True)
archiveout=archives/'out';archiveout.mkdir(exist_ok=True)
with zipfile.ZipFile(archives/'traversal.zip','w') as archive:
    archive.writestr('../escaped.txt','unsafe')
    archive.writestr(str(outside/'absolute.txt'),'unsafe')
with zipfile.ZipFile(archives/'links.zip','w') as archive:
    info=zipfile.ZipInfo('link');info.create_system=3;info.external_attr=(stat.S_IFLNK|0o777)<<16
    archive.writestr(info,str(outside))
    archive.writestr('link/through.txt','unsafe')
def clean_archive(r):
    assert not list(outside.iterdir()), 'archive escaped staging directory'
    assert not list(archiveout.iterdir()), 'failed archive published partial output or link'
for filename in ('traversal.zip','links.zip'):
    test('archive-reject-'+filename,['run','unpack',archives/filename,'--out',archiveout],clean_archive,expected=1)
print(f"{sum(r['status']=='PASS' for r in report)} passed, {sum(r['status']=='FAIL' for r in report)} failed",flush=True)
raise SystemExit(any(r['status']=='FAIL' for r in report))
