#!/usr/bin/env python3
"""Run new safety regressions on an actual Rondo binary; never touch user files."""
import argparse, concurrent.futures, os, subprocess, tempfile, zipfile, warnings, selectors, socket, time, urllib.parse, http.client
from pathlib import Path
p = argparse.ArgumentParser(description=__doc__)
p.add_argument("--binary", type=Path, required=True)
a = p.parse_args()
binary = a.binary.resolve()
with tempfile.TemporaryDirectory(prefix="rondo-hardening-") as t:
    root = Path(t)
    home = root / "home"
    home.mkdir()
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home))
    def run(*args, expected=0, timeout=30):
        result = subprocess.run([str(binary), *map(str,args)], cwd=root, env=env, capture_output=True, text=True, timeout=timeout)
        assert (result.returncode == 0) == (expected == 0), (args,result.returncode,result.stdout,result.stderr)
        return result.stdout
    print(run("--qa-hardening", root/"core"), end="")
    source = root / "data.csv"
    source.write_text("name,value\nalpha,1\n")
    out = root/"shared"
    out.mkdir()
    sentinel = out/"data.json"
    sentinel.symlink_to(out/"missing.json")
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        list(pool.map(lambda _: run("convert","--to","json","--out",out,source), range(16)))
    assert sentinel.is_symlink() and not (out/"missing.json").exists()
    outputs = [f for f in out.glob("*.json") if not f.is_symlink()]
    assert len(outputs) == 16 and len({f.read_bytes() for f in outputs}) == 1
    assert not list(out.glob(".rondo-output-*"))
    assert source.read_text() == "name,value\nalpha,1\n"
    print("PASS 16 simultaneous converter processes preserve symlink and all independent results")
    cases = {
        "duplicate": ["same.txt","same.txt"],
        "case": ["Dir/a.txt","dir/b.txt"],
        "normalized": ["a/./b.txt","a/b.txt"],
        "file-parent": ["a","a/b.txt"],
        "traversal": ["../outside.txt"],
    }
    for name, members in cases.items():
        archive = root/(name+".zip")
        with warnings.catch_warnings():
            warnings.simplefilter("ignore")
            with zipfile.ZipFile(archive,"w") as z:
                for i, member in enumerate(members):
                    z.writestr(member,str(i))
        run("run","unpack","--out",out,archive, expected=1)
        assert not (out/name).exists() and not list(out.glob(".rondo-output-*"))
        print("PASS refused archive:",name)
    archive = root/"normal.zip"
    with zipfile.ZipFile(archive,"w") as z:
        z.writestr("folder/hello.txt","hello")
    run("run","unpack","--out",out,archive)
    assert (out/"normal/folder/hello.txt").read_text()=="hello"
    print("PASS normal archive extracted")
    workbook=root/"malicious.xlsx"
    with zipfile.ZipFile(workbook,"w") as z:
        z.writestr("../outside.txt","bad")
        z.writestr("xl/worksheets/sheet1.xml","<worksheet/>")
    run("convert","--to","csv","--out",out,workbook,expected=1)
    assert not (out/"malicious.csv").exists()
    print("PASS embedded XLSX archive traversal refused")

    # Keep process alive past share expiry to distinguish listener cleanup
    # from teardown of the whole application.
    phone = root/"phone.txt"
    phone.write_text("shared")
    proc = subprocess.Popen([str(binary),"--qa-phone",str(phone),"5"],env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,text=True,bufsize=1)
    try:
        selector = selectors.DefaultSelector()
        selector.register(proc.stdout,selectors.EVENT_READ)
        until = time.monotonic()+3
        url = None
        while time.monotonic()<until:
            if selector.select(timeout=0.2):
                line = proc.stdout.readline().strip()
                if line.startswith("http://127.0.0.1:"):
                    url = urllib.parse.urlsplit(line)
                    break
        assert url
        addr = ("127.0.0.1",url.port)
        with socket.create_connection(addr,timeout=2) as c:
            c.sendall(f"GET {url.path}0 HTTP/1.1\r\n".encode())
            time.sleep(0.1)
            c.sendall(b"Host: localhost\r\n\r\n")
            response = b""
            while chunk := c.recv(4096):
                response += chunk
            assert response.startswith(b"HTTP/1.1 200") and response.endswith(b"shared")
        replacement = root/"replacement"
        replacement.write_text("not shared")
        replacement.replace(phone)
        client = http.client.HTTPConnection(*addr,timeout=2)
        client.request("GET",url.path+"0")
        r=client.getresponse(); assert r.status==404
        r.read();client.close()
        with socket.create_connection(addr,timeout=2) as idle:
            idle.settimeout(8)
            try:
                closed=idle.recv(1)
            except ConnectionResetError:
                closed=b""
            assert closed==b"",closed
        assert proc.poll() is None
        try:
            sock=socket.create_connection(addr,timeout=1)
        except OSError:
            pass
        else:
            sock.close()
            raise AssertionError("listener still accepts after expiry")
        print("PASS phone fragmentation, changed file refusal, active socket and listener closed on expiry")
    finally:
        if proc.poll() is None: proc.terminate()
        try: proc.wait(timeout=3)
        except subprocess.TimeoutExpired: proc.kill();proc.wait()
