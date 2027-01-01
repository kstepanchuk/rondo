"""Independent golden fixtures for the compiled rondo-blood-core CLI.

Run: python tests_cli.py /absolute/path/to/rondo-blood-core[.exe]
All files are synthetic; no installed app, preferences or tools are touched.
"""
import decimal
import json
import pathlib
import subprocess
import sys
import tempfile

engine = pathlib.Path(sys.argv[1]).resolve(strict=True)
passed = 0


def load(data):
    return json.loads(data, parse_float=decimal.Decimal)


with tempfile.TemporaryDirectory(prefix="rondo-core-regression-") as directory:
    root = pathlib.Path(directory)

    def convert(command, filename, data, expected=None, *, reject=False):
        global passed
        path = root / filename
        if isinstance(data, str):
            data = data.encode("utf-8")
        path.write_bytes(data)
        proc = subprocess.run(
            [str(engine), command, str(path)],
            capture_output=True,
            timeout=15,
        )
        assert path.read_bytes() == data, (filename, "source modified")
        if reject:
            assert proc.returncode != 0 and not proc.stdout, (
                filename, proc.returncode, proc.stdout, proc.stderr
            )
        else:
            assert proc.returncode == 0, (filename, proc.returncode, proc.stderr)
            if isinstance(expected, (dict, list)):
                assert load(proc.stdout) == expected, (filename, proc.stdout)
            elif expected is not None:
                assert proc.stdout.decode("utf-8") == expected, (filename, proc.stdout)
        passed += 1
        print("PASS", command, ascii(filename))
        return proc.stdout

    convert("csv-to-json", "quoted.csv", '"last,first,other";age\n"Doe,Jane,Smith";20\n',
            [{"last,first,other": "Doe,Jane,Smith", "age": 20}])
    convert("csv-to-json", "table.TSV", 'a\t"b,c,d"\n1\t2\n', [{"a": 1, "b,c,d": 2}])
    convert("csv-to-json", "unicode 😀.csv",
            b"\xef\xbb\xbf" + 'Имя,телефон\r\n"Ёжик 🧑‍💻",001\r\n'.encode(),
            [{"Имя": "Ёжик 🧑‍💻", "телефон": "001"}])
    convert("csv-to-json", "newlines.csv", 'a,b\r\n,"x\r\ny"\r\n,\r\n',
            [{"a": "", "b": "x\r\ny"}, {"a": "", "b": ""}])
    convert("csv-to-json", "empty.csv", "", [])
    for name, data in {
        "duplicate.csv": "a,a\n1,2\n",
        "ragged.csv": "a\n1,2\n",
        "missing.csv": "a,b\n1\n",
        "empty-header.csv": "a,\n1,2\n",
        "bad-quote.csv": 'a,b\n"unclosed,1\n',
        "bare-quote.csv": 'a,b\nabc"d,1\n',
        "ambiguous.csv": "a,b;c\n1,2;3\n",
        "ambiguous-unequal.csv": "a,b;c,d\nx,y;z,w\n",
        "invalid-utf8.csv": b"name\nhello\xff\xfe\n",
    }.items():
        convert("csv-to-json", name, data, reject=True)

    convert("json-to-csv", "bom.json", b'\xef\xbb\xbf{"a":1}', "a\n1\n")
    convert("json-to-csv", "numeric.json",
            '[{"n":123456789012345678901234567890,"d":0.12345678901234567890123456789}]',
            "d,n\n0.12345678901234567890123456789,123456789012345678901234567890\n")
    for name, data in {
        "mixed.json": '[1,{"a":"b"},null,["x"]]',
        "duplicate.json": '{"x":1,"x":2}',
        "nested-duplicate.json": '{"a":{"x":1,"\\u0078":2}}',
        "surrogate.json": '{"x":"\\uD800"}',
        "empty.json": "",
    }.items():
        convert("json-to-csv", name, data, reject=True)

    original = '{"id":9007199254740993,"large":123456789012345678901234567890,"decimal":0.12345678901234567890123456789}'
    as_yaml = convert("json-to-yaml", "precise.json", original)
    convert("yaml-to-json", "precise.yaml", as_yaml, load(original))
    convert("yaml-to-json", "tags.yaml", 'x: !!str 123\nz: !!int "456"\nb: !!bool "true"\n',
            {"x": "123", "z": 456, "b": True})
    convert("yaml-to-json", "yaml-numeric.yaml", "a: +1.25\nb: .5\nc: 2.\nd: +123456789012345678901234567890\ne: 0xylophone\n",
            {"a": decimal.Decimal("1.25"), "b": decimal.Decimal("0.5"), "c": 2, "d": 123456789012345678901234567890, "e": "0xylophone"})
    convert("yaml-to-json", "bom.yaml", b"\xef\xbb\xbfx: 1", {"x": 1})
    convert("yaml-to-json", "alias.yaml", "x: &anchor [1, 2]\ny: *anchor\n", reject=True)
    convert("yaml-to-json", "nonfinite.yaml", "x: .inf\n", reject=True)
    convert("yaml-to-json", "badtag.yaml", 'x: !!int "3.4"', reject=True)
    convert("yaml-to-json", "customtag.yaml", "x: !unknown 123", reject=True)
    convert("yaml-to-json", "badkey.yaml", "1: one\n", reject=True)
    convert("yaml-to-json", "duplicate.yaml", "x: 1\nx: 2\n", reject=True)
    convert("yaml-to-json", "multi.yaml", "x: 1\n---\nx: 2\n", reject=True)
    convert("json-to-yaml", "duplicate2.json", '{"x":1,"x":2}', reject=True)

    # Real SRT and WebVTT independent expected output (not compared to another core invocation).
    convert("srt-to-vtt", "spaced.srt",
            "1\n00:00:00,000 --> 00:00:01,000\nline one\n \n2\n00:00:01,000 --> 00:00:02,000\nline two\n",
            "WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nline one\n\n00:00:01.000 --> 00:00:02.000\nline two\n\n")
    convert("vtt-to-srt", "metadata.vtt",
            "WEBVTT\n\nNOTE something\n00:00.000 --> 00:01.000\nnot a cue\n\nSTYLE\n::cue {color:red}\n\nREGION\nid:fred\n\nreal-id\n00:01.000 --> 00:02.000\nActual\n",
            "1\n00:00:01,000 --> 00:00:02,000\nActual\n\n")
    convert("srt-to-vtt", "bom.srt", b"\xef\xbb\xbf1\r00:00:00,000 --> 00:00:01,000\rLine\r",
            "WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nLine\n\n")
    for name, data in {
        "invalid.srt": "not a subtitle\n",
        "badtime.srt": "1\nxx --> yy\nOops\n",
        "backward.srt": "1\n00:00:02,000 --> 00:00:01,000\nOops\n",
        "badminute.srt": "1\n00:65:00,000 --> 00:66:00,000\nOops\n",
        "missingsep.srt": "1\n00:00:01,000 --> 00:00:02,000\nA\n2\n00:00:02,000 --> 00:00:03,000\nB\n",
    }.items():
        convert("srt-to-vtt", name, data, reject=True)
    convert("vtt-to-srt", "noheader.vtt", "00:00.000 --> 00:01.000\nText\n", reject=True)

print(f"{passed} independent golden/negative CLI fixtures passed.")