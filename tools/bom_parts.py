#!/usr/bin/env python3
"""Keep the bill of materials true to what this repository uses.

    tools/bom_parts.py check              fail if tools/bom-parts.json is out of date
    tools/bom_parts.py current            fail if the BOM in compliance/ was made from an older list
    tools/bom_parts.py refresh            read changed GitHub Actions again (network)
    tools/bom_parts.py syft REAL ARGS...  run syft, then add the parts to its output

syft finds the GitHub Actions but not their licenses or contents, and it does
not know Zig packages, the fonts or the icons. The parts list holds those.
"""
import hashlib
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LIST = ROOT / "tools" / "bom-parts.json"
USES = re.compile(r"^\s*(?:-\s+)?uses:\s+([^@\s]+)@([0-9a-f]{40})\s+#\s*(\S+)", re.M)
LICENSES = {
    "MIT": "permission is hereby granted, free of charge",
    "Apache-2.0": "apache license version 2.0",
}


def digest(files):
    """SHA-384 over path, NUL, content, NUL for each file, sorted by path."""
    h = hashlib.sha384()
    for path, data in sorted(files):
        h.update(path.encode() + b"\0" + data + b"\0")
    return h.hexdigest()


def tree(folder):
    return [(p.relative_to(folder).as_posix(), p.read_bytes()) for p in folder.rglob("*") if p.is_file()]


def license_of(text):
    flat = " ".join(text.lower().split())
    found = [name for name, words in LICENSES.items() if words in flat]
    if len(found) != 1:
        sys.exit(f"cannot tell the license from its text, found {found}")
    return found[0]


def upstream(url, commit):
    """Every file at a commit. git refuses content that does not match the commit."""
    with tempfile.TemporaryDirectory() as tmp:
        def git(*args):
            return subprocess.run(["git", "-C", tmp, *args], check=True, capture_output=True).stdout
        git("init", "-q")
        git("-c", "fetch.fsckObjects=true", "fetch", "-q", "--depth=1", url, commit)
        names = git("ls-tree", "-r", "-z", "--name-only", commit).decode().split("\0")[:-1]
        return [(n, git("cat-file", "blob", f"{commit}:{n}")) for n in names]


def used_actions():
    found = {}
    for path in sorted((ROOT / ".github" / "workflows").iterdir()):
        for name, commit, version in USES.findall(path.read_text()):
            if found.setdefault(name, (commit, version)) != (commit, version):
                sys.exit(f"{name} is pinned to two different commits")
    return found


def load():
    return json.loads(LIST.read_text())


def check():
    parts, errors = load(), []
    listed = {n: (a["commit"], a["version"]) for n, a in parts["actions"].items()}
    used = used_actions()
    for name in sorted(listed.keys() | used.keys()):
        if listed.get(name) != used.get(name):
            errors.append(f"{name}: workflows use {used.get(name)}, the list has {listed.get(name)}")
    for part in parts["parts"]:
        for file, text in part.get("pinned_in", {}).items():
            if text not in (ROOT / file).read_text():
                errors.append(f"{part['name']}: {file} no longer contains {text}")
        for file, want in part.get("unchanged", {}).items():
            if hashlib.sha384((ROOT / file).read_bytes()).hexdigest() != want:
                errors.append(f"{part['name']}: {file} has changed, so check where it now comes from")
        if "folder" in part and digest(tree(ROOT / part["folder"])) != part["hash"]["content"]:
            errors.append(f"{part['name']}: {part['folder']} has changed")
    pins = " ".join(json.dumps(p) for p in parts["parts"])
    for file in ("build.zig.zon", "ci/tools.zig"):
        for pin in re.findall(r'\.hash = "([^"]+)"|x86_64: Download = \{[^}]*?\.sha256 = "([0-9a-f]{64})"|@sha256:([0-9a-f]{64})', (ROOT / file).read_text()):
            if "".join(pin) not in pins:
                errors.append(f"{file} pins {''.join(pin)}, which is not in the list")
    if errors:
        sys.exit("tools/bom-parts.json is out of date:\n  " + "\n  ".join(errors))
    print(f"parts list matches: {len(listed)} actions, {len(parts['parts'])} other parts")


