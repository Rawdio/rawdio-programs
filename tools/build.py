#!/usr/bin/env python3
"""Build the .rprog bundles and the catalog the install page reads.

    python3 tools/build.py          # build new versions into site/bundles/, write site/programs.json
    python3 tools/build.py --check  # CI: fail if a program changed without a version bump

A bundle is published once per version as site/bundles/<slug>-<version>.rprog and is never
rewritten: communities pin its SHA-256 when they install it, so changing the file behind a URL
would stop the program loading for them. Change a program -> bump "version" in its manifest.
"""

import argparse
import hashlib
import io
import json
import re
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROGRAMS = ROOT / "programs"
SITE = ROOT / "site"
BUNDLES = SITE / "bundles"

# Limits the Rawdio app enforces on a bundle (docs/programs.md, "Bundle Format").
MAX_COMPRESSED = 512 * 1024
MAX_UNCOMPRESSED = 2 * 1024 * 1024
MAX_FILES = 64

CAPABILITIES = {"media", "http", "audio", "storage", "room"}
# Files in a program folder that are not part of its bundle.
EXCLUDE = {"README.md", "lib/demo.lua"}
FIXED_TIME = (1980, 1, 1, 0, 0, 0)


def die(msg):
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(1)


def program_files(folder):
    files = []
    for p in sorted(folder.rglob("*")):
        rel = p.relative_to(folder).as_posix()
        if p.is_symlink():
            die(f"{folder.name}: {rel} is a symlink (bundles cannot hold links)")
        if not p.is_file() or rel in EXCLUDE or any(part.startswith(".") for part in rel.split("/")):
            continue
        files.append((rel, p.read_bytes()))
    return files


def check_manifest(slug, m, names):
    for key in ("schema", "id", "name", "version", "entry", "capabilities", "max_peers"):
        if key not in m:
            die(f"{slug}: manifest.json has no \"{key}\"")
    if m["schema"] != 1:
        die(f"{slug}: unknown manifest schema {m['schema']}")
    if not re.fullmatch(r"\d+\.\d+\.\d+", str(m["version"])):
        die(f"{slug}: version must look like 1.2.3, got {m['version']!r}")
    if m["entry"] not in names:
        die(f"{slug}: entry {m['entry']} is not in the folder")
    bad = set(m["capabilities"]) - CAPABILITIES
    if bad:
        die(f"{slug}: unknown capabilities {sorted(bad)}")


def make_zip(files):
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        for rel, data in files:
            info = zipfile.ZipInfo(rel, date_time=FIXED_TIME)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            z.writestr(info, data, compresslevel=9)
    return buf.getvalue()


def zip_contents(blob):
    with zipfile.ZipFile(io.BytesIO(blob)) as z:
        return {n: z.read(n) for n in z.namelist()}


def describe(folder):
    """First paragraph of the program's README.md (after its # title)."""
    readme = folder / "README.md"
    if not readme.exists():
        return ""
    paras = [p.strip() for p in readme.read_text().split("\n\n")]
    paras = [p for p in paras if p and not p.startswith("#")]
    return " ".join(paras[0].split()) if paras else ""


