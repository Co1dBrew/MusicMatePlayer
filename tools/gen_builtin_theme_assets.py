#!/usr/bin/env python3
"""生成内置主题的图片资源，写入 App 的 asset catalog。

用法：python3 tools/gen_builtin_theme_assets.py
输出：MusicMate/Resources/Assets.xcassets/Themes/<名称>.imageset/（<名称>.png + Contents.json），
      名称与 MusicMate/Services/Theme/BuiltInThemes.swift 里的 `.bundleAsset("theme-<主题>-<用途>")` 一致。

- 全部图形由代码生成（抽象渐变、颗粒、纸纹、唱片），固定随机种子，可重复生成；
  不含照片、真实专辑封面、文字或任何商标。
- 尺寸按 ThemeSpec/README.md 第 7 节：背景图 2048×2048 正方形（各种屏幕比例下裁切最少），
  纹理 512×512 四边无缝（灰度加透明），唱片图 1024×1024（圆外透明，圆心在中心）。
- 背景图的明暗贴近主题的 background 颜色（校验器看不到图片，文字可读性靠这一点保证）；
  auto 主题（vinyl）的背景图是半透明叠加层，浅色、深色两种 background 都能透出来。
- 单张超过 SIZE_BUDGET 时先量化为调色板 PNG，仍超出则报错退出。
"""

from __future__ import annotations

import io
import json
import math
import os
import random
import shutil
import sys
from typing import Callable, Dict, List, Sequence, Tuple

from PIL import Image, ImageChops, ImageDraw, ImageFilter

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUTPUT_DIR = os.path.join(REPO_ROOT, "MusicMate", "Resources", "Assets.xcassets", "Themes")
ASSET_PREFIX = "theme-"
BACKGROUND_SIZE = 2048
TEXTURE_SIZE = 512
DISC_SIZE = 1024
SIZE_BUDGET = 450 * 1024
RES = Image.Resampling

RGB = Tuple[int, int, int]


# MARK: - 基础工具


def hex_rgb(value: str) -> RGB:
    value = value.lstrip("#")
    return (int(value[0:2], 16), int(value[2:4], 16), int(value[4:6], 16))


def vertical_gradient(size: int, top: RGB, bottom: RGB) -> Image.Image:
    mask = Image.linear_gradient("L").resize((size, size), RES.BILINEAR)
    return Image.composite(Image.new("RGB", (size, size), bottom), Image.new("RGB", (size, size), top), mask)


def radial_mask(size: int, cx: float, cy: float, radius: float, peak: float, power: float = 2.0) -> Image.Image:
    """整张画布大小的 L 遮罩：以 (cx, cy) 为圆心，中心 peak（0–1），到 radius 处衰减为 0。"""
    diameter = max(2, int(radius * 2))
    falloff = Image.radial_gradient("L").resize((diameter, diameter), RES.BILINEAR)
    lut = [int(round(255 * peak * max(0.0, 1.0 - v / 255.0) ** power)) for v in range(256)]
    canvas = Image.new("L", (size, size), 0)
    canvas.paste(falloff.point(lut), (int(cx - radius), int(cy - radius)))
    return canvas


def glow(base: Image.Image, cx: float, cy: float, radius: float, color: RGB, peak: float, power: float = 2.0) -> None:
    """在不透明 RGB 图上叠一团柔光。"""
    mask = radial_mask(base.width, cx, cy, radius, peak, power)
    base.paste(Image.new("RGB", base.size, color), (0, 0), mask)


def wrap_blur(img: Image.Image, radius: float) -> Image.Image:
    """四边无缝的模糊：3×3 平铺后模糊，再取中间一块。"""
    w, h = img.size
    tiled = Image.new(img.mode, (w * 3, h * 3))
    for i in range(3):
        for j in range(3):
            tiled.paste(img, (i * w, j * h))
    return tiled.filter(ImageFilter.GaussianBlur(radius)).crop((w, h, 2 * w, 2 * h))