def current():
    made, parts = ROOT / "compliance" / "sbom" / "shieldcn-zig.cdx.json", load()
    if not made.is_file():
        sys.exit("there is no BOM yet. Run scripts/generate_sbom_oscal.sh")
    have = {(c["name"], c["version"], h["content"]) for c in json.loads(made.read_text())["components"] for h in c["hashes"]}
    want = {(n, a["version"], a["sha384"]) for n, a in parts["actions"].items()}
    want |= {(p["name"], p["version"], p["hash"]["content"]) for p in parts["parts"]}
    if missing := sorted(name for name, _, _ in want - have):
        sys.exit(f"the BOM is older than the parts list: {', '.join(missing)}. Run scripts/generate_sbom_oscal.sh")


def refresh():
    parts, old = load(), load()["actions"]
    parts["actions"] = {}
    for name, (commit, version) in sorted(used_actions().items()):
        entry = old.get(name)
        if not entry or entry["commit"] != commit:
            files = upstream(f"https://github.com/{name}", commit)
            text = next(d for n, d in files if re.fullmatch(r"LICENSE(\.\w+)?", n))
            entry = {"commit": commit, "license": license_of(text.decode()), "sha384": digest(files)}
        parts["actions"][name] = {**entry, "version": version}
    LIST.write_text(json.dumps(parts, indent=2) + "\n")


def describe(comp, license_id, alg, content, hash_of, url):
    comp["licenses"] = [{"license": {"id": license_id} if license_id else {"name": "NOASSERTION"}}]
    comp["hashes"] = [{"alg": alg, "content": content}]
    comp["externalReferences"] = [{"type": "vcs", "url": url}]
    comp.setdefault("properties", []).append({"name": "shieldcn:hash-of", "value": hash_of})


def enrich(bom):
    parts = load()
    for comp in bom["components"]:
        name = comp["name"]
        if action := parts["actions"].get(name):
            describe(comp, action["license"], "SHA-384", action["sha384"],
                     f"source files at commit {action['commit']}, see tools/bom_parts.py",
                     f"https://github.com/{name}")
            comp["supplier"] = {"name": name.split("/")[0]}
        elif name.startswith("./.github/workflows/"):
            describe(comp, license_of((ROOT / "LICENSE").read_text()), "SHA-384",
                     hashlib.sha384((ROOT / name).read_bytes()).hexdigest(), "the workflow file", parts["source"])
    for part in parts["parts"]:
        comp = {"type": part["type"], "bom-ref": part["purl"], "name": part["name"], "version": part["version"],
                "purl": part["purl"], "description": part["description"], "scope": part["scope"],
                "supplier": {"name": part["supplier"]}}
        describe(comp, part["license"], part["hash"]["alg"], part["hash"]["content"], part["hash"]["of"], part["url"])
        bom["components"].append(comp)
    bom["metadata"]["tools"]["components"].append(
        {"type": "application", "name": "tools/bom_parts.py", "description": "Adds the parts in tools/bom-parts.json"})


def syft(real, args):
    done = subprocess.run([real, *args])
    out = [a.split("=", 1)[1] for a in args if a.startswith("cyclonedx-json@1.7=")]
    if done.returncode or not out:
        sys.exit(done.returncode)
    path = Path(out[0])
    bom = json.loads(path.read_text())
    enrich(bom)
    path.write_text(json.dumps(bom))


if __name__ == "__main__":
    args = sys.argv[1:]
    if args == ["check"]:
        check()
    elif args == ["current"]:
        current()
    elif args == ["refresh"]:
        refresh()
    elif args[:1] == ["syft"] and len(args) > 1:
        syft(args[1], args[2:])
    else:
        sys.exit(__doc__)
