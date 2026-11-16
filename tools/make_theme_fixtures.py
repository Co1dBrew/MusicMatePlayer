#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
生成主题导入的手工验收 / E2E 夹具到 ThemeSpec/fixtures/，并可逐个核对校验结果是否符合预期。

用法：
  python3 tools/make_theme_fixtures.py [--out 目录] [--with-oversize] [--verify]

- 每个夹具只制造一个问题。文件名前缀：valid- 有效；warn- 可导入但有警告；err- 拒绝导入。
  预期的错误码 / 警告码都写在下面的 FIXTURES 表里，同一张表用来生成 README.md、expected.json，也用于 --verify。
- 夹具里的图片全部由程序生成（抽象色块、同心圆、噪点），没有真实专辑封面或商标。
- 超过 20 MB 的“超大包”默认不生成，加 --with-oversize 才生成（约 22 MB；已写进本目录的 .gitignore，不要提交）。
- --verify：对每个夹具运行 validate_theme.py --json，核对退出码，以及错误码、警告码集合是否与预期完全一致。
- 可复现：随机数用固定种子，ZIP 时间戳固定，同一环境多次运行输出逐字节相同。

退出码：0 全部生成（加 --verify 时全部符合预期）；1 有夹具与预期不符；2 用法错误或读写失败。
"""

from __future__ import annotations

import argparse
import functools
import io
import json
import os
import random
import stat
import struct
import subprocess
import sys
import zipfile
import zlib
from typing import Any, Callable, Dict, List, Optional, Sequence, Tuple

TOOLS_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, TOOLS_DIR)  # 用 python3 -I 运行时也能找到 themekit

import themekit  # noqa: E402
from PIL import Image, ImageDraw  # noqa: E402

REPO_ROOT = os.path.dirname(TOOLS_DIR)
DEFAULT_OUT = os.path.join(REPO_ROOT, "ThemeSpec", "fixtures")
NOIR_DIR = os.path.join(REPO_ROOT, "ThemeSpec", "examples", "Noir")
VALIDATOR = os.path.join(TOOLS_DIR, "validate_theme.py")
OVERSIZE_NAME = "err-archive-too-large.mtheme"
ZIP_PASSWORD = b"fixture"


class FixtureError(Exception):
    pass


# ---------------------------------------------------------------------------
# 基础主题：深色、classic、Noir 配色，只带一张程序生成的预览图
# ---------------------------------------------------------------------------
BASE_TOKENS = {
    "background": "#0E1016",
    "surface": "#1C202B",
    "textPrimary": "#FFFFFF",
    "textSecondary": "#A7AFC1",
    "accent": "#C7A56C",
    "onAccent": "#14110B",
}
LOW_CONTRAST_LIGHT = {  # 浅色：正文、次级文字、强调色都几乎和背景一样亮
    "background": "#F4F4F4",
    "surface": "#FFFFFF",
    "textPrimary": "#C8C8C8",
    "textSecondary": "#D0D0D0",
    "accent": "#FFD84D",
}
LOW_CONTRAST_DARK = {  # 深色：正文、次级文字、强调色都几乎和背景一样暗
    "background": "#141414",
    "surface": "#1E1E1E",
    "textPrimary": "#3A3A3A",
    "textSecondary": "#333333",
    "accent": "#2B2B6B",
}


def manifest(slug: str, title: str, **changes: Any) -> Dict[str, Any]:
    m: Dict[str, Any] = {
        "schemaVersion": 1,
        "id": "com.example.fixture." + slug,
        "name": "夹具：" + title,
        "author": "MusicMate 验收夹具",
        "description": "主题导入验收用的夹具（%s）。" % title,
        "version": "1.0.0",
        "minAppVersion": "1.0.0",
        "layoutId": "classic",
        "appearance": "dark",
        "tokens": dict(BASE_TOKENS),
        "assets": {"preview": "assets/preview.png"},
        "suggestedAppIconId": "noir",
    }
    m.update(changes)
    return m


def json_bytes(m: Dict[str, Any]) -> bytes:
    return (json.dumps(m, ensure_ascii=False, indent=2) + "\n").encode("utf-8")


# ---------------------------------------------------------------------------
# 图片（全部是抽象图形）
# ---------------------------------------------------------------------------
def _rgb(value: str) -> Tuple[int, int, int]:
    v = value.lstrip("#")
    return int(v[0:2], 16), int(v[2:4], 16), int(v[4:6], 16)


def _png(img: Image.Image, **kw: Any) -> bytes:
    buf = io.BytesIO()
    img.save(buf, "PNG", **kw)
    return buf.getvalue()


def mock_preview(t: Dict[str, str]) -> bytes:
    """180×390 的“正在播放”示意图：封面位置是抽象占位色块，文字用色条代替。"""
    w, h, k = 180, 390, 2
    img = Image.new("RGB", (w * k, h * k), _rgb(t["background"]))
    d = ImageDraw.Draw(img)

    def box(x0: float, y0: float, x1: float, y1: float, color: str, r: float = 0) -> None:
        d.rounded_rectangle([x0 * k, y0 * k, x1 * k, y1 * k], radius=int(r * k), fill=_rgb(color))

    def dot(cx: float, cy: float, r: float, color: str) -> None:
        d.ellipse([(cx - r) * k, (cy - r) * k, (cx + r) * k, (cy + r) * k], fill=_rgb(color))

    def tri(pts: Sequence[Tuple[float, float]], color: str) -> None:
        d.polygon([(x * k, y * k) for x, y in pts], fill=_rgb(color))

    box(22, 64, 158, 200, t["surface"], 10)                      # 封面占位
    dot(116, 112, 30, t["accent"])
    box(34, 160, 104, 168, t["textSecondary"], 4)
    box(22, 222, 130, 232, t["textPrimary"], 5)                  # 标题
    box(22, 240, 96, 247, t["textSecondary"], 3.5)               # 艺人
    box(22, 270, 158, 273, t["textSecondary"], 1.5)              # 进度条
    box(22, 270, 72, 273, t["accent"], 1.5)
    dot(90, 318, 18, t["accent"])                                # 播放 / 暂停
    box(84, 310, 88, 326, t.get("onAccent", t["background"]), 1)
    box(92, 310, 96, 326, t.get("onAccent", t["background"]), 1)
    tri([(42, 318), (52, 311), (52, 325)], t["textPrimary"])      # 上一首（尖朝左）/ 下一首（尖朝右），只用三角形
    tri([(138, 318), (128, 311), (128, 325)], t["textPrimary"])
    return _png(img.resize((w, h), Image.Resampling.LANCZOS), optimize=True)


@functools.lru_cache(maxsize=None)
def base_preview() -> bytes:
    return mock_preview(BASE_TOKENS)


@functools.lru_cache(maxsize=None)
def tiny_png() -> bytes:
    return _png(Image.new("RGB", (8, 8), _rgb(BASE_TOKENS["accent"])), optimize=True)


def oversize_png() -> bytes:
    """5000×5000 的 1 位同心圆图：像素数超限，但文件只有几十 KB。"""
    img = Image.new("1", (5000, 5000), 0)
    d = ImageDraw.Draw(img)
    for i in range(12):
        r = 200 + i * 190
        d.ellipse([2500 - r, 2500 - r, 2500 + r, 2500 + r], outline=1, width=40)
    return _png(img, optimize=True)


def noise_png(side: int, seed: int) -> bytes:
    """随机噪点 PNG：几乎不可压缩，用来把包体撑过 20 MB。"""
    rng = random.Random(seed)
    img = Image.frombytes("RGB", (side, side), rng.randbytes(side * side * 3))
    return _png(img, compress_level=1)


# ---------------------------------------------------------------------------
# 最小 ZIP 写入器：能写出 zipfile 模块不会写的条目（符号链接、ZipCrypto 加密、任意文件名、目录条目）
# ---------------------------------------------------------------------------
def _crc_table() -> List[int]:
    table = []
    for n in range(256):
        c = n
        for _ in range(8):
            c = (c >> 1) ^ 0xEDB88320 if c & 1 else c >> 1
        table.append(c)
    return table


_CRC_TABLE = _crc_table()


class ZipCrypto(object):
    """传统 PKWARE 加密（ZipCrypto），只用来制造“加密条目”夹具。"""

    def __init__(self, password: bytes) -> None:
        self.k0, self.k1, self.k2 = 0x12345678, 0x23456789, 0x34567890
        for b in password:
            self._update(b)

    def _update(self, b: int) -> None:
        self.k0 = (self.k0 >> 8) ^ _CRC_TABLE[(self.k0 ^ b) & 0xFF]
        self.k1 = ((self.k1 + (self.k0 & 0xFF)) * 134775813 + 1) & 0xFFFFFFFF
        self.k2 = (self.k2 >> 8) ^ _CRC_TABLE[(self.k2 ^ (self.k1 >> 24)) & 0xFF]

    def encrypt(self, data: bytes) -> bytes:
        out = bytearray()
        for p in data:
            t = (self.k2 | 2) & 0xFFFF
            out.append(p ^ (((t * (t ^ 1)) >> 8) & 0xFF))
            self._update(p)
        return bytes(out)


def _deflate(data: bytes) -> bytes:
    co = zlib.compressobj(9, zlib.DEFLATED, -zlib.MAX_WBITS)
    return co.compress(data) + co.flush()


class RawZip(object):
    DOS_TIME, DOS_DATE = 0, (1 << 5) | 1  # 1980-01-01 00:00:00，与 package_theme.py 一致
    MODES = {"file": stat.S_IFREG | 0o644, "dir": stat.S_IFDIR | 0o755, "symlink": stat.S_IFLNK | 0o777}

    def __init__(self) -> None:
        self.body = bytearray()
        self.central = bytearray()
        self.count = 0

    def add(self, name: str, data: bytes = b"", kind: str = "file", deflate: bool = True,
            password: Optional[bytes] = None, seed: int = 0) -> "RawZip":
        raw = name.encode("utf-8")
        flags = 0x800 if any(ord(c) > 0x7F for c in name) else 0
        external = (self.MODES[kind] << 16) | (0x10 if kind == "dir" else 0)
        crc = zlib.crc32(data) & 0xFFFFFFFF
        method = 8 if deflate and kind == "file" else 0
        payload = _deflate(data) if method == 8 else data
        if password is not None:  # 12 字节加密头：11 字节随机 + CRC 最高字节
            payload = ZipCrypto(password).encrypt(random.Random(seed).randbytes(11) + bytes([crc >> 24]) + payload)
            flags |= 0x1
        offset = len(self.body)
        self.body += struct.pack("<IHHHHHIIIHH", 0x04034B50, 20, flags, method, self.DOS_TIME, self.DOS_DATE,
                                 crc, len(payload), len(data), len(raw), 0) + raw + payload
        self.central += struct.pack("<IHHHHHHIIIHHHHHII", 0x02014B50, (3 << 8) | 20, 20, flags, method,
                                    self.DOS_TIME, self.DOS_DATE, crc, len(payload), len(data), len(raw),
                                    0, 0, 0, 0, external, offset) + raw
        self.count += 1
        return self

    def finish(self) -> bytes:
        eocd = struct.pack("<IHHHHIIH", 0x06054B50, 0, 0, self.count, self.count, len(self.central),
                           len(self.body), 0)
        return bytes(self.body + self.central + eocd)


def base_zip(m: Dict[str, Any]) -> RawZip:
    return RawZip().add("manifest.json", json_bytes(m)).add("assets/preview.png", base_preview())


def pack(m: Any, extra: Optional[Dict[str, bytes]] = None, preview: Optional[bytes] = None) -> bytes:
    """用 package_theme.py 同一套打包函数（themekit.build_archive）打一个普通的包。"""
    files = {"manifest.json": m if isinstance(m, bytes) else json_bytes(m),
             "assets/preview.png": preview if preview is not None else base_preview()}
    files.update(extra or {})
    return themekit.build_archive(files)


# ---------------------------------------------------------------------------
# 各夹具的构造
# ---------------------------------------------------------------------------
@functools.lru_cache(maxsize=None)
def noir_package() -> bytes:
    rep, files = themekit.validate_directory(NOIR_DIR)
    if not rep.ok or files is None:
        raise FixtureError("示例主题 Noir 没有通过校验（%s），请先运行 python3 tools/gen_example_assets.py。"
                           % ", ".join(rep.error_codes()))
    return themekit.build_archive(files)


def fx_wrapped() -> bytes:
    apple_double = struct.pack(">II16sH", 0x00051607, 0x00020000, b"Mac OS X        ", 0)
    m = manifest("wrapped-folder", "外层文件夹")
    return (RawZip()
            .add("Wrapped/", kind="dir")
            .add("Wrapped/.DS_Store", b"\x00\x00\x00\x01Bud1" + bytes(2048))
            .add("Wrapped/assets/", kind="dir")
            .add("Wrapped/assets/preview.png", base_preview())
            .add("Wrapped/manifest.json", json_bytes(m))
            .add("__MACOSX/", kind="dir")
            .add("__MACOSX/Wrapped/", kind="dir")
            .add("__MACOSX/Wrapped/._manifest.json", apple_double)
            .finish())


def fx_low_contrast() -> bytes:
    m = manifest("low-contrast", "低对比度", appearance="auto", tokens=dict(LOW_CONTRAST_LIGHT),
                 darkTokens=dict(LOW_CONTRAST_DARK), suggestedAppIconId="default")
    return pack(m, preview=mock_preview(LOW_CONTRAST_LIGHT))


def fx_truncated() -> bytes:
    blob = noir_package()
    return blob[:int(len(blob) * 0.6)]


def fx_path_traversal() -> bytes:
    return base_zip(manifest("path-traversal", "路径穿越")).add("../evil.png", tiny_png()).finish()


def fx_symlink() -> bytes:
    return (base_zip(manifest("symlink", "符号链接"))
            .add("assets/link.png", b"/etc/passwd", kind="symlink").finish())


def fx_zip_bomb() -> bytes:
    data = b"\x89PNG\r\n\x1a\n" + bytes(32 * themekit.MB - 8)
    blob = base_zip(manifest("zip-bomb", "压缩炸弹")).add("assets/bomb.png", data).finish()
    assert len(blob) * themekit.ZIP_BOMB_RATIO < len(data), "zip bomb 夹具的压缩比不够高"
    return blob


def fx_expanded_too_large() -> bytes:
    z = base_zip(manifest("expanded-too-large", "展开过大"))
    layer = b"\x89PNG\r\n\x1a\n" + bytes(900000 - 8)  # 单个 < 1 MB，不触发 zip bomb；72 个累计约 61.8 MB
    for i in range(72):
        z.add("assets/layer-%02d.png" % i, layer)
    return z.finish()


def fx_too_many_entries() -> bytes:
    z = base_zip(manifest("too-many-entries", "条目过多"))
    for i in range(298):
        z.add("assets/dot-%03d.png" % i, tiny_png())
    return z.finish()


def fx_encrypted() -> bytes:
    blob = (base_zip(manifest("encrypted-entry", "加密条目"))
            .add("assets/extra.png", tiny_png(), password=ZIP_PASSWORD, seed=3303).finish())
    with zipfile.ZipFile(io.BytesIO(blob)) as zf:  # 自检：确实是能用密码解开的 ZipCrypto 条目
        assert zf.read("assets/extra.png", pwd=ZIP_PASSWORD) == tiny_png(), "加密条目自检失败"
    return blob


def fx_manifest_invalid() -> bytes:
    text = json_bytes(manifest("manifest-invalid", "manifest 语法错误")).decode("utf-8").rstrip()
    broken = text[:-1].rstrip() + ",\n}\n"  # 最后一个字段后面多一个逗号
    return pack(broken.encode("utf-8"))


def fx_missing_token() -> bytes:
    m = manifest("missing-required-token", "缺少必填颜色")
    del m["tokens"]["textSecondary"]
    return pack(m)


def fx_invalid_token() -> bytes:
    m = manifest("invalid-token", "颜色格式错误")
    m["tokens"]["accent"] = "gold"
    return pack(m)


def fx_missing_asset() -> bytes:
    m = manifest("missing-asset", "缺少资源")
    m["assets"]["background"] = {"path": "assets/background.webp", "focus": [0.5, 0.4]}
    return pack(m)


def fx_invalid_image() -> bytes:
    png = base_preview()
    return pack(manifest("invalid-image", "图片损坏"), preview=png[:len(png) // 2])


def fx_oversize_image() -> bytes:
    m = manifest("oversize-image", "图片超像素")
    m["assets"]["background"] = {"path": "assets/background.png", "focus": [0.5, 0.5]}
    return pack(m, extra={"assets/background.png": oversize_png()})


def fx_script_file() -> bytes:
    return pack(manifest("script-file", "含脚本"), extra={
        "assets/effect.js": b"console.log('fixture');\n",
        "install.sh": b"#!/bin/sh\necho fixture\n",
    })


def fx_archive_too_large() -> bytes:
    m = manifest("archive-too-large", "超大包")
    m["assets"]["background"] = {"path": "assets/background.png"}
    blob = (base_zip(m).add("assets/background.png", noise_png(2700, seed=4404), deflate=False).finish())
    assert len(blob) > themekit.MAX_ARCHIVE_BYTES, "超大包夹具没有超过 20 MB"
    return blob


# ---------------------------------------------------------------------------
# 夹具表：README.md、expected.json、--verify 都从这里来
# ---------------------------------------------------------------------------
class Fixture(object):
    def __init__(self, name: str, how: str, build: Callable[[], bytes], e2e: str,
                 errors: Sequence[str] = (), warnings: Sequence[str] = (), optional: bool = False) -> None:
        for code in errors:
            assert code in themekit.ERROR_CODES, code
        for code in warnings:
            assert code in themekit.WARNING_CODES, code
        self.name, self.how, self.build, self.e2e = name, how, build, e2e
        self.errors, self.warnings, self.optional = sorted(errors), sorted(warnings), optional

    @property
    def result(self) -> str:
        return "rejected" if self.errors else ("validWithWarnings" if self.warnings else "valid")

    @property
    def result_label(self) -> str:
        return {"rejected": "拒绝导入", "validWithWarnings": "可导入，有警告", "valid": "可导入"}[self.result]

    def exit_code(self) -> int:
        return 1 if self.errors else 0


E2E_SAFETY = "E2E-03（扩展：安全）"
E2E_INVALID = "E2E-03（扩展：内容）"

FIXTURES: List[Fixture] = [
    Fixture("valid-noir.mtheme", "示例主题 Noir 的打包结果，与 `ThemeSpec/dist/Noir.mtheme` 逐字节相同",
            noir_package, "E2E-02"),
    Fixture("valid-wrapped-folder.mtheme",
            "内容套在外层文件夹 `Wrapped/` 里，带目录条目、`.DS_Store` 和 `__MACOSX/` 资源分叉（Finder“压缩”的常见产物）",
            fx_wrapped, "E2E-02"),
    Fixture("warn-low-contrast.mtheme",
            "auto 主题；浅色、深色两套颜色里正文、次级文字、强调色与背景的对比度都不达标",
            fx_low_contrast, "E2E-15", warnings=["contrastFallback"]),
    Fixture("warn-unknown-icon-id.mtheme", "`suggestedAppIconId` 为不存在的 `sunset`",
            lambda: pack(manifest("unknown-icon-id", "未知图标", suggestedAppIconId="sunset")),
            "E2E-05", warnings=["unknownAppIconId"]),
    Fixture("warn-unknown-layout.mtheme", "`layoutId` 为 1.0 不认识的 `minimal`",
            lambda: pack(manifest("unknown-layout", "未知布局", layoutId="minimal")),
            "—（FR-TH-01：布局回退 classic）", warnings=["unknownLayoutId"]),
    Fixture("err-corrupt-truncated.mtheme", "valid-noir.mtheme 截掉后 40%（中央目录丢失）",
            fx_truncated, "E2E-03（损坏包）", errors=["corruptArchive"]),
    Fixture("err-schema-v2.mtheme", "`schemaVersion` 为 2",
            lambda: pack(manifest("schema-v2", "格式版本 2", schemaVersion=2)),
            "E2E-03（不兼容包）", errors=["unsupportedSchemaVersion"]),
    Fixture("err-min-app-version.mtheme", "`minAppVersion` 为 `99.0.0`",
            lambda: pack(manifest("min-app-version", "要求新版 App", minAppVersion="99.0.0")),
            "E2E-03（不兼容包）", errors=["appVersionTooLow"]),
    Fixture("err-path-traversal.mtheme", "含条目 `../evil.png`",
            fx_path_traversal, E2E_SAFETY, errors=["unsafePath"]),
    Fixture("err-symlink.mtheme", "`assets/link.png` 是指向 `/etc/passwd` 的符号链接（manifest 没有引用它）",
            fx_symlink, E2E_SAFETY, errors=["symlinkNotAllowed"]),
    Fixture("err-zip-bomb.mtheme", "`assets/bomb.png` 展开 32 MB，压缩后约 32 KB（压缩比约 1000:1）",
            fx_zip_bomb, E2E_SAFETY, errors=["zipBomb"]),
    Fixture("err-expanded-too-large.mtheme",
            "72 个各 900,000 字节的条目：单个 < 1 MB，不算 zip bomb；累计展开约 61.8 MB",
            fx_expanded_too_large, E2E_SAFETY, errors=["expandedTooLarge"]),
    Fixture("err-too-many-entries.mtheme", "300 个条目（manifest、预览图和 298 张 8×8 小图）",
            fx_too_many_entries, E2E_SAFETY, errors=["tooManyEntries"]),
    Fixture("err-encrypted-entry.mtheme", "多出的 `assets/extra.png` 用 ZipCrypto 加密（密码 `fixture`，manifest 没有引用它）",
            fx_encrypted, E2E_SAFETY, errors=["encryptedEntry"]),
    Fixture("err-script-file.mtheme", "带 `assets/effect.js` 和根目录的 `install.sh`",
            fx_script_file, E2E_SAFETY, errors=["disallowedFile"]),
    Fixture("err-embedded-url.mtheme", "`description` 里写了 `https://example.com/themes`",
            lambda: pack(manifest("embedded-url", "含网址",
                                  description="更多主题请访问 https://example.com/themes")),
            E2E_SAFETY, errors=["embeddedURL"]),
    Fixture("err-reserved-id.mtheme", "`id` 为保留前缀的 `app.musicmate.theme.fake`",
            lambda: pack(manifest("reserved-id", "保留 ID", id="app.musicmate.theme.fake")),
            E2E_SAFETY, errors=["reservedId"]),
    Fixture("err-manifest-missing.mtheme", "只有 `assets/preview.png`，没有 manifest.json",
            lambda: themekit.build_archive({"assets/preview.png": base_preview()}),
            E2E_INVALID, errors=["manifestMissing"]),
    Fixture("err-manifest-invalid.mtheme", "manifest.json 最后一个字段后面多一个逗号（JSON 语法错误）",
            fx_manifest_invalid, E2E_INVALID, errors=["manifestInvalid"]),
    Fixture("err-missing-required-token.mtheme", "`tokens` 缺少必填的 `textSecondary`",
            fx_missing_token, E2E_INVALID, errors=["missingRequiredToken"]),
    Fixture("err-invalid-token.mtheme", "`tokens.accent` 为 `gold`（不是 #RRGGBB / #RRGGBBAA）",
            fx_invalid_token, E2E_INVALID, errors=["invalidToken"]),
    Fixture("err-missing-asset.mtheme", "`assets.background` 引用的 `assets/background.webp` 不在包里",
            fx_missing_asset, E2E_INVALID, errors=["assetMissing"]),
    Fixture("err-invalid-image.mtheme", "`assets/preview.png` 只保留前一半字节（文件头完好，像素数据截断）",
            fx_invalid_image, E2E_INVALID, errors=["assetInvalidImage"]),
    Fixture("err-oversize-image.mtheme", "背景图 `assets/background.png` 为 5000×5000（1 位同心圆图，文件本身只有约 130 KB）",
            fx_oversize_image, E2E_INVALID, errors=["assetTooLarge"]),
    Fixture(OVERSIZE_NAME, "约 22 MB：一张 2700×2700 的随机噪点 PNG，存储不压缩。**默认不生成**，加 `--with-oversize`；不要提交",
            fx_archive_too_large, "E2E-03（超大包）", errors=["archiveTooLarge"], optional=True),
]


# ---------------------------------------------------------------------------
# README.md / expected.json / .gitignore
# ---------------------------------------------------------------------------
def _codes(fx: Fixture) -> str:
    codes = ["`%s`" % c for c in fx.errors] + ["⚠ `%s`" % c for c in fx.warnings]
    return "、".join(codes) if codes else "—"


def render_readme() -> str:
    rows = "\n".join("| `%s` | %s | %s | %s | %s |" % (fx.name, fx.how, fx.result_label, _codes(fx), fx.e2e)
                     for fx in FIXTURES)
    return """# 主题导入验收夹具