def seamless_value_noise(size: int, cells: int, rng: random.Random) -> Image.Image:
    """低频随机起伏（L，0–255），四边无缝：随机格子平铺 3×3 后放大，取中间一块。"""
    grid = Image.new("L", (cells, cells))
    grid.putdata([rng.randrange(256) for _ in range(cells * cells)])
    tiled = Image.new("L", (cells * 3, cells * 3))
    for i in range(3):
        for j in range(3):
            tiled.paste(grid, (i * cells, j * cells))
    big = tiled.resize((size * 3, size * 3), RES.BICUBIC)
    return big.crop((size, size, 2 * size, 2 * size))


def gaussian_noise(size: int, sigma: float, rng: random.Random) -> List[float]:
    return [rng.gauss(0.0, sigma) for _ in range(size * size)]


def encode_png(img: Image.Image, name: str) -> bytes:
    """无损 PNG；超出体积预算时量化为调色板 PNG（保留透明度）。"""
    def save(image: Image.Image) -> bytes:
        buffer = io.BytesIO()
        image.save(buffer, "PNG", optimize=True)
        return buffer.getvalue()

    data = save(img)
    if len(data) <= SIZE_BUDGET:
        return data
    if img.mode in ("RGB", "RGBA"):
        for colors in (256, 128, 64):
            data = save(img.quantize(colors=colors, method=Image.Quantize.FASTOCTREE, dither=Image.Dither.NONE))
            if len(data) <= SIZE_BUDGET:
                return data
    raise SystemExit(f"{name}: {len(data) // 1024} KB 超出预算 {SIZE_BUDGET // 1024} KB")


# MARK: - 各张图片


def noir_background() -> Image.Image:
    """夜色：墨黑竖向渐变，焦点处一团香槟金柔光，左下一点冷蓝，再加两道很淡的斜向光束。"""
    s = BACKGROUND_SIZE
    img = vertical_gradient(s, hex_rgb("#141823"), hex_rgb("#090B10"))
    glow(img, 0.18 * s, 0.80 * s, 0.38 * s, hex_rgb("#34456A"), 0.20, 1.8)
    glow(img, 0.50 * s, 0.40 * s, 0.44 * s, hex_rgb("#C9A86A"), 0.15, 2.4)
    beams = Image.new("L", (s, s), 0)
    draw = ImageDraw.Draw(beams)
    draw.polygon([(0.30 * s, 0), (0.42 * s, 0), (0.62 * s, s), (0.44 * s, s)], fill=34)
    draw.polygon([(0.66 * s, 0), (0.74 * s, 0), (0.50 * s, s), (0.38 * s, s)], fill=22)
    beams = ImageChops.multiply(beams.filter(ImageFilter.GaussianBlur(0.03 * s)),
                                radial_mask(s, 0.5 * s, 0.38 * s, 0.75 * s, 1.0, 1.2))
    img.paste(Image.new("RGB", (s, s), hex_rgb("#E8D3A8")), (0, 0), beams)
    return img


