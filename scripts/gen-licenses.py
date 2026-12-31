#!/usr/bin/env python3
"""Writes ui/third-party-licenses.txt: the licences of the code fxmp ships.

Run it after Cargo.lock or a vendored library changes. The apps show the file
from About. Covers the dependencies of all apps (macOS, both for Windows, Android, web).
"""
import collections
import json
import pathlib
import re
import subprocess

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "ui" / "third-party-licenses.txt"
BUILDS = [
    ("fxmp-apple", "aarch64-apple-darwin"),
    ("fxmp-apple", "x86_64-apple-darwin"),
    ("fxmp", "x86_64-pc-windows-msvc"),
    ("fxmp-desktop", "x86_64-pc-windows-msvc"),
    ("fxmp-apple", "aarch64-linux-android"),
    ("fxmp-apple", "armv7-linux-androideabi"),
    ("fxmp-web", "x86_64-unknown-linux-gnu"),
]
LICENCE_FILE = re.compile(r"(licen[cs]e|copying|notice|unlicense)", re.I)


def cargo(*args):
    return subprocess.run(["cargo", *args], cwd=ROOT, check=True, capture_output=True, text=True).stdout


def texts(folder):
    files = [f for f in sorted(folder.iterdir()) if f.is_file() and LICENCE_FILE.match(f.name)]
    return ["\n".join(f.read_text("utf-8", "replace").split("\n")).strip().replace("\r", "") for f in files]


packages = {(p["name"], p["version"]): p
            for p in json.loads(cargo("metadata", "--format-version", "1", "--locked"))["packages"]}
used = set()
for package, target in BUILDS:
    tree = cargo("tree", "--locked", "-p", package, "--target", target, "-e", "normal", "--prefix", "none", "-f", "{p}")
    for line in tree.splitlines():
        name, version = line.split()[:2]
        used.add((name, version.lstrip("v")))

own = {"fxmp", "fxmp-web", "fxmp-core", "fxmp-app", "fxmp-apple", "fxmp-desktop"}
by_text = collections.OrderedDict()  # licence text -> names
same = {}  # a text without its line breaks -> the text as first found
missing = collections.defaultdict(list)  # licence id -> packages that ship no text
for key in sorted(used):
    package = packages[key]
    if package["name"] in own:
        continue
    label = f"{key[0]} {key[1]} ({package['license'] or 'see the text'})"
    found = texts(pathlib.Path(package["manifest_path"]).parent)
    for text in found:
        by_text.setdefault(same.setdefault(" ".join(text.split()), text), []).append(label)
    if not found:
        authors = ", ".join(re.sub(r"\s*<.*?>", "", a) for a in package["authors"] if a) or f"the {key[0]} authors"
        missing[package["license"]].append(f"{label}, copyright {authors}")

butterchurn = ROOT / "ui" / "vendor" / "butterchurn"
by_text.setdefault((butterchurn / "LICENSE.butterchurn").read_text().strip(), []).append("butterchurn (MIT; the web view app for Windows)")
by_text.setdefault((butterchurn / "LICENSE.butterchurn-presets").read_text().strip(), []).append("butterchurn-presets (MIT; the web view app for Windows)")


def standard(start, needed):
    """A standard text among the found ones, for the packages that ship none."""
    for text in by_text:
        if text.lstrip().startswith(start) and needed in text:
            return text
    raise SystemExit(f"no text found for {start}")


mpl = standard("Mozilla Public License", "Exhibit A")
apache = next(t for t in by_text if "Apache License" in t[:200] and "END OF TERMS AND CONDITIONS" in t)
mit = """Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE."""
for licence, names in sorted(missing.items()):
    ids = re.split(r"\s*(?:OR|/)\s*", licence)
    if "MIT" in ids:
        text = mit
    elif licence == "MPL-2.0":
        text = mpl
    elif "Apache-2.0" in ids:
        text = apache
    elif licence == "BSL-1.0":
        text = standard("Boost Software License", "Version 1.0")
    elif "LicenseRef-Slint-Royalty-free-2.0" in ids:
        slint = next(p for (name, _), p in packages.items() if name == "slint")
        folder = pathlib.Path(slint["manifest_path"]).parent / "LICENSES"
        text = (folder / "LicenseRef-Slint-Royalty-free-2.0.md").read_text("utf-8").strip()
    elif names[0].startswith("alloc-stdlib "):
        # Same authors and licence as its sibling, which ships the text.
        text = next(t for t, n in by_text.items() if any(x.startswith("alloc-no-stdlib ") for x in n))
    else:
        raise SystemExit(f"{licence}: no text for {names}; add it here")
    by_text.setdefault(text, []).extend(names)
by_text[apache] += ["AndroidX with Jetpack Compose, Kotlin libraries and JNA (Apache-2.0; Android)",
                    "Swift runtime libraries (Apache-2.0 with the Runtime Library Exception; macOS)"]

line = "=" * 78
parts = ["fxmp contains the software listed here, each under its own licence.\n"
         "The source of every Rust package is at https://crates.io/crates/<name>;\n"
         "fxmp's changed copies of smb and smb-transport are in its repository under vendor/."]
for text, names in sorted(by_text.items(), key=lambda item: item[1][0].lower()):
    parts.append(line + "\n" + "\n".join(sorted(set(names), key=str.lower)) + "\n" + line + "\n\n" + text)
OUT.write_text("\n\n".join(parts) + "\n", "utf-8")
print(f"{OUT.relative_to(ROOT)}: {len(used)} packages, {len(by_text)} texts, {OUT.stat().st_size // 1024} KB")
