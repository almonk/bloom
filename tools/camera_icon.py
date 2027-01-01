#!/usr/bin/env python3
"""Makes icons for the cameras in resources/cameras.json from the brief in docs/camera-icon/TEMPLATE.md.

  tools/camera_icon.py                 print the brief for every camera without an icon
  tools/camera_icon.py X-T50 "GR IV"   print it for these, icon or not
  tools/camera_icon.py --codex ...     hand it to Codex, which leaves the icons in build/camera-icons/out
  tools/camera_icon.py --take          check those icons and copy them into resources/icons
  tools/camera_icon.py --check         check the icons the app has
"""
import json, pathlib, shutil, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
ICONS, WORK = ROOT / "resources/icons", ROOT / "build/camera-icons"
CAMERAS = json.loads((ROOT / "resources/cameras.json").read_text())["cameras"]


def faults(png):
    """What is wrong with an icon, as far as a script can tell."""
    out = subprocess.run(["magick", png, "-alpha", "extract", "-format", "%w %h %@ %[fx:p{0,0}.r] %[fx:mean]", "info:"], capture_output=True, text=True)
    if out.returncode: return ["it isn't a picture"]
    w, h, box, corner, cover = out.stdout.split()
    bw, bh = (int(n) for n in box.split("+")[0].split("x"))
    return [why for bad, why in [
        ((w, h) != ("256", "256"), f"it is {w}x{h}, not 256x256"),
        (float(corner) > 0.02, "its corner isn't see-through"),
        (max(bw, bh) < 225, f"it fills only {max(bw, bh)} of 256 pixels"),
        (float(cover) < 0.15, "there is hardly anything in it"),
    ] if bad]


def main():
    args = sys.argv[1:]
    if args and args[0] in ("--check", "--take"):
        taking, bad = args[0] == "--take", 0
        for c in CAMERAS:
            png = (WORK / "out" if taking else ICONS) / (c["icon"] + ".png")
            if taking and not png.exists(): continue
            why = faults(png) if png.exists() else ["there is no such file"]
            bad += bool(why)
            print(f"{c['name']}: {', '.join(why) or 'good'}")
            if taking and not why: shutil.copy(png, ICONS / png.name)
        sys.exit(1 if bad else 0)
    codex = "--codex" in args
    names = [a for a in args if a != "--codex"]
    chosen = [c for c in CAMERAS if (c["name"] in names or c["model"] in names if names else not (ICONS / (c["icon"] + ".png")).exists())]
    if not chosen: sys.exit("No such camera in resources/cameras.json." if names else "Every camera has its icon.")
    brief = (ROOT / "docs/camera-icon/TEMPLATE.md").read_text().replace("{{ICONS}}", "\n".join(f"- `{c['icon']}.png`, the {c['name']}. {c['look']}" for c in chosen))
    if not codex: print(brief); return
    WORK.mkdir(parents=True, exist_ok=True)
    have = [str(ICONS / n) for n in ("import.png", "project.png", "photos.png", "table.png", "trash.png")] + [str(p) for p in sorted(ICONS.glob("cam-*.png"))]
    subprocess.run(["magick", *have, "-background", "#272727", "+append", "-alpha", "remove", str(WORK / "style.png")], check=True)
    subprocess.run(["codex", "exec", "-m", "gpt-6.3-astra", "-s", "workspace-write", "--skip-git-repo-check", "-C", str(WORK), "-i", str(WORK / "style.png"), "-"], input=brief, text=True, check=True)


main()
