#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
生成两套示例主题（ThemeSpec/examples/Noir、ThemeSpec/examples/Vinyl）的全部图片。

- 只用 Python 标准库 + Pillow，全部是程序绘制的抽象图形：渐变、颗粒纹理、装饰纹样、唱片。
  图里没有文字和商标，也没有任何真实专辑封面；预览图里封面的位置用抽象占位色块代替。
- 颜色从各自的 manifest.json 读取；预览图中背景图的裁切调用 themekit.crop_window，
  与 App 的 cover 铺满 + focus 裁切规则一致。
- 可复现：随机数用固定种子，同一环境多次运行输出逐字节相同。

用法：python3 tools/gen_example_assets.py
"""

from __future__ import annotations

import io
import json
import math
import os
import random
import sys
from typing import Callable, Dict, List, Sequence, Tuple

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # 用 python3 -I 运行时也能找到 themekit

import themekit  # noqa: E402
from PIL import Image, ImageChops, ImageDraw, ImageFilter, features  # noqa: E402

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EXAMPLES_DIR = os.path.join(REPO_ROOT, "ThemeSpec", "examples")
RES = Image.Resampling
PREVIEW_W, PREVIEW_H = 640, 1386  # 对应 393×852 pt 的 iPhone 竖屏
PT = PREVIEW_W / 393.0            # 预览图每 pt 约 1.63 px
SS = 2                            # 预览和细线图形先按 2 倍尺寸绘制再缩小，得到平滑边缘
SIZE_BUDGET = 400 * 1024          # 单张图片体积上限
WEBP_QUALITY = 80
MUSTARD = (217, 164, 65)
OLIVE = (107, 122, 58)

RGB = Tuple[int, int, int]


# ---------------------------------------------------------------------------
# 基础工具
# ---------------------------------------------------------------------------
def hex_rgb(value: str) -> RGB:
    v = value.lstrip("#")
    return int(v[0:2], 16), int(v[2:4], 16), int(v[4:6], 16)


def rgba(rgb: Sequence[int], alpha: float = 1.0) -> Tuple[int, int, int, int]:
    return int(rgb[0]), int(rgb[1]), int(rgb[2]), int(round(255 * alpha))


def mix(a: Sequence[int], b: Sequence[int], t: float) -> RGB:
    return (int(round(a[0] + (b[0] - a[0]) * t)), int(round(a[1] + (b[1] - a[1]) * t)),
            int(round(a[2] + (b[2] - a[2]) * t)))


def vertical_gradient(size: Tuple[int, int], top: RGB, bottom: RGB) -> Image.Image:
    mask = Image.linear_gradient("L").resize(size, RES.BILINEAR)
    return Image.composite(Image.new("RGB", size, bottom), Image.new("RGB", size, top), mask)


def diagonal_gradient(size: Tuple[int, int], start: RGB, end: RGB) -> Image.Image:
    g = Image.linear_gradient("L")
    mask = ImageChops.add(g, g.transpose(Image.Transpose.ROTATE_90), scale=2.0).resize(size, RES.BILINEAR)
    return Image.composite(Image.new("RGB", size, end), Image.new("RGB", size, start), mask)


def radial_falloff(diameter: int, power: float = 2.0, peak: float = 1.0) -> Image.Image:
    """中心 255×peak，向边缘按 (1-d)^power 衰减到 0 的圆形遮罩。"""
    g = Image.radial_gradient("L").resize((diameter, diameter), RES.BILINEAR)
    lut = [int(round(255 * peak * max(0.0, 1.0 - v / 255.0) ** power)) for v in range(256)]
    return g.point(lut)


def scale_alpha(img: Image.Image, factor: float) -> Image.Image:
    out = img.copy()
    out.putalpha(img.getchannel("A").point(lambda v: int(round(v * factor))))
    return out


def composite_at(base: Image.Image, layer: Image.Image, x: float, y: float) -> None:
    """把 RGBA 图层叠到 RGBA 底图的 (x, y)，允许负坐标（超出部分裁掉）。"""
    x, y = int(round(x)), int(round(y))
    sx, sy = max(0, -x), max(0, -y)
    dx, dy = max(0, x), max(0, y)
    w = min(layer.width - sx, base.width - dx)
    h = min(layer.height - sy, base.height - dy)
    if w > 0 and h > 0:
        base.alpha_composite(layer, (dx, dy), (sx, sy, sx + w, sy + h))


def glow(base: Image.Image, cx: float, cy: float, radius: float, rgb: RGB, alpha: float, power: float = 2.0) -> None:
    d = int(radius * 2)
    layer = Image.new("RGBA", (d, d), rgba(rgb, 0))
    layer.putalpha(radial_falloff(d, power, alpha))
    composite_at(base, layer, cx - radius, cy - radius)


def sunburst_layer(size: int, cx: float, cy: float, rays: int, rgb: RGB, alpha: float, fade_radius: float,
                   hole: float = 0.0) -> Image.Image:
    """隔一条填一条的放射扇形，随距离淡出；hole > 0 时中心留空。"""
    layer = Image.new("RGBA", (size, size), rgba(rgb, 0))
    mask = Image.new("L", (size, size), 0)
    d = ImageDraw.Draw(mask)
    reach = size * 2
    for i in range(0, rays, 2):
        a0, a1 = 2 * math.pi * i / rays, 2 * math.pi * (i + 1) / rays
        d.polygon([(cx, cy), (cx + reach * math.cos(a0), cy + reach * math.sin(a0)),
                   (cx + reach * math.cos(a1), cy + reach * math.sin(a1))], fill=255)
    fade = Image.new("L", (size, size), 0)
    fade.paste(radial_falloff(int(fade_radius * 2), 1.3, alpha), (int(cx - fade_radius), int(cy - fade_radius)))
    mask = ImageChops.multiply(mask, fade)
    if hole > 0:
        cut = Image.new("L", (size, size), 255)
        ImageDraw.Draw(cut).ellipse([cx - hole, cy - hole, cx + hole, cy + hole], fill=0)
        mask = ImageChops.multiply(mask, cut.filter(ImageFilter.GaussianBlur(hole * 0.08)))
    layer.putalpha(mask.filter(ImageFilter.GaussianBlur(1.2)))
    return layer


def round_mask(img: Image.Image, radius: float, circle: bool = False) -> Image.Image:
    out = img.convert("RGBA")
    mask = Image.new("L", out.size, 0)
    d = ImageDraw.Draw(mask)
    if circle:
        d.ellipse([0, 0, out.width - 1, out.height - 1], fill=255)
    else:
        d.rounded_rectangle([0, 0, out.width - 1, out.height - 1], radius=int(radius), fill=255)
    out.putalpha(ImageChops.multiply(out.getchannel("A"), mask))
    return out


def downsample(img: Image.Image, size: Tuple[int, int]) -> Image.Image:
    return img.resize(size, RES.LANCZOS)


def webp_bytes(img: Image.Image) -> bytes:
    buf = io.BytesIO()
    img.save(buf, "WEBP", quality=WEBP_QUALITY, method=6)
    return buf.getvalue()


def png_bytes(img: Image.Image, quantize_over: int = 0, colors: int = 128) -> bytes:
    """存 PNG；体积超过 quantize_over 时改存 128 色调色板 PNG（保留透明度，不抖动）。"""
    buf = io.BytesIO()
    img.save(buf, "PNG", optimize=True)
    data = buf.getvalue()
    if quantize_over and len(data) > quantize_over:
        q = img.quantize(colors=colors, method=Image.Quantize.FASTOCTREE, dither=Image.Dither.NONE)
        buf = io.BytesIO()
        q.save(buf, "PNG", optimize=True)
        data = buf.getvalue()
    return data


def cover_placeholder(size: int, start: RGB, end: RGB, accent: RGB, light: RGB) -> Image.Image:
    """抽象封面占位：对角渐变 + 几何色块。没有文字、图片或任何真实封面元素。"""
    img = diagonal_gradient((size, size), start, end)
    d = ImageDraw.Draw(img, "RGBA")
    s = float(size)
    d.ellipse([s * 0.44, s * 0.10, s * 0.92, s * 0.58], fill=rgba(accent, 0.92))
    d.ellipse([s * 0.10, s * 0.50, s * 0.50, s * 0.90], outline=rgba(light, 0.55), width=max(2, int(s * 0.018)))
    d.polygon([(0, s), (s * 0.58, s * 0.46), (s, s * 0.86), (s, s)], fill=rgba(start, 0.55))
    d.rectangle([0, s * 0.70, s, s * 0.745], fill=rgba(light, 0.12))
    for i in range(5):
        r = s * 0.012
        x, y = s * (0.12 + i * 0.07), s * 0.16
        d.ellipse([x - r, y - r, x + r, y + r], fill=rgba(light, 0.7))
    return img.convert("RGBA")


# ---------------------------------------------------------------------------
# 预览图画布（2 倍尺寸绘制，坐标按 1 倍 px 传入）
# ---------------------------------------------------------------------------
class Screen(object):
    def __init__(self, background: str) -> None:
        self.W, self.H = PREVIEW_W * SS, PREVIEW_H * SS
        self.img = Image.new("RGB", (self.W, self.H), hex_rgb(background))
        self.draw = ImageDraw.Draw(self.img, "RGBA")  # RGBA 颜色会与底图混合

    @staticmethod
    def s(*values: float) -> List[int]:
        return [int(round(v * SS)) for v in values]

    def rrect(self, x0, y0, x1, y1, r, fill=None, outline=None, width=1.0) -> None:
        self.draw.rounded_rectangle(self.s(x0, y0, x1, y1), radius=int(r * SS), fill=fill, outline=outline,
                                    width=int(round(width * SS)))

    def circle(self, cx, cy, r, fill=None, outline=None, width=1.0) -> None:
        self.draw.ellipse(self.s(cx - r, cy - r, cx + r, cy + r), fill=fill, outline=outline,
                          width=int(round(width * SS)))

    def arc(self, cx, cy, r, start, end, fill, width) -> None:
        self.draw.arc(self.s(cx - r, cy - r, cx + r, cy + r), start, end, fill=fill, width=int(round(width * SS)))

    def poly(self, pts, fill) -> None:
        self.draw.polygon([(x * SS, y * SS) for x, y in pts], fill=fill)

    def line(self, pts, fill, width) -> None:
        self.draw.line([(x * SS, y * SS) for x, y in pts], fill=fill, width=int(round(width * SS)), joint="curve")

    def overlay(self, layer: Image.Image, x: float, y: float, opacity: float = 1.0) -> None:
        if opacity < 1.0:
            layer = scale_alpha(layer, opacity)
        self.img.paste(layer, (int(round(x * SS)), int(round(y * SS))), layer)

    def backdrop(self, bg: Image.Image, focus: Sequence[float], opacity: float) -> None:
        """与 App 相同：cover 铺满，以 focus 为裁切中心。"""
        x0, x1, y0, y1 = themekit.crop_window(bg.width, bg.height, self.W, self.H, focus[0], focus[1])
        box = (int(round(x0 * bg.width)), int(round(y0 * bg.height)), int(round(x1 * bg.width)), int(round(y1 * bg.height)))
        region = bg.convert("RGBA").crop(box).resize((self.W, self.H), RES.LANCZOS)
        self.overlay(region, 0, 0, opacity)

    def texture(self, tex: Image.Image, opacity: float, scale: float = 0.6) -> None:
        t = tex.convert("RGBA")
        t = scale_alpha(t.resize((int(t.width * scale * SS), int(t.height * scale * SS)), RES.LANCZOS), opacity)
        for y in range(0, self.H, t.height):
            for x in range(0, self.W, t.width):
                self.img.paste(t, (x, y), t)

    def shadow(self, box, radius, blur, opacity, dy, circle=False) -> None:
        x0, y0, x1, y1 = box
        pad = blur * 3
        mask = Image.new("L", (int((x1 - x0 + 2 * pad) * SS), int((y1 - y0 + 2 * pad) * SS)), 0)
        shape = [pad * SS, pad * SS, (pad + x1 - x0) * SS, (pad + y1 - y0) * SS]
        d = ImageDraw.Draw(mask)
        if circle:
            d.ellipse(shape, fill=int(255 * opacity))
        else:
            d.rounded_rectangle(shape, radius=int(radius * SS), fill=int(255 * opacity))
        mask = mask.filter(ImageFilter.GaussianBlur(blur * SS))
        self.img.paste(Image.new("RGB", mask.size, (0, 0, 0)), (int((x0 - pad) * SS), int((y0 - pad + dy) * SS)), mask)

    def finish(self) -> Image.Image:
        return downsample(self.img, (PREVIEW_W, PREVIEW_H))


def status_bar(scr: Screen, fg: RGB) -> None:
    scr.rrect(46, 30, 100, 46, 8, fill=rgba(fg))                 # 时间（占位条，不画文字）
    for i in range(4):                                            # 信号
        h = 6 + i * 3
        scr.rrect(476 + i * 9, 46 - h, 482 + i * 9, 46, 1.5, fill=rgba(fg))
    scr.rrect(538, 29, 580, 47, 5, outline=rgba(fg, 0.5), width=2)  # 电池
    scr.rrect(542, 33, 570, 43, 3, fill=rgba(fg))
    scr.rrect(582, 34, 585, 42, 1.5, fill=rgba(fg, 0.5))


def skip_glyph(scr: Screen, cx: float, cy: float, direction: int, size: float, fill) -> None:
    for k in (-1, 0):
        base = cx + direction * k * size
        tip = base + direction * size
        scr.poly([(base, cy - size * 0.8), (base, cy + size * 0.8), (tip, cy)], fill)


def speaker(scr: Screen, x: float, y: float, fill, waves: int) -> None:
    scr.rrect(x, y - 5, x + 6, y + 5, 1, fill=fill)
    scr.poly([(x + 5, y - 5), (x + 14, y - 11), (x + 14, y + 11), (x + 5, y + 5)], fill)
    for i in range(waves):
        scr.arc(x + 12, y, 8 + i * 6, -50, 50, fill, 2.2)


def now_playing_controls(scr: Screen, t: Dict[str, str], x0: float, x1: float, y_progress: float,
                         y_transport: float, y_volume: float, y_bottom: float) -> None:
    fg, sec = hex_rgb(t["textPrimary"]), hex_rgb(t["textSecondary"])
    acc = hex_rgb(t.get("progress", t["accent"]))
    on = hex_rgb(t.get("onAccent", "#FFFFFF"))
    # 进度条与时间
    xm = x0 + (x1 - x0) * 0.38
    scr.rrect(x0, y_progress - 3, x1, y_progress + 3, 3, fill=rgba(sec, 0.35))
    scr.rrect(x0, y_progress - 3, xm, y_progress + 3, 3, fill=rgba(acc))
    scr.circle(xm, y_progress, 9, fill=rgba(acc))
    scr.rrect(x0, y_progress + 22, x0 + 52, y_progress + 34, 6, fill=rgba(sec))
    scr.rrect(x1 - 60, y_progress + 22, x1, y_progress + 34, 6, fill=rgba(sec))
    # 上一首 / 播放暂停 / 下一首
    skip_glyph(scr, 180, y_transport, -1, 17, rgba(fg))
    skip_glyph(scr, 460, y_transport, 1, 17, rgba(fg))
    scr.circle(320, y_transport, 44, fill=rgba(hex_rgb(t["accent"])))
    scr.rrect(305, y_transport - 18, 315, y_transport + 18, 3, fill=rgba(on))
    scr.rrect(325, y_transport - 18, 335, y_transport + 18, 3, fill=rgba(on))
    # 音量
    speaker(scr, x0, y_volume, rgba(sec), 0)
    speaker(scr, x1 - 26, y_volume, rgba(sec), 2)
    v0, v1 = x0 + 32, x1 - 40
    scr.rrect(v0, y_volume - 3, v1, y_volume + 3, 3, fill=rgba(sec, 0.35))
    scr.rrect(v0, y_volume - 3, v0 + (v1 - v0) * 0.6, y_volume + 3, 3, fill=rgba(fg, 0.85))
    # 底部三个通用图标：歌词气泡、输出设备、队列（只用基本几何形状）
    scr.rrect(142, y_bottom - 14, 178, y_bottom + 10, 7, outline=rgba(sec), width=2.4)
    scr.poly([(150, y_bottom + 9), (158, y_bottom + 9), (149, y_bottom + 18)], rgba(sec))
    scr.circle(320, y_bottom, 15, outline=rgba(sec), width=2.4)
    scr.circle(320, y_bottom, 4.5, fill=rgba(sec))
    for i in range(3):
        yy = y_bottom - 10 + i * 10
        scr.circle(466, yy, 2.6, fill=rgba(sec))
        scr.rrect(474, yy - 1.5, 498, yy + 1.5, 1.5, fill=rgba(sec))
    scr.rrect(250, 1364, 390, 1370, 3, fill=rgba(fg, 0.85))  # Home 指示条


def title_bars(scr: Screen, t: Dict[str, str], y: float, centered: bool, x0: float = 0, x1: float = 0) -> None:
    fg, sec = hex_rgb(t["textPrimary"]), hex_rgb(t["textSecondary"])
    if centered:
        scr.rrect(320 - 150, y, 320 + 150, y + 26, 13, fill=rgba(fg))
        scr.rrect(320 - 95, y + 42, 320 + 95, y + 62, 10, fill=rgba(sec))
        return
    scr.rrect(x0, y, x0 + 300, y + 26, 13, fill=rgba(fg))
    scr.rrect(x0, y + 42, x0 + 190, y + 62, 10, fill=rgba(sec))
    for i in range(3):  # “更多”按钮
        scr.circle(x1 - 34 + i * 12, y + 30, 3.4, fill=rgba(fg))
    scr.circle(x1 - 22, y + 30, 22, fill=rgba(fg, 0.10))


def number_token(tokens: Dict[str, object], key: str) -> float:
    v = tokens.get(key)
    return float(v) if isinstance(v, (int, float)) else float(themekit.NUMBER_TOKENS[key][2])


# ---------------------------------------------------------------------------
# Noir（深色、classic）
# ---------------------------------------------------------------------------
def noir_background(t: Dict[str, str], focus: Sequence[float]) -> Image.Image:
    S = 2048
    gold = hex_rgb(t["accent"])
    cx, cy = S * focus[0], S * focus[1]
    img = vertical_gradient((S, S), (22, 26, 36), (7, 8, 12)).convert("RGBA")
    glow(img, cx, cy, 980, gold, 0.20, power=2.2)
    img.alpha_composite(sunburst_layer(S, cx, cy, 44, gold, 0.10, 1500, hole=430))
    # 装饰艺术风格的同心徽章（主体），半径 420 px，落在所有目标屏幕都能看到的安全区内
    R = 430
    local = Image.new("RGBA", (2 * R * SS, 2 * R * SS), rgba(gold, 0))
    d = ImageDraw.Draw(local)
    c = R * SS

    def ring(r: float, w: float) -> None:
        d.ellipse([c - r * SS, c - r * SS, c + r * SS, c + r * SS], outline=rgba(gold), width=int(w * SS))

    ring(420, 3)
    ring(398, 1.5)
    for i in range(72):
        a = 2 * math.pi * i / 72
        x, y = c + 370 * SS * math.cos(a), c + 370 * SS * math.sin(a)
        d.ellipse([x - 4 * SS, y - 4 * SS, x + 4 * SS, y + 4 * SS], fill=rgba(gold))
    ring(300, 2)
    for i in range(24):
        a = 2 * math.pi * i / 24
        d.line([(c + 125 * SS * math.cos(a), c + 125 * SS * math.sin(a)),
                (c + 292 * SS * math.cos(a), c + 292 * SS * math.sin(a))], fill=rgba(gold), width=int(1.5 * SS))
    ring(112, 3)
    s = 30 * SS
    d.polygon([(c, c - s), (c + s, c), (c, c + s), (c - s, c)], fill=rgba(mix(gold, (255, 255, 255), 0.3)))
    medallion = scale_alpha(downsample(local, (2 * R, 2 * R)), 0.5)
    composite_at(img, medallion, cx - R, cy - R)
    # 暗角
    vig = Image.new("L", (S, S), 0)
    v = radial_falloff(int(S * 1.5), 0.9)
    vig.paste(v, (int(S / 2 - v.width / 2), int(S / 2 - v.height / 2)))
    dark = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    dark.putalpha(vig.point(lambda x: int((255 - x) * 0.55)))
    img.alpha_composite(dark)
    return img.convert("RGB")


def film_grain(size: int, seed: int) -> Image.Image:
    """可无缝平铺的细颗粒：白色噪点，透明度随机（LA 模式）。"""
    rng = random.Random(seed)
    noise = Image.frombytes("L", (size, size), rng.randbytes(size * size))
    alpha = noise.point(lambda v: 0 if v < 196 else int((v - 196) * 255 / 59))
    return Image.merge("LA", (Image.new("L", (size, size), 255), alpha))


def noir_decoration(t: Dict[str, str], w: int = 1200, h: int = 360) -> Image.Image:
    W, H = w * SS, h * SS
    gold = rgba(hex_rgb(t["accent"]))
    light = rgba(mix(hex_rgb(t["accent"]), (255, 255, 255), 0.35))
    img = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    cx, cy = W / 2, H * 0.62
    for dy, lw in ((-14, 2), (0, 3), (14, 2)):
        for sx in (-1, 1):
            d.line([(cx + sx * 160 * SS, cy + dy * SS), (cx + sx * (w / 2 - 30) * SS, cy + dy * SS)], fill=gold,
                   width=lw * SS)
    R = 128 * SS
    for k in range(13):
        a = math.pi + math.pi * k / 12
        d.line([(cx + 34 * SS * math.cos(a), cy + 34 * SS * math.sin(a)), (cx + R * math.cos(a), cy + R * math.sin(a))],
               fill=gold, width=2 * SS)
    d.arc([cx - R, cy - R, cx + R, cy + R], 180, 360, fill=gold, width=3 * SS)
    R2 = R + 18 * SS
    d.arc([cx - R2, cy - R2, cx + R2, cy + R2], 180, 360, fill=light, width=2 * SS)
    r3 = 54 * SS
    d.arc([cx - r3, cy - r3, cx + r3, cy + r3], 0, 180, fill=gold, width=2 * SS)
    for k in range(1, 6):
        a = math.pi * k / 6
        d.line([(cx + 24 * SS * math.cos(a), cy + 24 * SS * math.sin(a)), (cx + r3 * math.cos(a), cy + r3 * math.sin(a))],
               fill=gold, width=2 * SS)
    s = 24 * SS
    d.polygon([(cx, cy - s), (cx + s, cy), (cx, cy + s), (cx - s, cy)], fill=light)
    for sx in (-1, 1):
        x = cx + sx * 300 * SS
        s = 11 * SS
        d.polygon([(x, cy - s), (x + s, cy), (x, cy + s), (x - s, cy)], fill=light)
        for k, off in enumerate((360, 398, 432)):
            r = (4.5 - k) * SS
            xx = cx + sx * off * SS
            d.ellipse([xx - r, cy - r, xx + r, cy + r], fill=gold)
    # 两端淡出
    ramp = Image.new("L", (W, 1))
    edge = W * 0.2
    ramp.putdata([int(255 * min(1.0, x / edge, (W - 1 - x) / edge)) for x in range(W)])
    img.putalpha(ImageChops.multiply(img.getchannel("A"), ramp.resize((W, H), RES.NEAREST)))
    return downsample(img, (w, h))


def classic_preview(m: Dict[str, object], bg: Image.Image, tex: Image.Image, deco: Image.Image) -> Image.Image:
    t = m["tokens"]  # type: ignore[index]
    a = m["assets"]  # type: ignore[index]
    scr = Screen(t["background"])
    scr.backdrop(bg, a["background"].get("focus", [0.5, 0.5]), a["background"].get("opacity", 1.0))
    scr.texture(tex, a["texture"].get("opacity", 1.0))
    fg, sec = hex_rgb(t["textPrimary"]), hex_rgb(t["textSecondary"])
    status_bar(scr, fg)
    scr.rrect(296, 66, 344, 72, 3, fill=rgba(sec, 0.7))  # 下拉把手
    dw = 360
    dh = dw * deco.height / deco.width
    scr.overlay(downsample(deco, (dw * SS, int(dh * SS))), (PREVIEW_W - dw) / 2, 92)
    spacing = number_token(t, "spacing")
    side = round(number_token(t, "artworkScale") * (393 - 2 * spacing) * PT)
    x0, y0 = (PREVIEW_W - side) / 2, 236
    radius = number_token(t, "artworkRadius") * PT
    scr.shadow((x0, y0, x0 + side, y0 + side), radius, number_token(t, "shadowRadius") * PT * 0.5,
               number_token(t, "shadowOpacity"), 10)
    cover = cover_placeholder(side * SS, (31, 78, 95), (91, 42, 78), hex_rgb(t["accent"]), (255, 255, 255))
    scr.overlay(round_mask(cover, radius * SS), x0, y0)
    title_bars(scr, t, y0 + side + 54, centered=False, x0=x0, x1=x0 + side)
    now_playing_controls(scr, t, x0, x0 + side, 920, 1040, 1160, 1262)
    return scr.finish()


def make_noir(m: Dict[str, object]) -> Dict[str, bytes]:
    t = m["tokens"]  # type: ignore[index]
    a = m["assets"]  # type: ignore[index]
    bg = noir_background(t, a["background"].get("focus", [0.5, 0.5]))
    tex = film_grain(256, seed=1101)
    deco = noir_decoration(t)
    return {
        a["background"]["path"]: webp_bytes(bg),
        a["texture"]["path"]: png_bytes(tex),
        a["decoration"]["path"]: png_bytes(deco),
        a["preview"]: webp_bytes(classic_preview(m, bg, tex, deco)),
    }


# ---------------------------------------------------------------------------
# Vinyl（浅/深自动、vinyl 布局）
# ---------------------------------------------------------------------------
def vinyl_background(t: Dict[str, str], focus: Sequence[float]) -> Image.Image:
    """半透明暖色同心带与条纹：浅色、深色两种底色上都成立（auto 主题两种模式共用一张背景）。"""
    S = 2048
    rust = hex_rgb(t["accent"])
    cx, cy = S * focus[0], S * focus[1]
    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    img.alpha_composite(sunburst_layer(S, cx, cy, 32, MUSTARD, 0.16, 1450, hole=470))
    rings = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(rings)
    for r in (560, 660, 800, 960):
        d.ellipse([cx - r, cy - r, cx + r, cy + r], outline=rgba(rust, 0.16), width=5)
    img.alpha_composite(rings)
    R = 460  # 主体：同心色带，落在安全区内
    local = Image.new("RGBA", (2 * R * SS, 2 * R * SS), (0, 0, 0, 0))
    d = ImageDraw.Draw(local)
    c = R * SS
    palette = [rgba(rust, 0.18), rgba(MUSTARD, 0.20), rgba(rust, 0.11), rgba(MUSTARD, 0.13)]
    r, i = float(R), 0
    while r > 80:
        d.ellipse([c - r * SS, c - r * SS, c + r * SS, c + r * SS], fill=palette[i % 4])
        r -= 46
        i += 1
    composite_at(img, downsample(local, (2 * R, 2 * R)), cx - R, cy - R)
    stripes = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(stripes)
    for y0, color, alpha in ((1600, rust, 0.15), (1690, MUSTARD, 0.18), (1780, OLIVE, 0.13)):
        d.rectangle([0, y0, S, y0 + 60], fill=rgba(color, alpha))
    for gx in range(5):
        for gy in range(5):
            x, y = 140 + gx * 70, 140 + gy * 70
            d.ellipse([x - 9, y - 9, x + 9, y + 9], fill=rgba(MUSTARD, 0.22))
    img.alpha_composite(stripes)
    return img


def paper_texture(size: int, seed: int) -> Image.Image:
    """可无缝平铺的纸纹：稀疏深色颗粒 + 短纤维（纤维跨边时在对侧补画）。"""
    rng = random.Random(seed)
    noise = Image.frombytes("L", (size, size), rng.randbytes(size * size))
    layer = Image.merge("LA", (Image.new("L", (size, size), 52),
                               noise.point(lambda v: 0 if v < 214 else int((v - 214) * 1.6)))).convert("RGBA")
    fibers = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(fibers)
    for _ in range(150):
        x, y = rng.uniform(0, size), rng.uniform(0, size)
        ang, length = rng.uniform(0, math.pi), rng.uniform(8, 30)
        x2, y2 = x + length * math.cos(ang), y + length * math.sin(ang)
        shade = rng.choice((60, 236))
        color = (shade, shade, shade, rng.randint(18, 40))
        for ox in (-size, 0, size):
            for oy in (-size, 0, size):
                d.line([(x + ox, y + oy), (x2 + ox, y2 + oy)], fill=color, width=1)
    layer.alpha_composite(fibers)
    return layer.convert("LA")


def vinyl_decoration(t: Dict[str, str], size: int = 1024) -> Image.Image:
    """世纪中期风格：星芒、粗弧线、圆点阵。"""
    S = size * SS
    rust = rgba(hex_rgb(t["accent"]))
    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)

    def star(cx: float, cy: float, r: float, n: int, color, width: float) -> None:
        for i in range(n):
            a = 2 * math.pi * i / n - math.pi / 2
            rr = r if i % 2 == 0 else r * 0.55
            d.line([(cx * SS, cy * SS), ((cx + rr * math.cos(a)) * SS, (cy + rr * math.sin(a)) * SS)], fill=color,
                   width=int(width * SS))
        k = r * 0.13
        d.ellipse([(cx - k) * SS, (cy - k) * SS, (cx + k) * SS, (cy + k) * SS], fill=color)

    star(300, 290, 210, 16, rgba(MUSTARD), 5)
    star(770, 690, 130, 12, rust, 4)
    star(820, 220, 70, 8, rgba(OLIVE), 3)
    for r, color in ((260, rust), (320, rgba(MUSTARD)), (380, rgba(OLIVE))):
        d.arc([(-r) * SS, (size - r) * SS, r * SS, (size + r) * SS], 270, 360, fill=color, width=18 * SS)
    for gx in range(6):
        for gy in range(3):
            x, y, r = 560 + gx * 56, 880 + gy * 46, 8
            d.ellipse([(x - r) * SS, (y - r) * SS, (x + r) * SS, (y + r) * SS],
                      fill=rgba(OLIVE) if (gx + gy) % 2 else rgba(MUSTARD))
    return scale_alpha(downsample(img, (size, size)), 0.85)


def vinyl_disc(t: Dict[str, str], size: int = 1024) -> Image.Image:
    """唱片：半径 0.49 的黑胶盘、0.20–0.47 的纹槽、两道高光、0.17 的抽象标签、透明轴孔，盘外透明。"""
    S = size * SS
    c = S / 2.0
    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)

    def disc(r: float, **kw) -> None:
        d.ellipse([c - r, c - r, c + r, c + r], **kw)

    R = 0.49 * S
    disc(R, fill=(17, 17, 17, 255))
    r, i = 0.47 * S, 0
    while r > 0.20 * S:
        disc(r, outline=(31, 31, 31, 255) if i % 3 == 0 else (23, 23, 23, 255), width=1)
        r -= 5
        i += 1
    for f in (0.285, 0.355, 0.415):
        disc(f * S, outline=(8, 8, 8, 255), width=int(0.006 * S))
    disc(R, outline=(46, 46, 46, 255), width=int(0.004 * S))
    sheen = Image.new("L", (S, S), 0)
    sd = ImageDraw.Draw(sheen)
    for start in (-62, 118):
        sd.pieslice([c - R, c - R, c + R, c + R], start, start + 26, fill=40)
    sheen = sheen.filter(ImageFilter.GaussianBlur(S * 0.02))
    inside = Image.new("L", (S, S), 0)
    ImageDraw.Draw(inside).ellipse([c - R, c - R, c + R, c + R], fill=255)
    white = Image.new("RGBA", (S, S), (255, 255, 255, 0))
    white.putalpha(ImageChops.multiply(sheen, inside))
    img.alpha_composite(white)
    d = ImageDraw.Draw(img)
    rust, cream = hex_rgb(t["accent"]), hex_rgb(t["surface"])
    disc(0.17 * S, fill=rgba(rust))
    disc(0.135 * S, fill=rgba(MUSTARD))
    disc(0.12 * S, fill=rgba(rust))
    d.pieslice([c - 0.12 * S, c - 0.12 * S, c + 0.12 * S, c + 0.12 * S], 20, 160, fill=rgba(mix(rust, (0, 0, 0), 0.25)))
    disc(0.06 * S, outline=rgba(cream), width=int(0.004 * S))
    disc(0.012 * S, fill=(0, 0, 0, 0))  # 轴孔：透明
    return downsample(img, (size, size))


def vinyl_preview(m: Dict[str, object], bg: Image.Image, tex: Image.Image, deco: Image.Image,
                  disc_img: Image.Image) -> Image.Image:
    t = m["tokens"]  # type: ignore[index]  # 浅色模式
    a = m["assets"]  # type: ignore[index]
    scr = Screen(t["background"])
    scr.backdrop(bg, a["background"].get("focus", [0.5, 0.5]), a["background"].get("opacity", 1.0))
    scr.texture(tex, a["texture"].get("opacity", 1.0))
    fg, sec = hex_rgb(t["textPrimary"]), hex_rgb(t["textSecondary"])
    scr.overlay(downsample(deco, (280 * SS, 280 * SS)), -46, 58, 0.9)
    status_bar(scr, fg)
    scr.rrect(296, 66, 344, 72, 3, fill=rgba(sec, 0.7))
    D, cx, cy = 531, 320.0, 452.0
    scr.shadow((cx - 0.49 * D, cy - 0.49 * D, cx + 0.49 * D, cy + 0.49 * D), 0,
               number_token(t, "shadowRadius") * PT * 0.5, number_token(t, "shadowOpacity"), 8, circle=True)
    scr.overlay(downsample(disc_img, (D * SS, D * SS)), cx - D / 2, cy - D / 2)
    lr = 0.155 * D  # 唱片标签处放抽象封面占位
    label = cover_placeholder(int(2 * lr * SS), (47, 111, 106), MUSTARD, hex_rgb(t["accent"]), (255, 255, 255))
    scr.overlay(round_mask(label, 0, circle=True), cx - lr, cy - lr)
    scr.circle(cx, cy, 6, fill=(196, 188, 176, 255))
    scr.circle(cx, cy, 2.5, fill=(120, 112, 102, 255))
    metal_light, metal_mid, metal_dark = (216, 208, 196, 255), (179, 170, 157, 255), (125, 116, 104, 255)
    px, py = 548.0, 214.0  # 唱臂
    scr.rrect(536, 150, 560, 196, 6, fill=metal_dark)
    scr.line([(px, py), (540, 470), (497, 553)], metal_mid, 9)
    scr.circle(px, py, 30, fill=metal_light, outline=metal_dark, width=3)
    scr.circle(px, py, 11, fill=metal_dark)
    vx, vy = 497 - 540, 553 - 470
    n = math.hypot(vx, vy)
    vx, vy = vx / n, vy / n
    qx, qy = -vy, vx
    ex, ey = 497.0, 553.0
    scr.poly([(ex - qx * 11, ey - qy * 11), (ex + qx * 11, ey + qy * 11),
              (ex + vx * 34 + qx * 11, ey + vy * 34 + qy * 11), (ex + vx * 34 - qx * 11, ey + vy * 34 - qy * 11)],
             metal_dark)
    title_bars(scr, t, 788, centered=True)
    now_playing_controls(scr, t, 48, 592, 904, 1016, 1128, 1240)
    return scr.finish()


def make_vinyl(m: Dict[str, object]) -> Dict[str, bytes]:
    t = m["tokens"]  # type: ignore[index]
    a = m["assets"]  # type: ignore[index]
    bg = vinyl_background(t, a["background"].get("focus", [0.5, 0.5]))
    tex = paper_texture(512, seed=2202)
    deco = vinyl_decoration(t)
    disc_img = vinyl_disc(t)
    return {
        a["background"]["path"]: webp_bytes(bg),
        a["texture"]["path"]: png_bytes(tex, quantize_over=300 * 1024),
        a["decoration"]["path"]: png_bytes(deco, quantize_over=300 * 1024),
        a["vinylDisc"]["path"]: png_bytes(disc_img, quantize_over=300 * 1024),
        a["preview"]: webp_bytes(vinyl_preview(m, bg, tex, deco, disc_img)),
    }


# ---------------------------------------------------------------------------
THEMES: List[Tuple[str, Callable[[Dict[str, object]], Dict[str, bytes]]]] = [("Noir", make_noir), ("Vinyl", make_vinyl)]


def main() -> int:
    themekit.ensure_utf8_stdio()
    if not features.check("webp"):
        print("当前 Pillow 不支持 WebP，无法生成示例背景图。", file=sys.stderr)
        return 2
    over_budget = 0
    for name, maker in THEMES:
        theme_dir = os.path.join(EXAMPLES_DIR, name)
        with open(os.path.join(theme_dir, "manifest.json"), "rb") as fh:
            manifest = json.loads(fh.read().decode("utf-8"))
        files = maker(manifest)
        os.makedirs(os.path.join(theme_dir, "assets"), exist_ok=True)
        print("%s：" % name)
        for rel in sorted(files):
            data = files[rel]
            with open(os.path.join(theme_dir, rel), "wb") as fh:
                fh.write(data)
            fmt = themekit.sniff_image(data) or "?"
            w, h = themekit.image_dimensions(data, fmt)
            flag = ""
            if len(data) > SIZE_BUDGET:
                over_budget += 1
                flag = "  超过 %s" % themekit.format_bytes(SIZE_BUDGET)
            print("  %-24s %-5s %4d×%-4d %9s%s" % (rel, fmt, w, h, themekit.format_bytes(len(data)), flag))
        stale = sorted(set("assets/" + f for f in os.listdir(os.path.join(theme_dir, "assets"))) - set(files))
        stale = [s for s in stale if not os.path.basename(s).startswith(".")]
        if stale:
            print("  注意：assets/ 里还有本脚本没有生成的文件：%s" % ", ".join(stale))
    return 1 if over_budget else 0


if __name__ == "__main__":
    sys.exit(main())
