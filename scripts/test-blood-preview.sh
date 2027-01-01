#!/bin/bash
# Exercise actual Rondo CLI entry points in the separately bundled preview.
set -euo pipefail
APP="${1:?Usage: test-blood-preview.sh /path/to/Rondo Blood Preview.app}"
R="$APP/Contents/MacOS/Rondo"
CORE="$APP/Contents/MacOS/rondo-blood-core"
[ -x "$R" ] && [ -x "$CORE" ]
"$R" doctor | grep '✓ Blood core:'
"$R" --version | grep 'alpha'
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/in" "$T/out"
printf 'name;age;id;active\n"Анна; Иванова";31;001;TRUE\n' > "$T/in/team.csv"
printf '1\r\n00:00:01,000 --> 00:00:02,500\r\nПривет\r\nМир\r\n' > "$T/in/titles.srt"
printf '%s' '{"text":"true","arr":[1,null,"Привет"]}' > "$T/in/nested.json"
# Each Rondo command must reproduce the Blood executable's output exactly (not Swift fallback).
"$R" convert --to json --out "$T/out" "$T/in/team.csv"
"$CORE" csv-to-json "$T/in/team.csv" > "$T/csv-expected.json"
cmp "$T/out/team.json" "$T/csv-expected.json"
"$R" convert --to yaml --out "$T/out" "$T/in/team.csv"
"$CORE" csv-to-yaml "$T/in/team.csv" > "$T/csv-expected.yaml"
cmp "$T/out/team.yaml" "$T/csv-expected.yaml"
"$R" convert --to yaml --out "$T/out" "$T/in/nested.json"
"$CORE" json-to-yaml "$T/in/nested.json" > "$T/nested-expected.yaml"
cmp "$T/out/nested.yaml" "$T/nested-expected.yaml"
mkdir -p "$T/another"
"$R" convert --to json --out "$T/another" "$T/out/nested.yaml"
python3 - "$T/in/nested.json" "$T/another/nested.json" <<'PY'
import json,sys
assert json.load(open(sys.argv[1])) == json.load(open(sys.argv[2]))
PY
"$R" convert --to csv --out "$T/another" "$T/out/team.json"
"$CORE" json-to-csv "$T/out/team.json" > "$T/json-expected.csv"
cmp "$T/another/team.csv" "$T/json-expected.csv"
"$R" convert --to csv --out "$T/another" "$T/out/nested.yaml"
"$CORE" yaml-to-csv "$T/out/nested.yaml" > "$T/yaml-expected.csv"
cmp "$T/another/nested.csv" "$T/yaml-expected.csv"
"$R" convert --to vtt --out "$T/out" "$T/in/titles.srt"
"$CORE" srt-to-vtt "$T/in/titles.srt" > "$T/expected.vtt"
cmp "$T/out/titles.vtt" "$T/expected.vtt"
"$R" convert --to srt --out "$T/out" "$T/out/titles.vtt"
"$CORE" vtt-to-srt "$T/out/titles.vtt" > "$T/expected.srt"
cmp "$T/out/titles.srt" "$T/expected.srt"
# Source files remain untouched and no partial result is written if Blood errors out.
printf '%s' '{not json' > "$T/in/bad.json"
if "$R" convert --to csv --out "$T/out" "$T/in/bad.json"; then echo 'Invalid JSON accepted' >&2; exit 1; fi
[ ! -e "$T/out/bad.csv" ]
printf 'Blood preview: 8 conversions + invalid input passed\n'
