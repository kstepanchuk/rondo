#!/usr/bin/env python3
"""Fetch immutable, hash-checked Homebrew arm64 Sequoia bottles into an isolated Cellar."""
import argparse
import concurrent.futures
import hashlib
import json
from pathlib import Path
import re
import tarfile
import urllib.request

REVISION = "43ace6e0e4dcc93fb62aeb28ad40ef991950067b"
OVERRIDES = {"libvpx": "30e8b07eb9becf25653cf858b95b81a8fa1820fc"} # FFmpeg bottle links libvpx.12

def fetch(url, headers={}):
    return urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=120)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cellar", type=Path, required=True)
    parser.add_argument("formula", nargs="*", default=["ffmpeg", "pandoc", "sevenzip", "webp", "dav1d", "lame", "libvpx", "openssl@3", "opus", "sdl2", "svt-av1", "x264", "x265", "gmp", "giflib", "jpeg-turbo", "libpng", "libtiff", "xz", "zstd", "lz4", "libdeflate"])
    args = parser.parse_args()
    if not hasattr(tarfile, "data_filter"):
        parser.error("Python >= 3.12 required for safe tar extraction")
    cellar = args.cellar.resolve()
    cellar.mkdir(parents=True, exist_ok=True)
    def bottle(name):
        if not re.fullmatch(r"[a-z0-9][a-z0-9@.+-]*", name):
            raise ValueError(f"invalid formula name: {name}")
        revision = OVERRIDES.get(name, REVISION)
        root = "https://raw.githubusercontent.com/Homebrew/homebrew-core/" + revision
        filename = ("lib" if name.startswith("lib") else name[0]) + "/" + name + ".rb"
        recipe = fetch(f"{root}/Formula/{filename}").read().decode()
        match = re.search(r'arm64_sequoia:\s*"([a-f0-9]{64})"', recipe)
        if not match:
            raise RuntimeError(f"No Sequoia bottle pinned for {name}")
        digest = match.group(1)
        existing = list((cellar/name).glob("*/rondo-bottle.json"))
        if len(existing) == 1 and json.loads(existing[0].read_text()).get("bottle_sha256") == digest:
            print(f"{name}: already extracted pinned bottle", flush=True)
            return
        if (cellar/name).exists():
            raise RuntimeError(f"isolated Cellar already has unexpected {name}; use a fresh --cellar")
        registry_name = name.replace("@", "/")
        # Formula@version OCI repository names use name/version, e.g. openssl/3.
        token = json.load(fetch(f"https://ghcr.io/token?service=ghcr.io&scope=repository:homebrew/core/{registry_name}:pull"))["token"]
        with fetch(f"https://ghcr.io/v2/homebrew/core/{registry_name}/blobs/sha256:{digest}",
                   {"Authorization":"Bearer " + token}) as response:
            archive = cellar / (name + ".tar.gz")
            with archive.open("wb") as target:
                h = hashlib.sha256()
                while chunk := response.read(1024*1024):
                    target.write(chunk); h.update(chunk)
            if h.hexdigest() != digest:
                raise RuntimeError(f"Bottle hash mismatch: {name}")
        try:
            with tarfile.open(archive) as tf:
                tf.extractall(cellar, filter="data")
        finally:
            archive.unlink(missing_ok=True)
        versions = [v for v in (cellar/name).iterdir() if v.is_dir()]
        if len(versions) != 1:
            raise RuntimeError(f"Expected one isolated keg for {name}")
        keg = versions[0]
        (keg/"rondo-bottle.json").write_text(json.dumps({"core_revision": revision, "formula_url": f"{root}/Formula/{filename}", "bottle_sha256": digest, "bottle_tag":"arm64_sequoia"}, indent=2))
        print(f"{name} {keg.name}: {digest}", flush=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=5) as pool:
        list(pool.map(bottle,dict.fromkeys(args.formula)))
if __name__ == "__main__":
    main()
