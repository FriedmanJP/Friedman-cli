#!/usr/bin/env python3
"""Compile minimal light-theme TikZ + Lucida PNG assets for Friedman-cli.

Compiles standalone LaTeX/TikZ sources in ``packaging/msix/tikz/*.tex`` with
``lualatex`` (using Bigelow & Holmes Lucida OpenType fonts), supersamples via
Ghostscript (``gs``), and Lanczos-resamples to exact 8-bit RGBA PNG targets:

  - banner.png                                        (1760x600, landing banner)
  - packaging/msix/Assets/Square44x44Logo.png         (44x44, transparent outer margin)
  - packaging/msix/Assets/StoreLogo.png               (50x50, transparent outer margin)
  - packaging/msix/Assets/Square150x150Logo.png       (150x150, #FFFFFF tile)
  - packaging/msix/Assets/Wide310x150Logo.png         (310x150, #FFFFFF wide tile)
  - packaging/msix/store-assets/StoreListing300x300.png (300x300, Store box-art)

Usage:
  python3 packaging/msix/generate_assets.py
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parent
REPO_ROOT = ROOT.parent.parent
TIKZ_DIR = ROOT / "tikz"
ASSETS_DIR = ROOT / "Assets"
STORE_DIR = ROOT / "store-assets"


@dataclass(frozen=True)
class AssetTarget:
    tex_name: str
    out_path: Path
    width: int
    height: int
    transparent: bool
    supersample_dpi: int


TARGETS: tuple[AssetTarget, ...] = (
    AssetTarget(
        tex_name="banner.tex",
        out_path=REPO_ROOT / "banner.png",
        width=1760,
        height=600,
        transparent=False,
        supersample_dpi=600,
    ),
    AssetTarget(
        tex_name="square44.tex",
        out_path=ASSETS_DIR / "Square44x44Logo.png",
        width=44,
        height=44,
        transparent=True,
        supersample_dpi=1200,
    ),
    AssetTarget(
        tex_name="store50.tex",
        out_path=ASSETS_DIR / "StoreLogo.png",
        width=50,
        height=50,
        transparent=True,
        supersample_dpi=1200,
    ),
    AssetTarget(
        tex_name="square150.tex",
        out_path=ASSETS_DIR / "Square150x150Logo.png",
        width=150,
        height=150,
        transparent=False,
        supersample_dpi=600,
    ),
    AssetTarget(
        tex_name="wide310x150.tex",
        out_path=ASSETS_DIR / "Wide310x150Logo.png",
        width=310,
        height=150,
        transparent=False,
        supersample_dpi=600,
    ),
    AssetTarget(
        tex_name="store_listing300.tex",
        out_path=STORE_DIR / "StoreListing300x300.png",
        width=300,
        height=300,
        transparent=False,
        supersample_dpi=600,
    ),
)


def find_tool(name: str, extra_dirs: tuple[str, ...] = ()) -> str:
    found = shutil.which(name)
    if found:
        return found
    for directory in extra_dirs:
        candidate = Path(directory) / name
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return str(candidate)
    raise RuntimeError(f"Required tool `{name}` not found on PATH.")


def render_tikz_target(target: AssetTarget, lualatex: str, gs: str) -> None:
    tex_src = TIKZ_DIR / target.tex_name
    if not tex_src.is_file():
        raise FileNotFoundError(f"Missing TikZ source: {tex_src}")

    target.out_path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="frdc-tikz-") as tmp:
        tmp_dir = Path(tmp)
        env = os.environ.copy()
        existing_inputs = env.get("TEXINPUTS", "")
        env["TEXINPUTS"] = f"{TIKZ_DIR}{os.pathsep}{existing_inputs}"

        cmd_tex = [
            lualatex,
            "-interaction=nonstopmode",
            "-halt-on-error",
            f"-output-directory={tmp_dir}",
            str(tex_src),
        ]
        res = subprocess.run(cmd_tex, env=env, capture_output=True, text=True)
        if res.returncode != 0:
            sys.stderr.write(f"lualatex failed for {target.tex_name}:\n{res.stdout}\n{res.stderr}\n")
            raise subprocess.CalledProcessError(res.returncode, cmd_tex)

        pdf_path = tmp_dir / f"{tex_src.stem}.pdf"
        hi_png = tmp_dir / f"{tex_src.stem}_hi.png"

        device = "pngalpha" if target.transparent else "png16m"
        cmd_gs = [
            gs,
            "-q",
            "-dSAFER",
            "-dBATCH",
            "-dNOPAUSE",
            "-dUseCropBox",
            f"-sDEVICE={device}",
            f"-r{target.supersample_dpi}",
            "-dTextAlphaBits=4",
            "-dGraphicsAlphaBits=4",
            f"-sOutputFile={hi_png}",
            str(pdf_path),
        ]
        subprocess.run(cmd_gs, check=True)

        with Image.open(hi_png) as im:
            rgba = im.convert("RGBA")
            # Verify aspect ratio matches target within rounding tolerance
            src_ratio = rgba.width / rgba.height
            dst_ratio = target.width / target.height
            if abs(src_ratio - dst_ratio) > 0.015:
                raise RuntimeError(
                    f"Aspect ratio mismatch for {target.tex_name}: "
                    f"PDF rendered {rgba.width}x{rgba.height} ({src_ratio:.4f}) "
                    f"vs target {target.width}x{target.height} ({dst_ratio:.4f})"
                )
            resized = rgba.resize((target.width, target.height), Image.Resampling.LANCZOS)
            resized.save(target.out_path, format="PNG", optimize=True)


def main(argv: list[str]) -> int:
    lualatex = find_tool("lualatex", ("/Library/TeX/texbin", "/usr/texbin"))
    gs = find_tool("gs", ("/opt/homebrew/bin", "/usr/local/bin"))

    only = set(argv[1:])
    selected = [t for t in TARGETS if not only or t.tex_name in only or t.out_path.name in only]
    if not selected:
        sys.stderr.write(f"No targets matched filter: {sorted(only)}\n")
        return 1

    for target in selected:
        render_tikz_target(target, lualatex, gs)
        rel = target.out_path.relative_to(REPO_ROOT)
        print(
            f"Generated {rel} ({target.width}x{target.height}, "
            f"{'transparent' if target.transparent else 'opaque'}, "
            f"{target.out_path.stat().st_size} bytes)"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
