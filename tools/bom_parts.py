#!/usr/bin/env python3
"""Keep the bill of materials true to what this repository uses.

    tools/bom_parts.py check              fail if tools/bom-parts.json is out of date
    tools/bom_parts.py current            fail if the BOM in compliance/ was made from an older list
    tools/bom_parts.py refresh            check action tags and read changed actions (network)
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
BUILD_FILES = [".github", "ci", "Dockerfile", "apko.yaml", "build.zig.zon", "dagger.json", "melange.yaml"]
ANY_USES = re.compile(r"""\buses["']?\s*:\s*(.*)""")
PINNED_USES = re.compile(r"([^@\s\"']+)@([0-9a-f]{40})\s+#\s*(v\S+)\s*")
PIN = re.compile(r'\b(?:[0-9a-f]{64}|[0-9a-f]{40})\b|(?<=\.hash = ")[^"]+')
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


def build_files():
    for name in BUILD_FILES:
        path = ROOT / name
        yield from sorted(p for p in path.rglob("*") if p.is_file()) if path.is_dir() else [path]


def used_actions():
    """Each action with its commit and version. One that is not pinned is an error, not a skip."""
    found = {}
    for path in build_files():
        if path.suffix not in (".yml", ".yaml") or ".github" not in path.parts:
            continue
        for value in ANY_USES.findall(path.read_text()):
            if value.startswith("./"):
                continue
            pinned = PINNED_USES.fullmatch(value)
            if not pinned:
                sys.exit(f"{path.name}: not pinned to a commit with a version comment: {value}")
            name, *pin = pinned.groups()
            if found.setdefault(name, pin) != pin:
                sys.exit(f"{name} is pinned in two different ways")
    return found


def load():
    return json.loads(LIST.read_text())


def check():
    parts, errors = load(), []
    listed = {n: [a["commit"], a["version"]] for n, a in parts["actions"].items()}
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
        for notice in part.get("notices", []):
            if notice not in (ROOT / "ci" / "compile.zig").read_text() or not (ROOT / notice).is_file():
                errors.append(f"{part['name']}: {notice} is not shipped with the server")
            elif "folder" in part and (ROOT / notice).read_bytes() != (ROOT / part["folder"] / "LICENSE").read_bytes():
                errors.append(f"{part['name']}: {notice} is not the license text of the vendored copy")
        if part["scope"] == "required" and not part.get("notices"):
            errors.append(f"{part['name']}: ships in the server without its license text")
        pins_content = part["hash"]["content"] in part.get("pinned_in", {}).values()
        if part["scope"] == "required" and not (pins_content or "folder" in part or "unchanged" in part):
            errors.append(f"{part['name']}: ships in the server, but nothing ties the list to its content")
    known = LIST.read_text()
    for path in build_files():
        for pin in sorted(set(PIN.findall(path.read_text()))):
            if pin not in known:
                errors.append(f"{path.relative_to(ROOT)} pins {pin}, which is not in the list")
    if errors:
        sys.exit("tools/bom-parts.json is out of date:\n  " + "\n  ".join(errors))
    print(f"parts list matches: {len(listed)} actions, {len(parts['parts'])} other parts")


def save(parts):
    """One line for each action and part, so that a change is one line in a diff."""
    actions = ",\n".join(f"  {json.dumps(name)}: {json.dumps(a)}" for name, a in parts["actions"].items())
    others = ",\n".join(f"  {json.dumps(p)}" for p in parts["parts"])
    LIST.write_text(f'{{"source": {json.dumps(parts["source"])},\n"actions": {{\n{actions}\n}},\n"parts": [\n{others}\n]}}\n')


def current():
    made, parts = ROOT / "compliance" / "sbom" / "shieldcn-zig.cdx.json", load()
    if not made.is_file():
        sys.exit("there is no BOM yet. Run scripts/generate_sbom_oscal.sh")
    have = {(c["name"], c["version"], h["content"]) for c in json.loads(made.read_text())["components"] for h in c["hashes"]}
    want = {(n, a["version"], a["sha384"]) for n, a in parts["actions"].items()}
    want |= {(p["name"], p["version"], p["hash"]["content"]) for p in parts["parts"]}
    if missing := sorted(name for name, _, _ in want - have):
        sys.exit(f"the BOM is older than the parts list: {', '.join(missing)}. Run scripts/generate_sbom_oscal.sh")


def tagged(url, version, commit):
    refs = subprocess.run(["git", "ls-remote", url, f"refs/tags/{version}", f"refs/tags/{version}^{{}}"],
                          check=True, capture_output=True, text=True).stdout.split()
    return bool(refs) and refs[-2] == commit  # An annotated tag lists its commit last.


def refresh():
    parts, old = load(), load()["actions"]
    parts["actions"] = {}
    for name, (commit, version) in sorted(used_actions().items()):
        if not tagged(f"https://github.com/{name}", version, commit):
            sys.exit(f"{name}: {version} is not the tag of {commit}")
        entry = old.get(name)
        if not entry or entry["commit"] != commit:
            files = upstream(f"https://github.com/{name}", commit)
            text = next(d for n, d in files if re.fullmatch(r"LICENSE(\.\w+)?", n))
            entry = {"commit": commit, "license": license_of(text.decode()), "sha384": digest(files)}
        parts["actions"][name] = {**entry, "version": version}
    save(parts)


def describe(comp, license_id, alg, content, hash_of, url):
    comp["licenses"] = [{"license": {"id": license_id} if license_id else {"name": "NOASSERTION"}}]
    comp["hashes"] = [{"alg": alg, "content": content}]
    comp["externalReferences"] = [{"type": "vcs", "url": url}]
    comp.setdefault("properties", []).append({"name": "shieldcn:hash-of", "value": hash_of})


def enrich(bom):
    parts = load()
    for comp in bom["components"]:
        name = comp["name"]
        if comp.get("purl", "").startswith("pkg:github/"):
            action = parts["actions"].get(name)
            if not action or action["version"] != comp["version"]:
                sys.exit(f"syft found {name} {comp.get('version')}, which is not in the list")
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
