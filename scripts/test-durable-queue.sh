#!/bin/bash
# New, private fixture directory only; the user's live queue/watch settings are untouched.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${1:-$ROOT/.build/debug/Rondo}"
[[ -x "$BIN" ]] || { echo "Build Rondo or pass the Rondo executable" >&2; exit 2; }
[[ -x "$(dirname "$BIN")/rondo-blood-core" ]] || { echo "Build the Blood helper beside Rondo first" >&2; exit 2; }
FIXTURE="$(mktemp -d "${TMPDIR:-/tmp}/rondo-queue-test.XXXXXX")"
echo "Fixtures: $FIXTURE"
"$BIN" --queue-test "$FIXTURE/cases"
for point in plan rename; do
  set +e
  "$BIN" --queue-crash-test "$FIXTURE/crash-$point" "$point"
  status=$?
  set -e
  [[ "$status" -eq 42 ]] || { echo "Expected deliberate process exit 42, got $status" >&2; exit 1; }
  "$BIN" --queue-crash-test "$FIXTURE/crash-$point" resume
done
mkdir "$FIXTURE/runner"
printf 'name,city\nАнна,Курган\n' > "$FIXTURE/runner/один.csv"
printf 'name,city\nПётр,Москва\n' > "$FIXTURE/runner/два.csv"
printf 'do not overwrite' > "$FIXTURE/runner/один.json"
"$BIN" --queue-run-test "$FIXTURE/runner/journal" "$FIXTURE/runner/один.csv" "$FIXTURE/runner/два.csv"
python3 - "$FIXTURE/runner" <<'PY'
import sys,json,pathlib
p=pathlib.Path(sys.argv[1])
assert (p/"один.json").read_text()=="do not overwrite"
assert json.loads((p/"один (2).json").read_text())==[{"name":"Анна","city":"Курган"}]
assert json.loads((p/"два.json").read_text())==[{"name":"Пётр","city":"Москва"}]
j=json.loads((p/"journal/journal-v1.json").read_text())
assert [x["phase"] for x in j["jobs"]]==["succeeded","succeeded"]
assert len({x["batch"] for x in j["jobs"]})==1
print("PASS Runner→durable journal→exclusive publish, UTF-8 and preserved collision")
PY
mkdir "$FIXTURE/malformed"
printf 'name,city\n"unclosed,Kurgan\n' > "$FIXTURE/malformed/bad.csv"
printf 'name,city\nАнна,Курган\n' > "$FIXTURE/malformed/good.csv"
set +e
"$BIN" --queue-run-test "$FIXTURE/malformed/journal" "$FIXTURE/malformed/bad.csv" "$FIXTURE/malformed/good.csv"
status=$?
set -e
[[ "$status" -eq 1 ]] || { echo "Expected malformed input exit 1, got $status" >&2; exit 1; }
python3 - "$FIXTURE/malformed" <<'PY'
import os,sys,json
p=sys.argv[1]
assert not os.path.exists(p+"/bad.json")
assert json.load(open(p+"/good.json"))==[{"name":"Анна","city":"Курган"}]
j=json.load(open(p+"/journal/journal-v1.json"))
assert [x["phase"] for x in j["jobs"]]==["failed","succeeded"]
assert j["jobs"][0]["attempts"]==1
print("PASS actual malformed Blood input fails once; sibling succeeds")
PY
python3 - "$BIN" "$FIXTURE/watch" <<'PY'
import pathlib,subprocess,sys,time,json
bin=pathlib.Path(sys.argv[1]).resolve(); root=pathlib.Path(sys.argv[2]); root.mkdir()
(root/"old.csv").write_text("name,city\nOld,City\n")
p=subprocess.Popen([str(bin),"--watch-test",str(root),"json","9"],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
try:
    time.sleep(1.6)
    (root/"пачка.csv").write_text("name,city\n",encoding="utf-8")
    time.sleep(1.1)
    with (root/"пачка.csv").open("a",encoding="utf-8") as f: f.write("Анна,Курган\n")
    time.sleep(.8)
    assert not (root/"Done"/"пачка.json").exists(), "partial file published before settling"
    stdout,stderr=p.communicate(timeout=14)
    assert p.returncode==0,(stdout,stderr)
finally:
    if p.poll() is None: p.terminate();p.wait(timeout=5)
assert not (root/"Done"/"old.json").exists()
assert json.loads((root/"Done"/"пачка.json").read_text())==[{"name":"Анна","city":"Курган"}]
print("PASS watch settle: new file waited until write stopped; initial baseline untouched",flush=True)
(root/"пачка.csv").write_text("name,city\nПётр,Москва\n",encoding="utf-8")
(root/"offline.csv").write_text("name,city\nИрина,Тюмень\n",encoding="utf-8")
p=subprocess.run([str(bin),"--watch-test",str(root),"json","8"],capture_output=True,text=True,timeout=12)
assert p.returncode==0,(p.stdout,p.stderr)
assert json.loads((root/"Done"/"пачка (2).json").read_text())==[{"name":"Пётр","city":"Москва"}]
assert json.loads((root/"Done"/"offline.json").read_text())==[{"name":"Ирина","city":"Тюмень"}]
assert len(list((root/"Done").glob("*.json")))==3
ledger=json.loads((root/".rondo-test-queue"/"journal-v1.json").read_text())
assert len(ledger["jobs"])==3 and all(j["phase"]=="succeeded" for j in ledger["jobs"])
print("PASS watch restart: offline arrival, replacement, unique names, no output loop",flush=True)
PY
