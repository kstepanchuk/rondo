#!/usr/bin/env python3
"""Assemble a local-only, relocatable Rondo engine bundle from inspected inputs.

This never installs software into the host and never publishes an artifact.
Current Homebrew bottles may require a newer macOS than Rondo itself: the
manifest records the greatest Mach-O deployment target actually observed.
"""
import argparse
import struct
import hashlib
import json
import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path


FORMULAS = {"ffmpeg": ("ffmpeg", "ffprobe"), "pandoc": ("pandoc",),
            "sevenzip": ("7zz",), "webp": ("cwebp",)}
APP_SOURCES = {
    "libreoffice": {"name": "LibreOffice.app", "entry": "soffice", "version": "26.8.4",
        "url": "https://download.documentfoundation.org/libreoffice/stable/26.8.4/mac/aarch64/LibreOffice_26.8.4_MacOS_aarch64.dmg",
        "sha256": "1629464ee5531ffc20f22a9136ec0161931de99d79ca0013e5cab547117dcf5d",
        "source": "https://download.documentfoundation.org/libreoffice/src/26.8.4/",
        "license": "MPL-2.0 and third-party licenses; see included app notices"},
    "calibre": {"name": "calibre.app", "entry": "ebook-convert", "version": "9.21.0",
        "url": "https://download.calibre-ebook.com/9.21.0/calibre-9.21.0.dmg",
        "sha256": "43e5f3991a8800ad390463b479c3162334d1ccb895ae9276fe92d2f2b715c59e",
        "source": "https://github.com/kovidgoyal/calibre/tree/v9.21.0",
        "license": "GPL-3.0 and third-party licenses; see included app notices"},
}
SYSTEM_PREFIXES = ("/usr/lib/", "/System/Library/")


def run(*args, capture=True, **kwargs):
    return subprocess.run([str(a) for a in args], check=True, text=True,
                          stdout=subprocess.PIPE if capture else None, **kwargs).stdout


def sha(path):
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def version_tuple(v):
    parts = tuple(int(part) for part in v.split("."))
    return parts + (0,) * max(0, 3-len(parts))


def macho(path):
    return "Mach-O" in run("/usr/bin/file", "-b", path)


def minos(path):
    # Fat files print each architecture; this bundle is strictly arm64 anyway.
    try:
        out = run("/usr/bin/xcrun", "vtool", "-arch", "arm64", "-show-build", path, stderr=subprocess.DEVNULL)
    except subprocess.CalledProcessError:
        out = run("/usr/bin/otool", "-arch", "arm64", "-l", path)
    versions = re.findall(r"\bminos\s+(\d+(?:\.\d+)*)", out)
    if not versions:
        versions = re.findall(r"LC_VERSION_MIN_MACOSX\s+cmdsize\s+\d+\s+version\s+(\d+(?:\.\d+)*)", out)
    if not versions:
        raise ValueError(f"cannot determine deployment target: {path}")
    return max(versions, key=version_tuple)