def load_categories():
    """programs/categories.json: the page's filters, in order, each listing program slugs."""
    path = PROGRAMS / "categories.json"
    if not path.exists():
        die("programs/categories.json is missing")
    cats = json.loads(path.read_text()).get("categories", [])
    seen = set()
    for c in cats:
        if not re.fullmatch(r"[a-z][a-z0-9-]*", str(c.get("id", ""))) or not c.get("name"):
            die(f"programs/categories.json: each category needs an id (a-z, 0-9, -) and a name: {c}")
        if c["id"] in seen:
            die(f"programs/categories.json: category {c['id']} is listed twice")
        seen.add(c["id"])
    return cats


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true", help="verify only; write nothing")
    args = ap.parse_args()

    BUNDLES.mkdir(parents=True, exist_ok=True)
    categories = load_categories()
    catalog = []
    stale = []
    ids = {}

    for folder in sorted(p for p in PROGRAMS.iterdir() if p.is_dir()):
        slug = folder.name
        files = program_files(folder)
        names = {rel for rel, _ in files}
        if "manifest.json" not in names:
            die(f"{slug}: no manifest.json")
        m = json.loads(dict(files)["manifest.json"])
        check_manifest(slug, m, names)
        if m["id"] in ids:
            die(f"{slug}: manifest id {m['id']} is also used by {ids[m['id']]}")
        ids[m["id"]] = slug

        if len(files) > MAX_FILES:
            die(f"{slug}: {len(files)} files (max {MAX_FILES})")
        raw = sum(len(d) for _, d in files)
        if raw > MAX_UNCOMPRESSED:
            die(f"{slug}: {raw} bytes uncompressed (max {MAX_UNCOMPRESSED})")

        out = BUNDLES / f"{slug}-{m['version']}.rprog"
        if out.exists():
            if zip_contents(out.read_bytes()) != dict(files):
                stale.append(f"{slug}: files changed but version is still {m['version']} "
                             f"(bump \"version\" in programs/{slug}/manifest.json)")
        elif args.check:
            stale.append(f"{slug}: {out.relative_to(ROOT)} is missing (run python3 tools/build.py)")
        else:
            blob = make_zip(files)
            if len(blob) > MAX_COMPRESSED:
                die(f"{slug}: bundle is {len(blob)} bytes (max {MAX_COMPRESSED})")
            out.write_bytes(blob)
            print(f"built {out.relative_to(ROOT)} ({len(blob)} bytes)")

        versions = []
        for b in BUNDLES.glob(f"{slug}-*.rprog"):
            v = b.name[len(slug) + 1:-len(".rprog")]
            if not re.fullmatch(r"\d+\.\d+\.\d+", v):
                continue
            versions.append({
                "version": v,
                "file": f"bundles/{b.name}",
                "sha256": hashlib.sha256(b.read_bytes()).hexdigest(),
                "size": b.stat().st_size,
            })
        versions.sort(key=lambda e: tuple(int(x) for x in e["version"].split(".")), reverse=True)

        catalog.append({
            "slug": slug,
            "id": m["id"],
            "name": m["name"],
            "author": m.get("author", ""),
            "description": describe(folder),
            "version": m["version"],
            "capabilities": m["capabilities"],
            "domains": m.get("domains", []),
            "allow_user_urls": bool(m.get("allow_user_urls", False)),
            "any_stream_host": bool(m.get("any_stream_host", False)),
            "max_peers": m["max_peers"],
            "source": f"programs/{slug}",
            "categories": [c["id"] for c in categories if slug in c["programs"]],
            "screenshot": f"shots/{slug}.webp" if (SITE / "shots" / f"{slug}.webp").exists() else "",
            "versions": versions,
        })

    slugs = {p["slug"] for p in catalog}
    for c in categories:
        for slug in c["programs"]:
            if slug not in slugs:
                die(f"programs/categories.json: {c['id']} lists {slug}, which is not in programs/")
    for p in catalog:
        if not p["categories"]:
            die(f"{p['slug']}: in no category (add it to programs/categories.json)")

    if stale:
        for s in stale:
            print(f"error: {s}", file=sys.stderr)
        sys.exit(1)

    cats = [{"id": c["id"], "name": c["name"]} for c in categories]
    text = json.dumps({"schema": 1, "categories": cats, "programs": catalog}, indent=2) + "\n"
    target = SITE / "programs.json"
    if args.check:
        if not target.exists() or target.read_text() != text:
            die("site/programs.json is out of date (run python3 tools/build.py)")
        print("ok: bundles and catalog are up to date")
    else:
        target.write_text(text)
        print(f"wrote {target.relative_to(ROOT)} ({len(catalog)} programs)")


if __name__ == "__main__":
    main()
