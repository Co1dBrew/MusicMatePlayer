#!/usr/bin/env python3
"""生成 MusicMate 的 App 图标：4 款（default / noir / vinyl / neon）× 浅色 / 深色 / 着色三种外观，
以及 App 内图标选择器用的缩略图（运行时取不到 appiconset 里的图片）。

品牌符号“均衡器 M”：五根圆角竖条，高度依次为高、中、低、中、高，顶边连起来是字母 M 的轮廓；
中间短条上方一颗圆点（“Mate”）。四款共用这个符号，只换配色与材质：
  default  靛蓝 → 青绿渐变底，奶白竖条，琥珀圆点（哑光）
  noir     炭黑底，香槟金竖条与圆点（金属渐变）
  vinyl    米色纸底上的黑胶唱片，符号印在芥末黄标签上，圆点就是唱片中心孔
  neon     深紫夜色底，青 → 紫渐变的发光灯管竖条，柠檬绿圆点
不含任何商标；刻意避开“粉红渐变 + 白色音符”的组合，避免被误认为 Apple Music 官方客户端。

外观约定（iOS 18 起）：
  浅色  1024² 不透明 RGB（主图标不能带透明）
  深色  1024² RGBA 透明底（系统垫深色背景），前景提亮
  着色  1024² 灰度（R=G=B）黑底；系统按亮度上色，越亮着色越明显

用法（仓库根目录）：python3 tools/gen_app_icons.py [--contact-sheet /tmp/icons.png]
输出（覆盖写入，并删除图标目录里不再引用的旧 PNG）：
  MusicMate/Resources/Assets.xcassets/AppIcon.appiconset/                    默认（主图标）
  MusicMate/Resources/Assets.xcassets/AppIcon-{Noir,Vinyl,Neon}.appiconset/  备用图标
  MusicMate/Resources/Assets.xcassets/IconPreviews/IconPreview-<id>.imageset/  240² 缩略图
备用图标名须与 App target 的 ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES、AppIconOption.presets 一致。
依赖：Pillow。
"""

from __future__ import annotations

import argparse
import json
import math
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageOps

ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / "MusicMate" / "Resources" / "Assets.xcassets"

OUT = 1024  # 输出边长
SS = 2  # 超采样倍数：先画 2048² 再缩小，边缘更平滑
S = OUT * SS
PREVIEW = 240

ICON_SETS = {"default": "AppIcon", "noir": "AppIcon-Noir", "vinyl": "AppIcon-Vinyl", "neon": "AppIcon-Neon"}
APPEARANCES = ("light", "dark", "tinted")

# 品牌符号几何（设计单位 = 1024 画布像素，相对符号中心）
BAR_W, BAR_GAP = 92, 35
BAR_HEIGHTS = (470, 330, 200, 330, 470)  # 外高内低：顶边连成 M
BAR_BOTTOM = 235
DOT_R, DOT_GAP = 46, 34
DOT_Y = BAR_BOTTOM - BAR_HEIGHTS[2] - DOT_GAP - DOT_R  # 圆点圆心（-45）
GLYPH_CENTER = (512, 505)  # 略高于几何中心（视觉居中）
GLYPH_TOP = GLYPH_CENTER[1] + BAR_BOTTOM - max(BAR_HEIGHTS)
GLYPH_BOTTOM = GLYPH_CENTER[1] + BAR_BOTTOM
DOT_TOP = GLYPH_CENTER[1] + DOT_Y - DOT_R
DOT_BOTTOM = GLYPH_CENTER[1] + DOT_Y + DOT_R


def rgba(value: str, alpha: int = 255) -> tuple[int, int, int, int]:
    value = value.lstrip("#")
    return (int(value[0:2], 16), int(value[2:4], 16), int(value[4:6], 16), alpha)


def px(value: float) -> int:
    """设计单位 → 画布像素。"""
    return round(value * SS)


def blank() -> Image.Image:
    return Image.new("RGBA", (S, S), (0, 0, 0, 0))


def over(base: Image.Image, top: Image.Image) -> Image.Image:
    return Image.alpha_composite(base, top)


def lerp(stops, t: float):
    t = min(max(t, 0.0), 1.0)
    for (t0, c0), (t1, c1) in zip(stops, stops[1:]):
        if t <= t1:
            k = 0.0 if t1 == t0 else (t - t0) / (t1 - t0)
            return tuple(round(a + (b - a) * k) for a, b in zip(c0, c1))
    return stops[-1][1]