def arm64_macho_minimum(path):
    """Read LC_BUILD_VERSION / LC_VERSION_MIN_MACOSX in ARM64 Mach-O slices."""
    with path.open("rb") as f:
        header = f.read(8)
        if len(header) < 8:
            return None
        offset = 0
        magic = header[:4]
        if magic in (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"):
            count = struct.unpack(">I", header[4:])[0]
            if count > 100:
                return None
            wide = magic == b"\xca\xfe\xba\xbf"
            entry_size = 32 if wide else 20
            for _ in range(count):
                entry = f.read(entry_size)
                cpu = struct.unpack_from(">I", entry)[0]
                if cpu == 0x0100000c:
                    offset = struct.unpack_from(">Q" if wide else ">I", entry, 8)[0]
                    break
            else:
                return None
        elif magic != b"\xcf\xfa\xed\xfe":
            return None
        f.seek(offset)
        header = f.read(32)
        if len(header) != 32:
            return None
        if struct.unpack_from("<I", header, 4)[0] != 0x0100000c:
            return None
        filetype, count, size = struct.unpack_from("<III", header, 12)
        # Object files and static archives aren't loaded at runtime.
        if filetype not in (2, 6, 8):
            return None
        if size > 100_000_000:
            raise ValueError(f"unreasonable load commands: {path}")
        cmds = f.read(size)
        pos = 0
        targets = []
        for _ in range(count):
            cmd, length = struct.unpack_from("<II", cmds, pos)
            if length < 8 or pos + length > len(cmds):
                raise ValueError(f"invalid Mach-O load commands: {path}")
            if cmd == 0x32 and length >= 24:
                platform, minimum = struct.unpack_from("<II", cmds, pos+8)
                if platform == 1: # macOS
                    targets.append(minimum)
            elif cmd == 0x24 and length >= 16:
                targets.append(struct.unpack_from("<I", cmds, pos+8)[0])
            pos += length
        if not targets:
            raise ValueError(f"ARM64 runtime has no macOS minimum version: {path}")
        value = max(targets)
        return f"{value >> 16}.{(value >> 8) & 255}.{value & 255}"


def links(path):
    return [line.strip().split(" (compatibility version", 1)[0]
            for line in run("/usr/bin/otool", "-L", path).splitlines()[1:] if line.strip()]


def rpaths(path):
    return re.findall(r"cmd LC_RPATH\s+cmdsize \d+\s+path (.*?) \(offset", run("/usr/bin/otool", "-l", path))


class Bundler:
    def __init__(self, base, provenance, cellar):
        self.base = base
        self.provenance = provenance
        self.cellar = cellar.resolve()
        self.copies = {}
        self.names = {}
        self.files = []
        self.formulas = {}
        self.min_version = "0.0"
        for name in ("bin", "lib", "apps"):
            (base / name).mkdir()
        (provenance / "licenses").mkdir()

    def add_minos(self, path):
        value = minos(path)
        self.min_version = max((value, self.min_version), key=version_tuple)
        return value

    def formula(self, actual):
        # Only allow input from the explicitly chosen Homebrew Cellar, never from
        # arbitrary local paths accidentally referenced by a binary.
        try:
            rel = actual.relative_to(self.cellar)
        except ValueError:
            raise ValueError(f"non-system dependency outside Cellar: {actual}")
        if len(rel.parts) < 3:
            raise ValueError(f"cannot determine formula provenance: {actual}")
        name, version = rel.parts[:2]
        key = f"{name}@{version}"
        if key in self.formulas:
            return key
        source = self.cellar / name / version
        dest = self.provenance / "licenses" / key
        dest.mkdir()
        receipt = source / "INSTALL_RECEIPT.json"
        bottle = source / "rondo-bottle.json"
        if not receipt.is_file() and not bottle.is_file():
            raise ValueError(f"missing Homebrew receipt or pinned bottle provenance: {source}")
        proof = receipt if receipt.is_file() else bottle
        shutil.copy2(proof, dest)
        rb = list((source / ".brew").glob("*.rb"))
        if len(rb) != 1:
            raise ValueError(f"missing formula recipe: {source}")
        shutil.copy2(rb[0], dest)
        if (source / "sbom.spdx.json").is_file():
            shutil.copy2(source / "sbom.spdx.json", dest)
        for item in source.iterdir():
            if re.match(r"(?i)^(copying|licen[cs]e|notice|copyright|authors|readme)", item.name):
                if item.is_file():
                    shutil.copy2(item, dest)
                elif item.is_dir():
                    shutil.copytree(item, dest / item.name, symlinks=True)
        # Formula/receipt and SBOM are provenance, not corresponding-source compliance.
        self.formulas[key] = {"name": name, "version": version,
                              "formula_recipe": str((dest / rb[0].name).relative_to(self.provenance)),
                              "recipe_sha256": sha(rb[0]), "provenance_file": proof.name, "provenance_sha256": sha(proof)}
        return key

    def resolve(self, ref, owner, exepath):
        choices = []
        if ref.startswith("@@HOMEBREW_CELLAR@@/"):
            choices.append(self.cellar / ref.split("/", 1)[1])
        elif ref.startswith("@@HOMEBREW_PREFIX@@/opt/"):
            name, relative = ref[len("@@HOMEBREW_PREFIX@@/opt/"):].split("/",1)
            versions = list((self.cellar / name).glob("*"))
            if len(versions) != 1:
                raise ValueError(f"expected exactly one pinned version for {name}")
            choices.append(versions[0] / relative)
        elif ref.startswith("@rpath/"):
            suffix = ref[len("@rpath/"):]
            for root in rpaths(owner) + (rpaths(exepath) if owner != exepath else []):
                if root.startswith("@loader_path/"):
                    root = str(owner.parent / root[len("@loader_path/"):])
                elif root.startswith("@executable_path/"):
                    root = str(exepath.parent / root[len("@executable_path/"):])
                choices.append(Path(root) / suffix)
        elif ref.startswith("@loader_path/"):
            choices.append(owner.parent / ref[len("@loader_path/"):])
        elif ref.startswith("@executable_path/"):
            choices.append(exepath.parent / ref[len("@executable_path/"):])
        elif ref.startswith("/"):
            choices.append(Path(ref))
        for p in choices:
            if p.is_file():
                return p.resolve()
        raise ValueError(f"unresolved dependency {ref} of {owner}")

    def copy_macho(self, source, exepath, name=None):
        source = source.resolve()
        if source in self.copies:
            return self.copies[source]
        if not macho(source):
            raise ValueError(f"not a Mach-O executable/library: {source}")
        if "arm64" not in run("/usr/bin/lipo", "-archs", source).split():
            raise ValueError(f"cannot include non-arm64 engine: {source}")
        formula = self.formula(source)
        dest = self.base / ("bin" if name else "lib") / (name or source.name)
        if dest in self.names and self.names[dest] != source:
            raise ValueError(f"library basename collision: {source} and {self.names[dest]}")
        self.names[dest] = source
        self.copies[source] = dest  # mark before recursion to support cycles
        shutil.copy2(source, dest)
        dest.chmod(0o755)
        version = self.add_minos(dest)
        # Libraries list their own install ID first. Preserve semantic identity,
        # while making every client reference relative to its own location.
        ident = None
        if not name:
            identity = run("/usr/bin/otool", "-D", source).splitlines()[1:]
            ident = identity[0].strip() if identity else None
        changes = []
        for ref in links(source):
            if ref == ident or ref.startswith(SYSTEM_PREFIXES):
                continue
            actual = self.resolve(ref, source, exepath)
            relocated = self.copy_macho(actual, exepath)
            relative = os.path.relpath(relocated, dest.parent)
            changes += ["-change", ref, "@loader_path/" + relative]
        if ident:
            changes += ["-id", "@loader_path/" + dest.name]
        for root in rpaths(source):
            changes += ["-delete_rpath", root]
        if changes:
            run("/usr/bin/install_name_tool", *changes, dest)
        self.files.append({"path": str(dest.relative_to(self.base)), "formula": formula,
                           "source_sha256": sha(source), "minimum_macos": version})
        return dest

    def cli(self, brew, pinned=False):
        for formula, names in FORMULAS.items():
            if pinned:
                versions = list((self.cellar / formula).glob("*"))
                if len(versions) != 1:
                    raise ValueError(f"expected exactly one pinned version for {formula}")
                root = versions[0]
            else:
                root = Path(run(brew, "--prefix", formula).strip()).resolve()
            for name in names:
                src = root / ("libexec" if formula == "sevenzip" and (root/"libexec"/name).is_file() else "bin") / name
                self.copy_macho(src, src.resolve(), name)
        for path in self.copies.values():
            run("/usr/bin/codesign", "--force", "--sign", "-", path, stderr=subprocess.DEVNULL)
        # Ensure link changes did not leave Homebrew paths or an unresolved rpath.
        for path in self.copies.values():
            for ref in links(path):
                if ref.startswith(SYSTEM_PREFIXES):
                    continue
                if not ref.startswith("@loader_path/"):
                    raise ValueError(f"nonportable link remains: {path}: {ref}")
                if not (path.parent / ref[len("@loader_path/"):]).is_file():
                    raise ValueError(f"missing relocated link: {path}: {ref}")
            run("/usr/bin/codesign", "--verify", "--strict", path)
        for item in self.files:
            item["bundled_sha256"] = sha(self.base / item["path"])

    def app(self, kind, dmg):
        info = APP_SOURCES[kind]
        if not dmg.is_file() or sha(dmg) != info["sha256"]:
            raise ValueError(f"{kind} DMG SHA256 does not match pinned upstream release")
        with tempfile.TemporaryDirectory(prefix="rondo-engine-mount-") as volume:
            run("/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-mountpoint", volume, dmg)
            try:
                source = Path(volume) / info["name"]
                dest = self.base / "apps" / info["name"]
                if not (source / "Contents/MacOS" / info["entry"]).is_file():
                    raise ValueError(f"expected engine entry not present in {kind} DMG")
                run("/usr/bin/codesign", "--verify", "--deep", "--strict", source)
                run("/usr/bin/ditto", source, dest)
            finally:
                run("/usr/bin/hdiutil", "detach", volume)
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", dest)
        # Bundle's Info.plist and the executable's Mach-O build version are the
        # vendor's minimum. Keep the whole signed application intact, including
        # its frameworks, plugins, notices and resources; no recipes are patched.
        import plistlib
        with (dest / "Contents/Info.plist").open("rb") as f:
            plist = plistlib.load(f)
        declared = str(plist.get("LSMinimumSystemVersion", "0.0"))
        entry = dest / "Contents/MacOS" / info["entry"]
        observed = self.add_minos(entry)
        audited = {}
        for file in dest.rglob("*"):
            if file.is_symlink() or not file.is_file():
                continue
            value = arm64_macho_minimum(file)
            if value:
                audited[str(file.relative_to(dest))] = value
        if not audited:
            raise ValueError(f"no ARM64 vendor runtime found: {dest}")
        observed = max([observed, *audited.values()], key=version_tuple)
        self.min_version = max((observed, self.min_version), key=version_tuple)
        self.min_version = max((declared, self.min_version), key=version_tuple)
        return {**info, "bundle": f"apps/{info['name']}", "minimum_macos": max((declared, observed), key=version_tuple),
                "entry_sha256": sha(entry), "audited_arm64_runtime_count": len(audited), "highest_runtime_targets": {p:v for p,v in audited.items() if version_tuple(v) == version_tuple(observed)}}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--app", type=Path, required=True)
    p.add_argument("--local-only", action="store_true", required=True,
                   help="Required: artifact is for private testing, not redistribution")
    p.add_argument("--brew", default="/opt/homebrew/bin/brew")
    p.add_argument("--cellar", type=Path, help="Use an isolated, pinned bottle Cellar instead of global Homebrew")
    p.add_argument("--max-macos", help="Reject if any bundled ARM64 runtime requires a newer macOS")
    p.add_argument("--libreoffice-dmg", type=Path)
    p.add_argument("--calibre-dmg", type=Path)
    p.add_argument("--allow-missing-apps", action="store_true", help="Explicit incomplete local dev bundle")
    args = p.parse_args()
    app = args.app.resolve()
    if not (app / "Contents/MacOS/Rondo").is_file():
        p.error("expected an existing Rondo.app build")
    if not args.allow_missing_apps and (not args.libreoffice_dmg or not args.calibre_dmg):
        p.error("both pinned DMGs are required unless --allow-missing-apps is explicitly set")
    parent = app / "Contents/Helpers"
    parent.mkdir(exist_ok=True)
    resources = app / "Contents/Resources"
    resources.mkdir(exist_ok=True)
    prov_dest = resources / "RondoEngineProvenance"
    dest = parent / "RondoEngines"
    if dest.exists() or dest.is_symlink() or prov_dest.exists() or prov_dest.is_symlink():
        p.error("engine bundle already exists; start with a clean app build")
    with tempfile.TemporaryDirectory(prefix=".engines-stage-", dir=parent) as tmp:
        stage = Path(tmp) / "RondoEngines"
        stage.mkdir()
        provenance = Path(tmp) / "RondoEngineProvenance"
        provenance.mkdir()
        b = Bundler(stage, provenance, args.cellar or Path(run(args.brew, "--cellar").strip()))
        b.cli(args.brew, pinned=bool(args.cellar))
        apps = {}
        missing = []
        for kind, dmg in [("libreoffice", args.libreoffice_dmg), ("calibre", args.calibre_dmg)]:
            if dmg:
                apps[kind] = b.app(kind, dmg.resolve())
            else:
                missing.append(kind)
        if args.max_macos and version_tuple(b.min_version) > version_tuple(args.max_macos):
            raise ValueError(f"bundle requires macOS {b.min_version}; maximum allowed is {args.max_macos}")
        manifest = {"schema": 1, "architecture": "arm64", "minimum_macos": b.min_version,
                    "redistribution": "LOCAL TEST ONLY — corresponding source and redistribution rights not yet audited",
                    "files": sorted(b.files, key=lambda x:x["path"]), "formulas": b.formulas,
                    "apps": apps, "missing": missing}
        (provenance / "manifest.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n")
        (provenance / "licenses/README.txt").write_text(
            "PRIVATE LOCAL TEST BUILD. Do not redistribute.\n"
            "The copied Homebrew recipes, receipts, SBOMs and available notices are provenance, not a complete corresponding source package. "
            "Before any public release supply the matching complete source, downstream build/patch scripts, required notices and relinking rights for all redistributed components. "
            "Vendor LibreOffice/calibre bundles are unmodified and retain their original notices; their corresponding source and third-party components still require independent review.\n"
            "Apple system frameworks, Microsoft Office and Keynote are not redistributed.\n")
        stage.rename(dest)
        try:
            provenance.rename(prov_dest)
        except BaseException:
            stage = Path(tmp) / "RondoEngines"
            dest.rename(stage)
            raise
    print(f"Bundled {len(b.files)} ARM64 CLI objects; macOS >= {b.min_version}; apps={list(apps)}; missing={missing}")


if __name__ == "__main__":
    main()