def neon_background() -> Image.Image:
    """霓虹：深紫黑底，品红、青色两团辉光，焦点附近两段发光圆弧。"""
    s = BACKGROUND_SIZE
    img = vertical_gradient(s, hex_rgb("#0E0822"), hex_rgb("#06030E"))
    glow(img, 0.50 * s, 0.50 * s, 0.62 * s, hex_rgb("#5B34E0"), 0.12, 1.6)
    glow(img, 0.30 * s, 0.30 * s, 0.46 * s, hex_rgb("#FF3DDB"), 0.20, 2.2)
    glow(img, 0.72 * s, 0.64 * s, 0.44 * s, hex_rgb("#2BF0FF"), 0.16, 2.2)
    cx, cy, r = 0.5 * s, 0.45 * s, 0.19 * s
    box = [cx - r, cy - r, cx + r, cy + r]
    for start, end, color in ((200, 340, "#FF3DDB"), (20, 160, "#2BF0FF")):
        arc = Image.new("L", (s, s), 0)
        ImageDraw.Draw(arc).arc(box, start, end, fill=255, width=int(0.006 * s))
        halo = arc.filter(ImageFilter.GaussianBlur(0.022 * s)).point(lambda v: min(255, v * 3) * 45 // 100)
        core = arc.filter(ImageFilter.GaussianBlur(2)).point(lambda v: v * 50 // 100)
        tone = Image.new("RGB", (s, s), hex_rgb(color))
        img.paste(tone, (0, 0), halo)
        img.paste(tone, (0, 0), core)
    return img


def vinyl_background() -> Image.Image:
    """黑胶：陶土红与芥末黄相间的放射光芒，中心最浓（不透明度最高约 32%），向外淡出；
    半透明叠加层，浅色奶油底与深色暖棕底都能透出来。
    颜色只有两种平涂（仅光芒交界处有过渡），浓淡全在 alpha 里：无损 PNG 也能压得很小，不必量化出色阶。"""
    s = BACKGROUND_SIZE
    cx, cy = 0.5 * s, 0.42 * s
    reach = 1.6 * s
    rays = 36
    color = Image.new("RGB", (s, s), hex_rgb("#B5532E"))
    draw = ImageDraw.Draw(color)
    for k in range(1, rays, 2):
        start = k * 360.0 / rays
        draw.pieslice([cx - reach, cy - reach, cx + reach, cy + reach], start, start + 360.0 / rays,
                      fill=hex_rgb("#D9A441"))
    color = color.filter(ImageFilter.GaussianBlur(1.5))
    alpha = ImageChops.add(radial_mask(s, cx, cy, 0.80 * s, 0.26, 1.3), radial_mask(s, cx, cy, 0.22 * s, 0.06, 1.5))
    color.putalpha(alpha)
    return color


def vinyl_disc() -> Image.Image:
    """唱片：先按 2 倍尺寸绘制再缩小（边缘平滑）。黑色盘面、细密音槽、几道曲间空隙、对角高光、
    陶土红中心标签（约直径 1/3，可能被封面盖住，只放同心圆）与中心孔；圆外透明。"""
    s = DISC_SIZE * 2
    c = s / 2
    radius = 0.495 * s
    label = radius / 3

    def ring_box(r: float) -> List[float]:
        return [c - r, c - r, c + r, c + r]

    disc = Image.new("RGB", (s, s), hex_rgb("#141210"))
    draw = ImageDraw.Draw(disc)
    r = radius * 0.985
    groove = 0
    while r > label * 1.10:
        draw.ellipse(ring_box(r), outline=hex_rgb("#211E1A") if groove % 2 == 0 else hex_rgb("#191714"), width=3)
        r -= 7
        groove += 1
    for gap in (0.52, 0.66, 0.80):
        draw.ellipse(ring_box(radius * gap), outline=hex_rgb("#0E0D0B"), width=10)
    draw.ellipse(ring_box(radius), outline=hex_rgb("#0B0A09"), width=14)

    # 对角高光：按角度画 0.5° 的扇形，亮度 ∝ max(0, cos 2(θ−θ0))^6，只留在音槽区
    sheen = Image.new("L", (s, s), 0)
    sheen_draw = ImageDraw.Draw(sheen)
    for step in range(720):
        angle = step / 2.0
        value = max(0.0, math.cos(math.radians(2 * (angle - 35)))) ** 6
        if value > 0.01:
            sheen_draw.pieslice(ring_box(radius), angle, angle + 0.6, fill=int(70 * value))
    annulus = Image.new("L", (s, s), 0)
    annulus_draw = ImageDraw.Draw(annulus)
    annulus_draw.ellipse(ring_box(radius * 0.98), fill=255)
    annulus_draw.ellipse(ring_box(label * 1.08), fill=0)
    sheen = ImageChops.multiply(sheen.filter(ImageFilter.GaussianBlur(6)), annulus)
    disc.paste(Image.new("RGB", (s, s), hex_rgb("#E9DFD0")), (0, 0), sheen)

    draw = ImageDraw.Draw(disc)
    draw.ellipse(ring_box(label), fill=hex_rgb("#B5532E"))
    draw.ellipse(ring_box(label * 0.80), outline=hex_rgb("#D9A441"), width=10)
    draw.ellipse(ring_box(label * 0.62), outline=hex_rgb("#8E3B20"), width=5)
    draw.ellipse(ring_box(label * 0.20), fill=hex_rgb("#F4EBDD"))

    alpha = Image.new("L", (s, s), 0)
    alpha_draw = ImageDraw.Draw(alpha)
    alpha_draw.ellipse(ring_box(radius), fill=255)
    alpha_draw.ellipse(ring_box(label * 0.07), fill=0)
    disc.putalpha(alpha)
    return disc.resize((DISC_SIZE, DISC_SIZE), RES.LANCZOS)


def film_grain() -> Image.Image:
    """夜色纹理：胶片颗粒（灰度加透明，四边无缝）。正值为亮点、负值为暗点，透明度随强度变化。"""
    size = TEXTURE_SIZE
    rng = random.Random(0x6E01)
    noise = Image.new("L", (size, size))
    noise.putdata([max(0, min(255, int(128 + n))) for n in gaussian_noise(size, 46.0, rng)])
    noise = wrap_blur(noise, 0.6)
    values = list(noise.getdata())
    luminance = Image.new("L", (size, size))
    luminance.putdata([255 if v >= 128 else 0 for v in values])
    alpha = Image.new("L", (size, size))
    alpha.putdata([min(255, abs(v - 128) * 4) // 12 * 12 for v in values])
    return Image.merge("LA", (luminance, alpha))


def paper_texture() -> Image.Image:
    """纸本纹理：大块深浅起伏 + 细颗粒 + 短纤维（灰度加透明，四边无缝），整体只做轻微加深。"""
    size = TEXTURE_SIZE
    rng = random.Random(0x9A9E)
    mottle = seamless_value_noise(size, 12, rng).point(lambda v: v * 70 // 255)
    fine = seamless_value_noise(size, 96, rng).point(lambda v: v * 34 // 255)
    fibers = Image.new("L", (size, size), 0)
    draw = ImageDraw.Draw(fibers)
    for _ in range(220):
        x, y = rng.uniform(0, size), rng.uniform(0, size)
        angle = rng.uniform(0, math.pi)
        length = rng.uniform(6, 32)
        dx, dy = math.cos(angle) * length, math.sin(angle) * length
        shade = rng.randrange(25, 70)
        for ox in (-size, 0, size):
            for oy in (-size, 0, size):
                draw.line([(x + ox, y + oy), (x + dx + ox, y + dy + oy)], fill=shade, width=1)
    fibers = wrap_blur(fibers, 0.7)
    alpha = ImageChops.add(ImageChops.add(mottle, fine), fibers)
    alpha = alpha.point(lambda v: v // 6 * 6)
    return Image.merge("LA", (Image.new("L", (size, size), 40), alpha))


ASSETS: List[Tuple[str, Callable[[], Image.Image]]] = [
    ("theme-noir-background", noir_background),
    ("theme-noir-texture", film_grain),
    ("theme-vinyl-background", vinyl_background),
    ("theme-vinyl-disc", vinyl_disc),
    ("theme-paper-texture", paper_texture),
    ("theme-neon-background", neon_background),
]


# MARK: - 写入 asset catalog


def write_json(path: str, payload: Dict[str, object]) -> None:
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(json.dumps(payload, indent=2, separators=(",", " : ")) + "\n")


def main() -> int:
    os.makedirs(OUTPUT_DIR, exist_ok=True)
    write_json(os.path.join(OUTPUT_DIR, "Contents.json"), {"info": {"author": "xcode", "version": 1}})
    # 先删掉本脚本生成过的 imageset，避免留下改名前的旧图
    for entry in os.listdir(OUTPUT_DIR):
        if entry.startswith(ASSET_PREFIX) and entry.endswith(".imageset"):
            shutil.rmtree(os.path.join(OUTPUT_DIR, entry))
    total = 0
    for name, make in ASSETS:
        image = make()
        data = encode_png(image, name)
        folder = os.path.join(OUTPUT_DIR, name + ".imageset")
        os.makedirs(folder)
        with open(os.path.join(folder, name + ".png"), "wb") as handle:
            handle.write(data)
        write_json(os.path.join(folder, "Contents.json"), {
            "images": [{"filename": name + ".png", "idiom": "universal"}],
            "info": {"author": "xcode", "version": 1},
        })
        total += len(data)
        print(f"{name:26s} {image.width}×{image.height} {image.mode:4s} {len(data) / 1024:7.1f} KB")
    print(f"合计 {total / 1024:.0f} KB → {os.path.relpath(OUTPUT_DIR, REPO_ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