def linear(stops, angle: float = 0, top: float = 0, bottom: float = OUT) -> Image.Image:
    """多段线性渐变（S×S RGBA）。不旋转时 stops 的 0…1 对应设计坐标 top…bottom（之外取端点色）；
    angle 为逆时针旋转角（45 = 左上 → 右下），此时 stops 铺满整张画布的对角线。"""
    side = math.ceil(S * math.sqrt(2)) + 8 if angle else S
    img = Image.new("RGBA", (side, side))
    draw = ImageDraw.Draw(img)
    for y in range(side):
        t = y / (side - 1) if angle else (y / SS - top) / (bottom - top)
        draw.line([(0, y), (side, y)], fill=lerp(stops, t))
    if angle:
        img = img.rotate(angle, resample=Image.Resampling.BICUBIC)
        offset = (side - S) // 2
        img = img.crop((offset, offset, offset + S, offset + S))
    return img


_FALLOFF: Image.Image | None = None


def falloff() -> Image.Image:
    """256² 径向渐变：中心 0 → 半径 128 处及以外 255。"""
    global _FALLOFF
    if _FALLOFF is None:
        img = Image.new("L", (256, 256), 255)
        draw = ImageDraw.Draw(img)
        for r in range(128, 0, -1):
            draw.ellipse([128 - r, 128 - r, 128 + r, 128 + r], fill=round(255 * r / 128))
        _FALLOFF = img
    return _FALLOFF


def radial(center, radius: float, inner, outer) -> Image.Image:
    """径向渐变（S×S RGBA）：center 处为 inner，半径 radius 及以外为 outer。设计单位。"""
    size = px(radius * 2)
    mask = Image.new("L", (S, S), 255)
    mask.paste(falloff().resize((size, size), Image.Resampling.BICUBIC), (px(center[0] - radius), px(center[1] - radius)))
    return Image.composite(Image.new("RGBA", (S, S), outer), Image.new("RGBA", (S, S), inner), mask)


def tint(fill, mask: Image.Image) -> Image.Image:
    """以 mask 为透明度的图层；fill 为颜色或 S×S RGBA 图。"""
    img = Image.new("RGBA", (S, S), fill) if isinstance(fill, tuple) else fill.copy()
    img.putalpha(ImageChops.multiply(img.getchannel("A"), mask))
    return img


def blurred(mask: Image.Image, radius: float, gain: float = 1.0, offset=(0, 0)) -> Image.Image:
    out = mask.filter(ImageFilter.GaussianBlur(px(radius)))
    if offset != (0, 0):
        out = ImageChops.offset(out, px(offset[0]), px(offset[1]))
    if gain != 1.0:
        out = out.point(lambda v: min(255, round(v * gain)))
    return out


def circle(cx: float, cy: float, r: float, width: float | None = None) -> Image.Image:
    mask = Image.new("L", (S, S), 0)
    box = [px(cx - r), px(cy - r), px(cx + r), px(cy + r)]
    draw = ImageDraw.Draw(mask)
    if width is None:
        draw.ellipse(box, fill=255)
    else:
        draw.ellipse(box, outline=255, width=max(1, px(width)))
    return mask


def glyph(center=GLYPH_CENTER, scale: float = 1.0, inset: float = 0.0):
    """品牌符号：返回（竖条蒙版, 圆点蒙版），L 模式 S×S。inset 把每个形状向内收（霓虹灯管的亮芯用）。"""
    bars, dot = Image.new("L", (S, S), 0), Image.new("L", (S, S), 0)
    cx, cy = center
    total = len(BAR_HEIGHTS) * BAR_W + (len(BAR_HEIGHTS) - 1) * BAR_GAP

    def box(x0, y0, x1, y1):
        return [px(cx + (x0 + inset) * scale), px(cy + (y0 + inset) * scale),
                px(cx + (x1 - inset) * scale), px(cy + (y1 - inset) * scale)]

    draw = ImageDraw.Draw(bars)
    for i, height in enumerate(BAR_HEIGHTS):
        x0 = -total / 2 + i * (BAR_W + BAR_GAP)
        draw.rounded_rectangle(box(x0, BAR_BOTTOM - height, x0 + BAR_W, BAR_BOTTOM),
                               radius=px((BAR_W / 2 - inset) * scale), fill=255)
    ImageDraw.Draw(dot).ellipse(box(-DOT_R, DOT_Y - DOT_R, DOT_R, DOT_Y + DOT_R), fill=255)
    return bars, dot


# MARK: 四款图标（dark=True 为深色外观：透明底、前景提亮）

AMBER = [(0, rgba("#FFD36B")), (1, rgba("#FF9E1F"))]
GOLD = [(0, rgba("#FFF3CC")), (0.2, rgba("#EDC97A")), (0.52, rgba("#B98A3B")), (0.76, rgba("#E6C477")), (1, rgba("#9A6F2A"))]
MUSTARD = [(0, rgba("#F6C25A")), (1, rgba("#D88E2A"))]


