#!/usr/bin/env python3
"""Collects the licences of everything built into the app, into app/Licences.txt.
Run again when Ghostty or the crates change; needs .deps and the cargo cache."""
import glob, json, os, re, subprocess

os.chdir(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
G = ".deps/ghostty/"
# In Ghostty, but not in the finished app (look with nm).
NOT = {"gtk4_layer_shell", "wayland_protocols", "wayland", "zig_wayland", "gobject", "plasma_wayland_protocols", "fontconfig", "libxml2",
       "harfbuzz", "gettext", "sentry", "breakpad", "zig_js", "pixels", "translate_c", "vaxis", "zf"}
NAME = re.compile(r"(?i)^(licen[cs]es?([-.].*)?|copying(\..*)?|ofl\.txt)$")


def texts(d):
    found = [d + "/" + f for f in sorted(os.listdir(d)) if NAME.match(f) and os.path.isfile(d + "/" + f)]
    return [open(f, errors="replace").read().strip() for f in found]


parts = [("Ghostty", texts(G))]
for f in [G + "build.zig.zon"] + sorted(glob.glob(G + "pkg/*/build.zig.zon")):
    for name, h in re.findall(r'\.@?"?([\w-]+)"?\s*=\s*\.\{[^{}]*?\.hash\s*=\s*"([^"]+)"', open(f).read()):
        if name in NOT: continue
        d = G + "zig-pkg/" + h
        t = texts(d) if os.path.isdir(d) else []
        # Two come without their text.
        kept = {"iterm2_themes": "themes", "bindings": "dear_bindings"}.get(name)
        if kept: t = [open(f"docs/licences/{kept}.txt").read().strip()]
        if not t:
            print("no licence text here:", name, d if os.path.isdir(d) else "(not fetched)")
        parts.append((name, t))
parts.append(("Fonts in Ghostty", [open(G + "src/font/res/" + f).read().strip() for f in ("README.md", "OFL.txt", "MIT.txt")]))
crates = json.loads(subprocess.run(["cargo", "metadata", "--format-version", "1", "--filter-platform", "aarch64-apple-darwin"], capture_output=True, check=True).stdout)["packages"]
for c in crates:
    # Procedural macros and their tools leave nothing of themselves in the program.
    if c["name"] == "gmux" or c["name"] in ("proc-macro2", "quote", "serde_derive", "syn", "unicode-ident"): continue
    t = texts(os.path.dirname(c["manifest_path"]))
    if not t: print("no licence text here:", c["name"])
    parts.append((f'{c["name"]} ({c["license"]})', t))

seen, out = {}, ["gmux is free software under the GNU Affero General Public License, version 3.\nIts source: https://github.com/souriscloud/gmux\n\nBuilt into it are:"]
for name, t in parts:
    if not t: continue
    line = "=" * 78
    body = []
    for x in t:
        body.append(f"(the same text as for {seen[x]})" if x in seen else x)
        seen.setdefault(x, name)
    out.append(f"{line}\n{name}\n{line}\n\n" + "\n\n".join(body))
open("app/Licences.txt", "w").write("\n\n".join(out) + "\n")
print(len(parts), "parts,", os.path.getsize("app/Licences.txt") // 1024, "KB")