> 本目录由 `tools/make_theme_fixtures.py` 生成，**不要手改**；要改请改脚本后重新生成。
> 夹具里的图片全部由程序生成（抽象色块、同心圆、噪点），不含任何真实专辑封面或商标。

用于手工验收和自动化测试主题导入（PRD FR-TH-04，E2E-02、03、05、15）。每个夹具只制造**一个**问题，
App 给出的错误或提示应与下表的错误码 / 警告码一一对应；错误码的中文说明见 `ThemeSpec/README.md` 的“错误码对照表”。

- 文件名前缀：`valid-` 有效；`warn-` 可以导入但有警告；`err-` 必须拒绝导入。
- 除特别说明外，夹具都基于同一个最小有效主题：深色、classic、Noir 配色、只有一张 180×390 的程序生成预览图，
  `id` 为 `com.example.fixture.<名字>`，名称为“夹具：……”，导入后容易认出来。
- `expected.json` 是下表的机器可读版本（文件名、预期结果、错误码、警告码、E2E 用例），供 Swift 端 ThemeValidator 的测试直接读取。

## 生成与校验

```bash
python3 tools/make_theme_fixtures.py                  # 重新生成本目录（输出可复现，逐字节相同）
python3 tools/make_theme_fixtures.py --verify         # 生成后逐个运行 validate_theme.py，核对结果
python3 tools/make_theme_fixtures.py --with-oversize  # 另外生成约 22 MB 的超大包（不要提交，已在 .gitignore）
python3 tools/validate_theme.py ThemeSpec/fixtures/err-zip-bomb.mtheme          # 查看单个夹具的报告
python3 tools/validate_theme.py --json ThemeSpec/fixtures/err-zip-bomb.mtheme   # 机器可读结果
```

