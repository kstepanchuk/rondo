#!/usr/bin/env python3
"""Verify local phone download and a fake Arena REST API; no actual Arena, LAN or UI."""
import argparse, http.client, http.server, json, os, re, selectors, shutil, subprocess, threading, time
from pathlib import Path
p=argparse.ArgumentParser(description=__doc__)
p.add_argument('--binary',type=Path,required=True)
p.add_argument('--fixture-root',type=Path,required=True)
a=p.parse_args()
root=a.fixture_root.resolve(); fixtures=root/'fixtures'
work=root/'loopback';work.mkdir(exist_ok=False)
env=os.environ.copy();home=work/'home';home.mkdir()
env.update(HOME=str(home),CFFIXED_USER_HOME=str(home),PATH='/usr/bin:/bin:/usr/sbin:/sbin')
binary=a.binary.resolve()
report=[]
def result(name,ok,note):
    report.append({'id':name,'status':'PASS' if ok else 'FAIL','note':note})
    print(report[-1],flush=True)
slides=work/'Deck';slides.mkdir()
for name in ['10.png','2.png','1.png']:shutil.copy2(fixtures/'photo.png',slides/name)
(slides/'ignore.txt').write_text('not a slide')
state={'decks':[{'id':1}], 'layers':[], 'columns':[], 'opened':[], 'name':None}
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self,*a): pass
    def answer(self,obj=None,code=200):
        b=json.dumps(obj or {}).encode()
        self.send_response(code);self.send_header('Content-Length',str(len(b)));self.end_headers();self.wfile.write(b)
    def do_GET(self): 
        if self.path=='/api/v1/composition': self.answer(state)
        else:self.answer(code=404)
    def do_POST(self):
        path=self.path
        body=self.rfile.read(int(self.headers.get('Content-Length','0')))
        if path.endswith('/decks/add'):state['decks'].append({'id':99})
        elif path.endswith('/decks/by-id/99/select'):state['selected']=99
        elif path.endswith('/layers/add'):state['layers'].append({})
        elif path.endswith('/columns/add'):state['columns'].append({})
        elif re.fullmatch(r'/api/v1/composition/layers/1/clips/\d+/open',path):state['opened'].append(body.decode())
        else:return self.answer(code=404)
        self.answer()
    def do_PUT(self):
        if self.path.endswith('/decks/by-id/99'):
            obj=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
            state['name']=obj['name']['value'];self.answer()
        else:self.answer(code=404)
server=http.server.ThreadingHTTPServer(('127.0.0.1',0),Handler)
threading.Thread(target=server.serve_forever,daemon=True).start()
try:
    r=subprocess.run([str(binary),'--qa-arena',str(slides),str(server.server_port)],env=env,capture_output=True,text=True,timeout=25)
    assert r.returncode==0,(r.stdout,r.stderr)
    assert state['selected']==99 and state['name']=='Deck' and len(state['layers'])==1 and len(state['columns'])==3,state
    assert [Path(x).name for x in state['opened']]==['1.png','2.png','10.png'],state
    result('arena-mock',True,'actual REST request ordering, deck naming, layers/columns, natural clip sorting')
except Exception as e:result('arena-mock',False,str(e))
finally: server.shutdown();server.server_close()
phone=work/'привет.txt';phone.write_text('Рондо fixture')
proc=subprocess.Popen([str(binary),'--qa-phone',str(phone)],env=env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,bufsize=1)
try:
    sel=selectors.DefaultSelector();sel.register(proc.stdout,selectors.EVENT_READ)
    deadline=time.monotonic()+10; url=None
    while time.monotonic()<deadline and proc.poll() is None:
        if sel.select(timeout=0.5):
            line=proc.stdout.readline().strip()
            if re.fullmatch(r'http://127\.0\.0\.1:\d+/[a-f0-9]{32}/',line):url=line;break
    assert url,'no private phone share URL'
    m=re.fullmatch(r'http://127\.0\.0\.1:(\d+)(/.*/)',url);port=int(m.group(1));prefix=m.group(2)
    def request(method,path):
        c=http.client.HTTPConnection('127.0.0.1',port,timeout=3);c.request(method,path);r=c.getresponse();data=r.read();status=r.status;heads=dict(r.getheaders());c.close();return status,data,heads
    assert request('GET','/wrong-token/')[0]==404
    assert request('POST',prefix)[0]==405
    st,data,headers=request('GET',prefix);assert st==200 and 'привет.txt' in data.decode()
    st,data,headers=request('GET',prefix+'0');assert st==200 and data==phone.read_bytes()
    assert request('GET',prefix+'99')[0]==404
    result('phone-loopback',True,'token validation, download hash/bytes, missing item and method refusal')
except Exception as e:result('phone-loopback',False,str(e))
finally:
    if proc.poll() is None:proc.terminate()
    try:proc.wait(timeout=3)
    except subprocess.TimeoutExpired:proc.kill();proc.wait()
(root/'loopback-report.json').write_text(json.dumps(report,indent=2,ensure_ascii=False)+'\n')
raise SystemExit(any(r['status']=='FAIL' for r in report))