def default_icon(dark: bool) -> Image.Image:
    bars, dot = glyph()
    if dark:
        img = blank()
        bar_stops = [(0, rgba("#7AF7E4")), (1, rgba("#3A8CF0"))]
    else:
        img = linear([(0, rgba("#27318F")), (0.55, rgba("#1E6CA8")), (1, rgba("#16B9A7"))], angle=45)
        img = over(img, radial((300, 230), 640, rgba("#FFFFFF", 52), rgba("#FFFFFF", 0)))
        img = over(img, tint(rgba("#0A1238"), blurred(ImageChops.lighter(bars, dot), 22, gain=0.4, offset=(0, 16))))
        bar_stops = [(0, rgba("#FFFDF6")), (1, rgba("#F2DFBA"))]
    img = over(img, tint(linear(bar_stops, top=GLYPH_TOP, bottom=GLYPH_BOTTOM), bars))
    return over(img, tint(linear(AMBER, top=DOT_TOP, bottom=DOT_BOTTOM), dot))


def noir_icon(dark: bool) -> Image.Image:
    bars, dot = glyph()
    if dark:
        img = blank()
    else:
        img = radial((512, 360), 820, rgba("#3A3A40"), rgba("#08080A"))
        img = over(img, linear([(0, rgba("#FFFFFF", 0)), (0.5, rgba("#FFFFFF", 16)), (1, rgba("#FFFFFF", 0))], angle=30))
        img = over(img, tint(rgba("#000000"), blurred(ImageChops.lighter(bars, dot), 26, gain=0.6, offset=(0, 18))))
    img = over(img, tint(linear(GOLD, top=GLYPH_TOP, bottom=GLYPH_BOTTOM), bars))
    return over(img, tint(linear(GOLD, top=DOT_TOP, bottom=DOT_BOTTOM), dot))


def vinyl_icon(dark: bool) -> Image.Image:
    cx = cy = 512
    if dark:
        background = blank()
        disc_color, grooves, sheen_gain = rgba("#2D2D31"), (rgba("#3B3B40"), rgba("#333338")), 0.12
    else:
        background = linear([(0, rgba("#F6EDDA")), (1, rgba("#E2CFAA"))])
        disc_color, grooves, sheen_gain = rgba("#141414"), (rgba("#252525"), rgba("#1C1C1C")), 0.2
    disc = circle(cx, cy, 430)
    img = background
    if not dark:
        img = over(img, tint(rgba("#5B4421"), blurred(disc, 28, gain=0.35, offset=(0, 18))))
    img = over(img, tint(disc_color, disc))
    rings = blank()
    draw = ImageDraw.Draw(rings)
    for i, r in enumerate(range(186, 424, 7)):
        draw.ellipse([px(cx - r), px(cy - r), px(cx + r), px(cy + r)], outline=grooves[i % 2], width=px(1.5))
    img = over(img, rings)
    sheen = Image.new("L", (S, S), 0)
    sheen_draw = ImageDraw.Draw(sheen)
    for start in (200, 20):
        sheen_draw.pieslice([px(cx - 430), px(cy - 430), px(cx + 430), px(cy + 430)], start, start + 36, fill=255)
    img = over(img, tint(rgba("#FFFFFF"), ImageChops.multiply(blurred(sheen, 18, gain=sheen_gain), disc)))
    img = over(img, tint(linear(MUSTARD, top=cy - 172, bottom=cy + 172), circle(cx, cy, 172)))
    img = over(img, tint(rgba("#B4741E"), circle(cx, cy, 171, width=3)))
    scale = 0.34
    bars, hole = glyph(center=(cx, cy - DOT_Y * scale), scale=scale)
    img = over(img, tint(rgba("#211A10"), bars))
    # 符号的圆点就是唱片中心孔：透出底色（深色外观为透明）
    return Image.composite(background, img, hole)


def neon_icon(dark: bool) -> Image.Image:
    bars, dot = glyph()
    core = ImageChops.lighter(*glyph(inset=30))
    if dark:
        img = blank()
    else:
        img = linear([(0, rgba("#1C0F4D")), (1, rgba("#05031A"))])
        img = over(img, radial((512, 540), 600, rgba("#6B3BFF", 96), rgba("#6B3BFF", 0)))
    img = over(img, tint(rgba("#7B4DFF"), blurred(bars, 70, gain=0.9)))
    img = over(img, tint(rgba("#2BE3FF"), blurred(bars, 24, gain=0.95)))
    img = over(img, tint(rgba("#C8FF3F"), blurred(dot, 34)))
    img = over(img, tint(linear([(0, rgba("#86F9FF")), (1, rgba("#A779FF"))], top=GLYPH_TOP, bottom=GLYPH_BOTTOM), bars))
    img = over(img, tint(rgba("#DBFF70"), dot))
    return over(img, tint(rgba("#FFFFFF"), blurred(core, 5, gain=0.6)))