`--verify` 的判定标准：退出码（有错误为 1，否则为 0），以及错误码集合、警告码集合都与下表**完全一致**。

## 夹具一览

| 文件 | 内容 / 构造 | 预期结果 | 错误码（⚠ 为警告码） | 对应用例 |
| --- | --- | --- | --- | --- |
%s

## App 侧的预期表现

- `valid-*`：能导入、预览、应用；播放不中断，各页面外观一致（E2E-02）。`valid-wrapped-folder` 里的 `.DS_Store`、
  `__MACOSX/` 被忽略，不报错；外层文件夹被识别为主题根目录。
- `warn-low-contrast`：可以导入；不达标的颜色 Token 回退为默认主题同模式的值（仍不达标时改用黑 / 白中对比度更高者），
  并提示用户哪些颜色被替换，文字保持可读（E2E-15）。
- `warn-unknown-icon-id`：主题照常应用；App 图标保持原样，并提示“主题建议的图标不存在”（E2E-05）。
- `warn-unknown-layout`：主题照常应用；“正在播放”页回退为 classic 布局并提示。
- `err-*`：拒绝导入，给出与错误码对应的清晰中文说明；当前主题、播放状态、已导入的主题列表都不变（E2E-03）。
  安全类错误（路径穿越、符号链接、zip bomb、展开过大、加密、脚本）必须在**解压到磁盘之前**判定，不能先解压再检查。
