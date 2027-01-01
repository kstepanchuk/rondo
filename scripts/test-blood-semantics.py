#!/usr/bin/env python3
"""Independent expected-value fixtures against shipped core and platform entry point."""
import argparse
import csv
import io
import json
from pathlib import Path
import subprocess
import tempfile


def core(binary, op, source, success=True):
    result = subprocess.run([str(binary), op, str(source)], capture_output=True, timeout=60)
    if success:
        if result.returncode:
            raise AssertionError(f"{op} failed: {result.stderr.decode('utf-8', 'replace')}")
        return result.stdout.decode("utf-8", "strict")
    assert result.returncode != 0, f"{op} accepted invalid input"
    assert not result.stdout.strip(), f"{op} emitted partial output for invalid input"


def write(path, text):
    path.write_text(text, encoding="utf-8", newline="")
    return path


def rows(text):
    return list(csv.DictReader(io.StringIO(text)))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--core", type=Path, required=True)
    parser.add_argument("--rondo", type=Path)
    parser.add_argument("--platform", choices=("macos", "windows"))
    args = parser.parse_args()
    helper = args.core.resolve()
    with tempfile.TemporaryDirectory(prefix="rondo-semantic-") as tmp:
        base = Path(tmp)
        # Expected values are independent of Blood serialization, not obtained
        # by running the same core a second time.
        csv_expected = [{"name": "Иван; Пётр", "age": 31, "id": "001", "active": True}]
        csv_file = write(base / "команда.csv", 'name;age;id;active\n"Иван; Пётр";31;001;TRUE\n')
        assert json.loads(core(helper, "csv-to-json", csv_file)) == csv_expected
        print("PASS CSV -> JSON independent typed/string values")

        emitted_yaml = core(helper, "csv-to-yaml", csv_file)
        assert any(line.strip() == 'id: "001"' for line in emitted_yaml.splitlines())
        yaml_generated = write(base / "generated.yaml", emitted_yaml)
        assert json.loads(core(helper, "yaml-to-json", yaml_generated)) == csv_expected
        # A separate syntax fixture prevents testing just the emitter/parser pair.
        yaml_source = write(base / "independent.yaml", '- name: "Иван; Пётр"\n  age: 31\n  id: "001"\n  active: true\n')
        assert json.loads(core(helper, "yaml-to-json", yaml_source)) == csv_expected
        print("PASS CSV -> YAML and independent YAML -> JSON")

        j = write(base / "data.json", json.dumps(csv_expected, ensure_ascii=False))
        csv_rows = rows(core(helper, "json-to-csv", j))
        assert csv_rows == [{"name": "Иван; Пётр", "age": "31", "id": "001", "active": "true"}]
        assert rows(core(helper, "yaml-to-csv", yaml_source)) == csv_rows
        print("PASS JSON/YAML -> CSV explicit values")

        nested_expected = {"text": "true", "arr": [1, None, "строка"], "nested": {"flag": False}}
        nested = write(base / "nested.json", json.dumps(nested_expected, ensure_ascii=False))
        nested_out = core(helper, "json-to-yaml", nested)
        assert any(line.strip() == 'text: "true"' for line in nested_out.splitlines())
        assert any(line.strip() == "flag: false" for line in nested_out.splitlines())
        assert json.loads(core(helper, "yaml-to-json", write(base / "nested.yaml", nested_out))) == nested_expected
        print("PASS JSON -> YAML explicit quotes and nested values")

        srt = write(base / "sub.srt", "1\r\n00:00:01,000 --> 00:00:02,500\r\nПривет\r\n\r\n")
        vtt_text = core(helper, "srt-to-vtt", srt).replace("\r\n", "\n")
        assert vtt_text.startswith("WEBVTT")
        assert "00:00:01.000 --> 00:00:02.500\nПривет" in vtt_text
        srt_text = core(helper, "vtt-to-srt", write(base / "sub.vtt", "WEBVTT\n\n00:00:01.000 --> 00:00:02.500\nПривет\n\n")).replace("\r\n", "\n")
        assert srt_text.startswith("1\n00:00:01,000 --> 00:00:02,500\nПривет")
        print("PASS both subtitle directions, exact timestamp/text expectations")

        core(helper, "json-to-csv", write(base / "bad.json", "{not valid}"), success=False)
        core(helper, "csv-to-json", write(base / "bad.csv", 'name,city\n"unclosed,Kurgan\n'), success=False)
        print("PASS corrupt CSV/JSON rejected without partial output")

        if args.rondo:
            if not args.platform:
                parser.error("--platform required with --rondo")
            exe = args.rondo.resolve()
            fixture = write(base / "wrapper.csv", 'name;age;id;active\n"Иван; Пётр";31;001;TRUE\n')
            original = fixture.read_bytes()
            if args.platform == "macos":
                out = base / "out"
                out.mkdir()
                command = [str(exe), "convert", "--to", "json", "--out", str(out), str(fixture)]
                result_file = out / "wrapper.json"
            else:
                command = [str(exe), "--queue-app-test", str(base / "journal"), "csv-to-json", str(fixture)]
                result_file = base / "wrapper.json"
            subprocess.run(command, check=True, timeout=90)
            assert json.loads(result_file.read_text(encoding="utf-8")) == csv_expected
            assert fixture.read_bytes() == original
            print(f"PASS {args.platform} actual application wrapper produces independent expected JSON")


if __name__ == "__main__":
    main()