RENDERERS = {"default": default_icon, "noir": noir_icon, "vinyl": vinyl_icon, "neon": neon_icon}


def tinted(dark_image: Image.Image) -> Image.Image:
    """着色外观：深色外观铺在黑底上取亮度，拉伸到满亮度范围（系统按亮度上色）。"""
    gray = Image.alpha_composite(Image.new("RGBA", dark_image.size, (0, 0, 0, 255)), dark_image).convert("L")
    gray = ImageOps.autocontrast(gray)
    return Image.merge("RGB", (gray, gray, gray))


def render(icon_id: str) -> dict[str, Image.Image]:
    light = RENDERERS[icon_id](dark=False).convert("RGB")
    dark = RENDERERS[icon_id](dark=True)
    images = {"light": light, "dark": dark, "tinted": tinted(dark)}
    return {key: img.resize((OUT, OUT), Image.Resampling.LANCZOS) for key, img in images.items()}


# MARK: 写入 asset catalog

def write_json(path: Path, payload) -> None:
    text = json.dumps(payload, indent=2, ensure_ascii=False).replace('": ', '" : ')
    path.write_text(text + "\n", encoding="utf-8")


INFO = {"author": "xcode", "version": 1}


def save_icon_set(icon_id: str, images: dict[str, Image.Image]) -> None:
    set_name = ICON_SETS[icon_id]
    folder = ASSETS / f"{set_name}.appiconset"
    folder.mkdir(parents=True, exist_ok=True)
    entries, keep = [], set()
    for appearance in APPEARANCES:
        filename = f"{set_name}-{appearance}.png"
        images[appearance].save(folder / filename, optimize=True)
        keep.add(filename)
        entry = {"filename": filename, "idiom": "universal", "platform": "ios", "size": "1024x1024"}
        if appearance != "light":
            entry = {"appearances": [{"appearance": "luminosity", "value": appearance}], **entry}
        entries.append(entry)
    for stale in folder.glob("*.png"):
        if stale.name not in keep:
            stale.unlink()
    write_json(folder / "Contents.json", {"images": entries, "info": INFO})


def save_preview(icon_id: str, light: Image.Image) -> None:
    group = ASSETS / "IconPreviews"
    group.mkdir(parents=True, exist_ok=True)
    write_json(group / "Contents.json", {"info": INFO})
    name = f"IconPreview-{icon_id}"
    folder = group / f"{name}.imageset"
    folder.mkdir(parents=True, exist_ok=True)
    light.resize((PREVIEW, PREVIEW), Image.Resampling.LANCZOS).save(folder / f"{name}.png", optimize=True)
    write_json(folder / "Contents.json", {"images": [{"filename": f"{name}.png", "idiom": "universal"}], "info": INFO})


def contact_sheet(rendered: dict[str, dict[str, Image.Image]], path: Path) -> None:
    """审稿用：列 = 四款，行 = 浅色 / 深色（垫系统深色底）/ 着色，套圆角。"""
    cell, pad = 220, 24
    sheet = Image.new("RGB", (len(rendered) * (cell + pad) + pad, len(APPEARANCES) * (cell + pad) + pad), (128, 128, 128))
    corner = Image.new("L", (cell, cell), 0)
    ImageDraw.Draw(corner).rounded_rectangle([0, 0, cell - 1, cell - 1], radius=round(cell * 0.2237), fill=255)
    system_dark = Image.new("RGBA", (cell, cell), (28, 28, 30, 255))
    for col, images in enumerate(rendered.values()):
        for row, appearance in enumerate(APPEARANCES):
            img = images[appearance].resize((cell, cell), Image.Resampling.LANCZOS).convert("RGBA")
            if appearance == "dark":
                img = Image.alpha_composite(system_dark, img)
            sheet.paste(img.convert("RGB"), (pad + col * (cell + pad), pad + row * (cell + pad)), corner)
    sheet.save(path)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--contact-sheet", type=Path, help="另存一张审稿用的总览图")
    args = parser.parse_args()
    rendered = {}
    for icon_id in ICON_SETS:
        images = render(icon_id)
        save_icon_set(icon_id, images)
        save_preview(icon_id, images["light"])
        rendered[icon_id] = images
        print(f"{icon_id}: {', '.join(f'{k} {v.mode} {v.size[0]}²' for k, v in images.items())}")
    if args.contact_sheet:
        contact_sheet(rendered, args.contact_sheet)
        print(f"contact sheet: {args.contact_sheet}")


if __name__ == "__main__":
    main()