- `err-archive-too-large`：应在读取内容之前、仅凭文件大小就拒绝。

## 构造细节（给写 Swift 校验器的人）

- `err-zip-bomb`：单个条目实际展开超过 `max(1 MB, 100 × 压缩后大小)` 即判 zip bomb；要边解压边数字节，不能相信头部声明的大小。
- `err-expanded-too-large`：每个条目都不算 zip bomb（展开 < 1 MB），但累计实际展开超过 60 MB。
- `err-too-many-entries`：条目数按 ZIP 中央目录计（目录条目、`__MACOSX/`、`.DS_Store` 都算），上限 256。
- `err-encrypted-entry`：是真正的 ZipCrypto 加密条目（通用位标志 bit 0 = 1），本地文件头和中央目录里都有标志。
  该条目没有被 manifest 引用，所以唯一的错误是 `encryptedEntry`；被引用时 `validate_theme.py` 还会多报一个 `assetMissing`。
- `err-symlink`：符号链接按中央目录的外部属性（Unix 模式 `S_IFLNK`）识别，与运行平台无关；同样没有被 manifest 引用。
- `err-path-traversal`：任何 `..` 段、绝对路径、盘符、反斜杠、空段都算 `unsafePath`。
- `err-invalid-image`：PNG 文件头和尺寸完好，像素数据被截断，只有完整解码才能发现。
- `err-oversize-image`：只读文件头就能判定（5000×5000 > 4096×4096），不需要解码像素。
- `err-script-file`：脚本 / 可执行文件按扩展名和文件头（`#!`、Mach-O、ELF 等）识别，不论放在哪里都拒绝。
""" % rows


def render_expected() -> str:
    data = {
        "generator": "tools/make_theme_fixtures.py",
        "validator": "tools/validate_theme.py",
        "toolVersion": themekit.TOOL_VERSION,
        "manifestSchemaVersion": themekit.SUPPORTED_SCHEMA_VERSION,
        "appVersion": themekit.DEFAULT_APP_VERSION,
        "fixtures": [{"file": fx.name, "result": fx.result, "exitCode": fx.exit_code(), "errorCodes": fx.errors,
                      "warningCodes": fx.warnings, "e2e": fx.e2e, "committed": not fx.optional} for fx in FIXTURES],
    }
    return json.dumps(data, ensure_ascii=False, indent=2) + "\n"


GITIGNORE = "# 超过 20 MB 的超大包夹具只在本地用 --with-oversize 生成，不要提交\n%s\n" % OVERSIZE_NAME


# ---------------------------------------------------------------------------
# 校验
# ---------------------------------------------------------------------------
def verify(out_dir: str) -> int:
    print("\n逐个校验（validate_theme.py --json）：")
    mismatches = 0
    for fx in FIXTURES:
        path = os.path.join(out_dir, fx.name)
        if not os.path.exists(path):
            if fx.optional:
                print("  跳过  %-36s（未生成，需要 --with-oversize）" % fx.name)
                continue
            print("  不符  %-36s 文件不存在" % fx.name)
            mismatches += 1
            continue
        proc = subprocess.run([sys.executable, VALIDATOR, "--json", path], stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE)
        try:
            rep = json.loads(proc.stdout.decode("utf-8"))
            got_errors, got_warnings = sorted(set(rep["errorCodes"])), sorted(set(rep["warningCodes"]))
        except (ValueError, KeyError, UnicodeDecodeError):
            print("  不符  %-36s 无法解析校验输出（退出码 %d）：%s"
                  % (fx.name, proc.returncode, proc.stderr.decode("utf-8", "replace").strip()[:200]))
            mismatches += 1
            continue
        same = (proc.returncode == fx.exit_code() and got_errors == fx.errors and got_warnings == fx.warnings)
        mismatches += 0 if same else 1
        got = "退出码 %d  错误 %s  警告 %s" % (proc.returncode, ",".join(got_errors) or "-", ",".join(got_warnings) or "-")
        line = "  %s  %-36s %s" % ("符合" if same else "不符", fx.name, got)
        if not same:
            line += "\n        预期：退出码 %d  错误 %s  警告 %s" % (fx.exit_code(), ",".join(fx.errors) or "-",
                                                         ",".join(fx.warnings) or "-")
        print(line)
    checked = sum(1 for fx in FIXTURES if os.path.exists(os.path.join(out_dir, fx.name)))
    print("\n结论：%d 个夹具中 %d 个与预期一致%s。" % (checked, checked - mismatches,
                                             "" if not mismatches else "，%d 个不符" % mismatches))
    return 1 if mismatches else 0


# ---------------------------------------------------------------------------
def main(argv: Optional[List[str]] = None) -> int:
    themekit.ensure_utf8_stdio()
    parser = argparse.ArgumentParser(prog="make_theme_fixtures.py", description="生成主题导入的验收夹具。")
    parser.add_argument("--out", default=DEFAULT_OUT, help="输出目录（默认 ThemeSpec/fixtures）")
    parser.add_argument("--with-oversize", action="store_true",
                        help="另外生成约 22 MB 的超大包 %s（不要提交）" % OVERSIZE_NAME)
    parser.add_argument("--verify", action="store_true", help="生成后逐个运行 validate_theme.py 核对预期结果")
    args = parser.parse_args(argv)
    out = os.path.abspath(args.out)

    try:
        os.makedirs(out, exist_ok=True)
        print("生成夹具到 %s：" % out)
        for fx in FIXTURES:
            if fx.optional and not args.with_oversize:
                continue
            blob = fx.build()
            with open(os.path.join(out, fx.name), "wb") as fh:
                fh.write(blob)
            print("  %-36s %10s  %s" % (fx.name, themekit.format_bytes(len(blob)), fx.result_label))
        for name, text in (("README.md", render_readme()), ("expected.json", render_expected()),
                           (".gitignore", GITIGNORE)):
            with open(os.path.join(out, name), "w", encoding="utf-8", newline="\n") as fh:
                fh.write(text)
        print("  另有 README.md、expected.json、.gitignore")
    except FixtureError as exc:
        print(str(exc), file=sys.stderr)
        return 2
    except OSError as exc:
        print("读写失败：%s" % exc, file=sys.stderr)
        return 2

    known = {fx.name for fx in FIXTURES}
    stale = sorted(f for f in os.listdir(out) if f.endswith(".mtheme") and f not in known)
    if stale:
        print("注意：目录里有不在夹具表中的文件（未删除）：%s" % ", ".join(stale))
    return verify(out) if args.verify else 0


if __name__ == "__main__":
    sys.exit(main())
