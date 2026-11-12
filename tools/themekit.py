#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
themekit：MusicMate 主题包（.mtheme）工具链的公共模块，对应 manifest v1。

- 规则的权威定义在 docs/dev/theme-manifest-v1.md，面向主题作者的说明在 ThemeSpec/README.md。
- validate_theme.py、package_theme.py、make_theme_fixtures.py、gen_example_assets.py 都用本模块，
  保证同一套规则只实现一次；Swift 端 ThemeValidator 也要和这里的行为一致。
- 依赖：Python 3.9+ 标准库。Pillow 可选：装了就对 PNG / JPEG / WebP 做一次完整解码校验。
- 本模块只在内存里读取包内容，从不把包里的文件写到磁盘。
"""

from __future__ import annotations

import io
import json
import math
import os
import re
import stat
import struct
import sys
import unicodedata
import warnings
import zipfile
import zlib
from typing import Any, Dict, Iterator, List, Optional, Sequence, Tuple

try:  # Pillow 只用于“完整解码”这一步；没有它其余校验照常进行
    from PIL import Image as _PILImage
except Exception:  # pragma: no cover - 取决于环境
    _PILImage = None

TOOL_VERSION = "1.0.0"
SUPPORTED_SCHEMA_VERSION = 1
DEFAULT_APP_VERSION = "1.0.0"

# ---------------------------------------------------------------------------
# 阈值（1 KB = 1024 字节，1 MB = 1024 × 1024 字节）
# ---------------------------------------------------------------------------
KB = 1024
MB = 1024 * 1024
MAX_ARCHIVE_BYTES = 20 * MB
MAX_EXPANDED_BYTES = 60 * MB
MAX_ENTRIES = 256
ZIP_BOMB_RATIO = 100
ZIP_BOMB_MIN_BYTES = 1 * MB
MAX_MANIFEST_BYTES = 256 * KB
MAX_IMAGE_SIDE = 4096

ID_MAX_LENGTH = 100
NAME_MAX_LENGTH = 40
AUTHOR_MAX_LENGTH = 60
DESCRIPTION_MAX_LENGTH = 200

# 所有正则都用 fullmatch（整串匹配），[0-9] 只匹配 ASCII 数字
ID_PATTERN = re.compile(r"[a-z0-9]+(\.[a-z0-9-]+){2,}")
VERSION_PATTERN = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+")
COLOR_PATTERN = re.compile(r"#(?:[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})")
RESERVED_ID_PREFIX = "app.musicmate."
# manifest 里的 URL：任意 “scheme://”，以及 data: / javascript: / vbscript: 伪协议（不区分大小写，用 search）
URL_PATTERN = re.compile(
    r"[a-z][a-z0-9+.\-]*://"
    r"|(?<![a-z0-9])(?:data:(?:[a-z]+/[a-z0-9.+\-]+)?[;,]|javascript:|vbscript:)",
    re.IGNORECASE,
)

# ---------------------------------------------------------------------------
# 错误码（与 Swift 一致）与警告码（工具定义，App 内文案可以不同）
# ---------------------------------------------------------------------------
ERROR_CODES: Dict[str, str] = {
    "archiveTooLarge": "压缩包超过 20 MB",
    "expandedTooLarge": "展开后总大小超过 60 MB（按实际解出的字节计）",
    "tooManyEntries": "压缩包条目超过 256 个（含目录条目和会被忽略的条目）",
    "zipBomb": "疑似 zip bomb：单个条目压缩比 > 100:1 且展开 > 1 MB，或条目数据区互相重叠",
    "unsafePath": "不安全的路径：.. 段、绝对路径、反斜杠、控制字符、空段或 . 段、大小写不敏感重名",
    "symlinkNotAllowed": "包含符号链接",
    "encryptedEntry": "包含加密条目",
    "disallowedFile": "包含不允许的文件：脚本、可执行文件、非图片文件，或不在 manifest.json / assets/ 位置",
    "corruptArchive": "压缩包损坏或无法解析（截断、CRC 错误、大小与头部不符、不支持的压缩方法）",
    "manifestMissing": "根目录（或唯一的外层文件夹）里没有 manifest.json",
    "manifestInvalid": "manifest.json 不是合法的 UTF-8 JSON 对象，或必填字段缺失、类型或格式错误",
    "unsupportedSchemaVersion": "schemaVersion 高于 App 支持的版本",
    "appVersionTooLow": "App 版本低于主题要求的 minAppVersion",
    "reservedId": "使用了保留给内置主题的 ID 前缀 app.musicmate.",
    "missingRequiredToken": "缺少必填颜色 Token",
    "invalidToken": "必填颜色 Token 不是合法的 #RRGGBB / #RRGGBBAA",
    "assetMissing": "manifest 引用的资源文件在包内不存在",
    "assetInvalidImage": "图片文件头可识别，但内容损坏或无法解析",
    "assetTooLarge": "图片尺寸超过 4096 × 4096 像素",
    "embeddedURL": "manifest 中包含 URL",
}

WARNING_CODES: Dict[str, str] = {
    "unknownField": "未知字段，App 会忽略（兼容风险）",
    "valueClamped": "数值越界，App 会钳制到允许范围",
    "invalidOptionalValue": "可选字段类型或取值无效，App 会忽略并使用默认值",
    "unknownLayoutId": "未知 layoutId，App 回退为 classic",
    "unknownAppIconId": "suggestedAppIconId 不是预置图标，App 不会切换图标",
    "darkTokensIgnored": "appearance 不是 auto，darkTokens 不生效",
    "contrastFallback": "对比度不足，该颜色 Token 会被回退",
    "contrastUnresolved": "回退为黑/白后仍未达到对比度要求",
    "assetUnused": "（仅工具检查）assets/ 中有未被 manifest 引用的图片，白白增大包体",
    "assetUnusedByLayout": "（仅工具检查）资源在当前布局下不会显示",
    "vinylDiscNotSquare": "（仅工具检查）唱片图不是正方形",
    "nonAsciiPath": "（仅工具检查）文件名含非 ASCII 字符，不同系统的 Unicode 规范化可能导致找不到资源",
}

# ---------------------------------------------------------------------------
# 字段定义
# ---------------------------------------------------------------------------
LAYOUT_IDS = ("classic", "vinyl")
DEFAULT_LAYOUT_ID = "classic"
APPEARANCES = ("light", "dark", "auto")
DEFAULT_APPEARANCE = "auto"
MOTION_PRESETS = ("none", "subtle", "lively")
DEFAULT_MOTION_PRESET = "subtle"
APP_ICON_IDS = ("default", "noir", "vinyl", "neon")
FONT_DESIGNS = ("default", "serif", "rounded", "monospaced")
FONT_WEIGHTS = ("regular", "medium", "semibold", "bold", "heavy")
MINI_PLAYER_STYLES = ("floating", "docked")

REQUIRED_COLOR_TOKENS = ("background", "surface", "textPrimary", "textSecondary", "accent")
OPTIONAL_COLOR_TOKENS = ("surfaceSecondary", "progress", "separator", "danger", "onAccent")
COLOR_TOKENS = REQUIRED_COLOR_TOKENS + OPTIONAL_COLOR_TOKENS

# 数值 Token：(最小值, 最大值, 默认值)
NUMBER_TOKENS: Dict[str, Tuple[float, float, float]] = {
    "fontScale": (0.85, 1.25, 1.0),
    "letterSpacing": (-0.5, 2.0, 0),
    "cornerRadius": (0, 32, 14),
    "artworkRadius": (0, 40, 12),
    "borderWidth": (0, 4, 0),
    "shadowRadius": (0, 30, 10),
    "shadowOpacity": (0, 0.6, 0.25),
    "spacing": (8, 24, 16),
    "artworkScale": (0.6, 1.0, 0.85),
}
# 枚举 Token：(可选值, 默认值；None 表示“App 默认样式”)
ENUM_TOKENS: Dict[str, Tuple[Tuple[str, ...], Optional[str]]] = {
    "fontDesign": (FONT_DESIGNS, "default"),
    "titleWeight": (FONT_WEIGHTS, None),
    "bodyWeight": (FONT_WEIGHTS, None),
    "miniPlayerStyle": (MINI_PLAYER_STYLES, "floating"),
}
TOKEN_KEYS = COLOR_TOKENS + tuple(NUMBER_TOKENS) + tuple(ENUM_TOKENS)

MOTION_FIELDS: Dict[str, Tuple[float, float, float]] = {
    "intensity": (0, 1, 0.5),
    "duration": (0.1, 1.0, 0.35),
}
FOCUS_DEFAULT = (0.5, 0.5)
OPACITY_RANGE = (0, 1, 1.0)

# 资源槽位：对象形式的槽位及其允许的键；preview 是字符串路径
ASSET_OBJECT_SLOTS: Dict[str, Tuple[str, ...]] = {
    "background": ("path", "focus", "opacity"),
    "texture": ("path", "opacity"),
    "decoration": ("path",),
    "vinylDisc": ("path",),
}
ASSET_SLOTS = ("background", "texture", "decoration", "vinylDisc", "preview")

ROOT_FIELDS = (
    "schemaVersion", "id", "name", "author", "description", "version", "minAppVersion",
    "layoutId", "appearance", "tokens", "darkTokens", "assets", "motionPreset", "motion",
    "dynamicArtworkColors", "suggestedAppIconId",
)

# 默认主题（App 内置只读主题）的颜色。回退与“可选颜色缺省”都取这里同模式的值。
# 注意：必须与 Swift 端内置默认主题保持一致；任何一边修改都要同步另一边和 ThemeSpec/README.md 附录。
DEFAULT_THEME_COLORS: Dict[str, Dict[str, str]] = {
    "light": {
        "background": "#FFFFFF", "surface": "#F2F2F7", "surfaceSecondary": "#E5E5EA",
        "textPrimary": "#000000", "textSecondary": "#6C6C70", "accent": "#5856D6",
        "progress": "#5856D6", "separator": "#C6C6C8", "danger": "#D70015", "onAccent": "#FFFFFF",
    },
    "dark": {
        "background": "#000000", "surface": "#1C1C1E", "surfaceSecondary": "#2C2C2E",
        "textPrimary": "#FFFFFF", "textSecondary": "#AEAEB2", "accent": "#7D7AFF",
        "progress": "#7D7AFF", "separator": "#38383A", "danger": "#FF453A", "onAccent": "#000000",
    },
}
# 带 alpha 的 background 先与这个底色混合（浅色白、深色黑）
MODE_BASE_COLOR = {"light": "#FFFFFF", "dark": "#000000"}
MODE_LABEL = {"light": "浅色", "dark": "深色"}

# 可读性规则：前景 Token → [(下层 Token, 最低对比度)]；按 FALLBACK_ORDER 依次检查与回退
CONTRAST_RULES: Dict[str, List[Tuple[str, float]]] = {
    "textPrimary": [("background", 4.5), ("surface", 4.5)],
    "textSecondary": [("background", 3.0), ("surface", 3.0)],
    "accent": [("background", 3.0)],
    "progress": [("background", 3.0)],
    "danger": [("background", 3.0)],
    "onAccent": [("accent", 4.5)],
}
FALLBACK_ORDER = ("textPrimary", "textSecondary", "accent", "progress", "danger", "onAccent")

# 背景图 cover 裁切检查用的目标屏幕（名称, 宽, 高）
CROP_VIEWPORTS = (
    ("iPhone 竖屏 1:2.17", 1.0, 2.17),
    ("iPhone 横屏 2.17:1", 2.17, 1.0),
    ("Duo 内屏竖向 1:1.4", 1.0, 1.4),
    ("Duo 内屏横向 1.4:1", 1.4, 1.0),
)

# 一看扩展名就拒绝的脚本 / 可执行类型（不论放在哪里）
SCRIPT_EXTENSIONS = frozenset((
    ".js", ".mjs", ".cjs", ".jsx", ".ts", ".tsx", ".swift", ".py", ".pyc", ".pyo", ".sh", ".bash",
    ".zsh", ".fish", ".command", ".tool", ".rb", ".pl", ".php", ".lua", ".tcl", ".applescript",
    ".scpt", ".scptd", ".vbs", ".ps1", ".bat", ".cmd", ".exe", ".dll", ".dylib", ".so", ".bundle",
    ".app", ".framework", ".jar", ".class", ".wasm", ".bin", ".o", ".a", ".metallib", ".html",
    ".htm", ".xhtml", ".svg",
))
# 文件头特征：可执行文件与脚本
EXEC_MAGIC = (
    (b"\xcf\xfa\xed\xfe", "Mach-O 可执行文件"),
    (b"\xce\xfa\xed\xfe", "Mach-O 可执行文件"),
    (b"\xfe\xed\xfa\xcf", "Mach-O 可执行文件"),
    (b"\xfe\xed\xfa\xce", "Mach-O 可执行文件"),
    (b"\xca\xfe\xba\xbe", "Mach-O 通用二进制或 Java class"),
    (b"\xbe\xba\xfe\xca", "Mach-O 通用二进制"),
    (b"\x7fELF", "ELF 可执行文件"),
    (b"MZ", "Windows 可执行文件"),
    (b"#!", "脚本（#! 开头）"),
    (b"\x00asm", "WebAssembly 模块"),
    (b"dex\n", "DEX 字节码"),
)

FORMAT_LABEL = {"png": "PNG", "jpeg": "JPEG", "webp": "WebP", "heic": "HEIC"}
SOURCE_LABEL = {"directory": "主题源目录", "archive": ".mtheme 压缩包", "manifest": "单独的 manifest 文件"}

_MISSING = object()


# ---------------------------------------------------------------------------
# 报告
# ---------------------------------------------------------------------------
class Issue(object):
    __slots__ = ("code", "message", "path")

    def __init__(self, code: str, message: str, path: Optional[str] = None) -> None:
        self.code = code
        self.message = message
        self.path = path

    def to_json(self) -> Dict[str, Any]:
        out: Dict[str, Any] = {"code": self.code, "message": self.message}
        if self.path is not None:
            out["path"] = self.path
        return out


class Report(object):
    """一次校验的全部结果。errors 非空即“App 会拒绝导入”。"""

    def __init__(self, source: str, source_type: str, app_version: str) -> None:
        self.source = source
        self.source_type = source_type
        self.app_version = app_version
        self.errors: List[Issue] = []
        self.warnings: List[Issue] = []
        self.notes: List[str] = []
        self.package: Dict[str, Any] = {}
        self.manifest: Dict[str, Any] = {}
        self.assets: List[Dict[str, Any]] = []
        self.readability: Dict[str, Any] = {}
        self.appearance_resolution: List[Dict[str, Any]] = []
        self.background_crop: Optional[Dict[str, Any]] = None

    def error(self, code: str, message: str, path: Optional[str] = None) -> None:
        assert code in ERROR_CODES, code
        self.errors.append(Issue(code, message, path))

    def warn(self, code: str, message: str, path: Optional[str] = None) -> None:
        assert code in WARNING_CODES, code
        self.warnings.append(Issue(code, message, path))

    def note(self, message: str) -> None:
        if message not in self.notes:
            self.notes.append(message)

    @property
    def ok(self) -> bool:
        return not self.errors

    def error_codes(self) -> List[str]:
        return sorted({e.code for e in self.errors})

    def warning_codes(self) -> List[str]:
        return sorted({w.code for w in self.warnings})

    def to_json(self) -> Dict[str, Any]:
        return {
            "tool": "validate_theme",
            "toolVersion": TOOL_VERSION,
            "manifestSchemaVersion": SUPPORTED_SCHEMA_VERSION,
            "appVersion": self.app_version,
            "source": self.source,
            "sourceType": self.source_type,
            "ok": self.ok,
            "errorCount": len(self.errors),
            "warningCount": len(self.warnings),
            "errorCodes": self.error_codes(),
            "warningCodes": self.warning_codes(),
            "errors": [e.to_json() for e in self.errors],
            "warnings": [w.to_json() for w in self.warnings],
            "notes": list(self.notes),
            "package": self.package,
            "manifest": self.manifest,
            "assets": self.assets,
            "readability": self.readability,
            "appearanceResolution": self.appearance_resolution,
            "backgroundCrop": self.background_crop,
        }


# ---------------------------------------------------------------------------
# 小工具
# ---------------------------------------------------------------------------
def parse_version(text: Any) -> Optional[Tuple[int, int, int]]:
    """'1.2.3' → (1, 2, 3)；格式不对返回 None。"""
    if not isinstance(text, str) or not VERSION_PATTERN.fullmatch(text):
        return None
    a, b, c = text.split(".")
    return int(a), int(b), int(c)


def format_bytes(n: int) -> str:
    if n < KB:
        return "%d B" % n
    if n < MB:
        return "%.1f KB" % (n / KB)
    return "%.2f MB" % (n / MB)


def _is_int(v: Any) -> bool:
    return isinstance(v, int) and not isinstance(v, bool)


def _is_number(v: Any) -> bool:
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)


def _fmt_num(x: Any) -> str:
    if _is_int(x):
        return str(x)
    if isinstance(x, float) and math.isfinite(x):
        s = ("%.4f" % x).rstrip("0").rstrip(".")
        return "0" if s in ("", "-0") else s
    return _show(x)


def _show(value: Any, limit: int = 60) -> str:
    try:
        s = json.dumps(value, ensure_ascii=False)
    except (TypeError, ValueError):
        s = repr(value)
    return s if len(s) <= limit else s[: limit - 1] + "…"


def _printable(name: str) -> str:
    """把控制字符显示成 \\xNN，便于在报告里看清可疑文件名。"""
    return "".join(("\\x%02x" % ord(c)) if (ord(c) < 0x20 or ord(c) == 0x7F) else c for c in name)


def ensure_utf8_stdio() -> None:
    """终端编码不是 UTF-8 时，把 stdout/stderr 改成 UTF-8，避免中文报告输出失败。"""
    for stream in (sys.stdout, sys.stderr):
        enc = (getattr(stream, "encoding", None) or "").lower().replace("-", "")
        if enc != "utf8" and hasattr(stream, "reconfigure"):
            try:
                stream.reconfigure(encoding="utf-8", errors="replace")
            except Exception:
                pass


# ---------------------------------------------------------------------------
# 路径规则
# ---------------------------------------------------------------------------
def entry_path_problem(name: str) -> Optional[str]:
    """检查包内条目路径；返回问题描述，没问题返回 None。目录条目允许一个结尾的 '/'。"""
    if name == "":
        return "文件名为空"
    for ch in name:
        if ord(ch) < 0x20 or ord(ch) == 0x7F:
            return "包含控制字符（含 NUL）"
    if "\\" in name:
        return "包含反斜杠"
    if name.startswith("/"):
        return "是绝对路径"
    if re.match(r"[A-Za-z]:", name):
        return "带盘符（绝对路径）"
    body = name[:-1] if name.endswith("/") else name
    for seg in body.split("/"):
        if seg == "..":
            return "包含 .. 段（路径穿越）"
        if seg == ".":
            return "包含 . 段"
        if seg == "":
            return "包含空路径段（//）"
    return None


def asset_path_problem(path: str) -> Optional[str]:
    """检查 manifest 里引用的资源路径：必须是包内相对路径，并且位于 assets/ 下。"""
    if path == "":
        return "为空"
    problem = entry_path_problem(path)
    if problem:
        return problem
    if not path.startswith("assets/") or path.endswith("/"):
        return "不在 assets/ 下（必须写包内相对路径，例如 assets/background.webp）"
    return None


def is_ignored_path(name: str) -> bool:
    """__MACOSX/ 下的任何内容与 .DS_Store 文件：不解压、不参与内容检查，但仍计入条目数与展开大小。"""
    segs = [s for s in name.split("/") if s]
    return bool(segs) and ("__MACOSX" in segs or segs[-1] == ".DS_Store")


def _is_ignored_in_directory(name: str) -> bool:
    """目录源额外忽略 macOS 资源分叉文件 ._*（package_theme.py 打包时会排除它们）。"""
    return name in (".DS_Store", "__MACOSX") or name.startswith("._")


def _exec_kind(rel: str, data: Optional[bytes]) -> Optional[str]:
    ext = os.path.splitext(rel)[1].lower()
    if ext in SCRIPT_EXTENSIONS:
        return "脚本 / 可执行类型（%s）" % ext
    if data:
        for magic, label in EXEC_MAGIC:
            if data.startswith(magic):
                return label
    return None


# ---------------------------------------------------------------------------
# 图片：按文件头识别格式并读尺寸（不解码像素）
# ---------------------------------------------------------------------------
class ImageHeaderError(Exception):
    pass


_PNG_SIG = b"\x89PNG\r\n\x1a\n"
_HEIC_BRANDS = {b"heic", b"heix", b"heim", b"heis", b"hevc", b"hevx", b"hevm", b"hevs"}
_HEIF_GENERIC_BRANDS = {b"mif1", b"msf1"}
_JPEG_SOF = {0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF}


def _is_heic(data: bytes) -> bool:
    if len(data) < 16 or data[4:8] != b"ftyp":
        return False
    size = struct.unpack(">I", data[0:4])[0]
    if size < 16 or size > min(len(data), 4096):
        return False
    major = data[8:12]
    brands = {major} | {data[i:i + 4] for i in range(16, size - 3, 4)}
    if major in _HEIC_BRANDS:
        return True
    return major in _HEIF_GENERIC_BRANDS and bool(brands & _HEIC_BRANDS)


def sniff_image(data: Optional[bytes]) -> Optional[str]:
    """返回 'png' / 'jpeg' / 'webp' / 'heic'；不是这四种之一返回 None。不看扩展名。"""
    if not data:
        return None
    if data.startswith(_PNG_SIG):
        return "png"
    if data.startswith(b"\xff\xd8\xff"):
        return "jpeg"
    if len(data) >= 12 and data[0:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "webp"
    if _is_heic(data):
        return "heic"
    return None


def _png_size(data: bytes) -> Tuple[int, int]:
    if len(data) < 33:
        raise ImageHeaderError("PNG 文件头不完整")
    length, ctype = struct.unpack(">I4s", data[8:16])
    if ctype != b"IHDR" or length != 13:
        raise ImageHeaderError("PNG 第一个块不是 IHDR")
    return struct.unpack(">II", data[16:24])


def _jpeg_size(data: bytes) -> Tuple[int, int]:
    i, n = 2, len(data)
    while i < n:
        if data[i] != 0xFF:
            raise ImageHeaderError("JPEG 段结构异常")
        while i < n and data[i] == 0xFF:
            i += 1
        if i >= n:
            break
        marker = data[i]
        i += 1
        if marker == 0x01 or 0xD0 <= marker <= 0xD8:
            continue
        if marker in (0xD9, 0xDA):  # EOI / SOS 之前还没找到 SOF
            break
        if i + 2 > n:
            break
        seglen = struct.unpack(">H", data[i:i + 2])[0]
        if seglen < 2:
            raise ImageHeaderError("JPEG 段长度异常")
        if marker in _JPEG_SOF:
            if i + 7 > n:
                break
            h, w = struct.unpack(">HH", data[i + 3:i + 7])
            return w, h
        i += seglen
    raise ImageHeaderError("JPEG 里找不到尺寸信息（SOF 段）")


def _webp_size(data: bytes) -> Tuple[int, int]:
    if len(data) < 30:
        raise ImageHeaderError("WebP 文件头不完整")
    chunk = data[12:16]
    if chunk == b"VP8X":
        return 1 + int.from_bytes(data[24:27], "little"), 1 + int.from_bytes(data[27:30], "little")
    if chunk == b"VP8 ":
        if data[23:26] != b"\x9d\x01\x2a":
            raise ImageHeaderError("WebP（VP8）起始码错误")
        w = struct.unpack("<H", data[26:28])[0] & 0x3FFF
        h = struct.unpack("<H", data[28:30])[0] & 0x3FFF
        return w, h
    if chunk == b"VP8L":
        if data[20] != 0x2F:
            raise ImageHeaderError("WebP（VP8L）签名错误")
        bits = int.from_bytes(data[21:25], "little")
        return (bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1
    raise ImageHeaderError("WebP 缺少 VP8 / VP8L / VP8X 块")


def _iter_boxes(data: bytes, start: int, end: int) -> Iterator[Tuple[bytes, int, int]]:
    i = start
    while i + 8 <= end:
        size, btype = struct.unpack(">I4s", data[i:i + 8])
        header = 8
        if size == 1:
            if i + 16 > end:
                return
            size = struct.unpack(">Q", data[i + 8:i + 16])[0]
            header = 16
        elif size == 0:
            size = end - i
        if size < header or i + size > end:
            return
        yield btype, i + header, i + size
        i += size


def _heic_size(data: bytes) -> Tuple[int, int]:
    """读取 meta/iprp/ipco 下所有 ispe 尺寸，取最大值（保守：网格图取整图尺寸）。"""
    dims: List[Tuple[int, int]] = []
    for btype, s, e in _iter_boxes(data, 0, len(data)):
        if btype != b"meta":
            continue
        for bt2, s2, e2 in _iter_boxes(data, s + 4, e):  # meta 是 full box，跳过 version/flags
            if bt2 != b"iprp":
                continue
            for bt3, s3, e3 in _iter_boxes(data, s2, e2):
                if bt3 != b"ipco":
                    continue
                for bt4, s4, e4 in _iter_boxes(data, s3, e3):
                    if bt4 == b"ispe" and e4 - s4 >= 12:
                        dims.append(struct.unpack(">II", data[s4 + 4:s4 + 12]))
    if not dims:
        raise ImageHeaderError("HEIC 里找不到尺寸信息（ispe）")
    return max(w for w, _ in dims), max(h for _, h in dims)


_SIZE_READERS = {"png": _png_size, "jpeg": _jpeg_size, "webp": _webp_size, "heic": _heic_size}


def image_dimensions(data: bytes, fmt: str) -> Tuple[int, int]:
    w, h = _SIZE_READERS[fmt](data)
    if w <= 0 or h <= 0:
        raise ImageHeaderError("文件头里的尺寸为 0")
    return int(w), int(h)


def _pil_decode_problem(data: bytes, fmt: str, size: Tuple[int, int]) -> Optional[str]:
    """用 Pillow 完整解码一次（只在尺寸已确认不超限之后调用）。HEIC 或没有 Pillow 时跳过。"""
    if _PILImage is None or fmt == "heic":
        return None
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("ignore")
            with _PILImage.open(io.BytesIO(data)) as im:
                if tuple(im.size) != tuple(size):
                    return "解码得到的尺寸 %d×%d 与文件头 %d×%d 不一致" % (im.size[0], im.size[1], size[0], size[1])
                im.load()
    except Exception as exc:  # Pillow 对损坏数据会抛出多种异常
        return "图片数据无法完整解码（%s）" % exc
    return None


# ---------------------------------------------------------------------------
# 颜色与对比度（WCAG 2.x）
# ---------------------------------------------------------------------------
Color = Tuple[float, float, float]


def _rgba(hex_color: str) -> Tuple[float, float, float, float]:
    h = hex_color[1:]
    r, g, b = (int(h[i:i + 2], 16) / 255.0 for i in (0, 2, 4))
    a = int(h[6:8], 16) / 255.0 if len(h) == 8 else 1.0
    return r, g, b, a


def _over(fg: Tuple[float, float, float, float], bg: Color) -> Color:
    """在 sRGB（已做 gamma 编码的 0–1 浮点值）里做 alpha 混合，不做中间取整。"""
    a = fg[3]
    return (fg[0] * a + bg[0] * (1 - a), fg[1] * a + bg[1] * (1 - a), fg[2] * a + bg[2] * (1 - a))


def _linear(c: float) -> float:
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def relative_luminance(rgb: Color) -> float:
    r, g, b = (_linear(c) for c in rgb)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def contrast_ratio(a: Color, b: Color) -> float:
    la, lb = relative_luminance(a), relative_luminance(b)
    hi, lo = (la, lb) if la >= lb else (lb, la)
    return (hi + 0.05) / (lo + 0.05)


def rgb_hex(rgb: Color) -> str:
    return "#%02X%02X%02X" % tuple(int(round(max(0.0, min(1.0, c)) * 255)) for c in rgb)


def declared_modes(appearance: str) -> Tuple[str, ...]:
    return ("light", "dark") if appearance == "auto" else (appearance,)


def resolve_mode_colors(mode: str, appearance: str, token_colors: Dict[str, str],
                        dark_colors: Dict[str, str]) -> Dict[str, Tuple[Optional[str], str]]:
    """某个已声明模式下每个颜色 Token 的取值与来源：darkTokens / tokens / default / computed。"""
    out: Dict[str, Tuple[Optional[str], str]] = {}
    for key in COLOR_TOKENS:
        if mode == "dark" and appearance == "auto" and key in dark_colors:
            out[key] = (dark_colors[key], "darkTokens")
        elif key in token_colors:
            out[key] = (token_colors[key], "tokens")
        elif key == "onAccent":
            out[key] = (None, "computed")
        else:
            out[key] = (DEFAULT_THEME_COLORS[mode][key], "default")
    return out


def evaluate_readability(mode: str, resolved: Dict[str, Tuple[Optional[str], str]]) -> Dict[str, Any]:
    """按 FALLBACK_ORDER 逐个检查前景 Token；不达标先换默认主题同模式的值，仍不达标再取黑/白中更好者。"""
    base = _rgba(MODE_BASE_COLOR[mode])[:3]
    bg = _over(_rgba(resolved["background"][0]), base)  # type: ignore[arg-type]
    surface = _over(_rgba(resolved["surface"][0]), bg)  # type: ignore[arg-type]
    current: Dict[str, Optional[str]] = {k: v[0] for k, v in resolved.items()}
    sources = {k: v[1] for k, v in resolved.items()}

    def backdrop(name: str) -> Color:
        if name == "background":
            return bg
        if name == "surface":
            return surface
        return _over(_rgba(current["accent"]), bg)  # type: ignore[arg-type]

    def measure(token: str, value: str) -> List[Tuple[str, str, float, float]]:
        out = []
        for bd_name, minimum in CONTRAST_RULES[token]:
            b = backdrop(bd_name)
            out.append((bd_name, rgb_hex(b), contrast_ratio(_over(_rgba(value), b), b), minimum))
        return out

    def black_or_white(token: str) -> str:
        best, best_min = "#FFFFFF", -1.0
        for cand in ("#FFFFFF", "#000000"):  # 相等时取白色
            m = min(r for _, _, r, _ in measure(token, cand))
            if m > best_min:
                best, best_min = cand, m
        return best

    checks: List[Dict[str, Any]] = []
    fallbacks: List[Dict[str, Any]] = []
    for token in FALLBACK_ORDER:
        if token == "onAccent" and current["onAccent"] is None:
            current["onAccent"] = black_or_white("onAccent")  # 缺省：黑/白中与 accent 对比度更高者
        original = current[token]
        assert original is not None
        before = measure(token, original)
        failed = [x for x in before if x[2] < x[3]]
        final, method = original, None
        if failed:
            candidate = DEFAULT_THEME_COLORS[mode][token]
            if all(r >= m for _, _, r, m in measure(token, candidate)):
                final, method = candidate, "default"
            else:
                final, method = black_or_white(token), "blackOrWhite"
            current[token] = final
        after = measure(token, final)
        for (bd_name, bd_hex, r0, minimum), (_, _, r1, _) in zip(before, after):
            checks.append({
                "foreground": token, "backdrop": bd_name, "minimum": minimum,
                "foregroundColor": original, "foregroundSource": sources[token], "backdropColor": bd_hex,
                "ratio": round(r0, 2), "pass": r0 >= minimum,
                "finalForegroundColor": final, "finalRatio": round(r1, 2), "finalPass": r1 >= minimum,
            })
        if failed:
            fallbacks.append({
                "mode": mode, "token": token, "from": original, "fromSource": sources[token],
                "to": final, "method": method,
                "failedPairs": [{"backdrop": b, "ratio": round(r, 2), "minimum": m} for b, _, r, m in failed],
                "minRatioBefore": round(min(r for _, _, r, _ in before), 2),
                "minRatioAfter": round(min(r for _, _, r, _ in after), 2),
                "resolved": all(r >= m for _, _, r, m in after),
            })
    colors = {k: {"value": current[k], "source": sources[k]} for k in COLOR_TOKENS}
    return {"mode": mode, "colors": colors, "checks": checks, "fallbacks": fallbacks}


def appearance_resolution(appearance: str) -> List[Dict[str, Any]]:
    """用户策略 × 系统外观 → 实际渲染模式，以及是否因主题缺该模式而改用默认主题颜色。"""
    rows = []
    modes = declared_modes(appearance)
    for policy, label in (("system", "跟随系统"), ("light", "强制浅色"), ("dark", "强制深色")):
        row: Dict[str, Any] = {"policy": policy, "policyLabel": label}
        for system in ("light", "dark"):
            if policy == "system":
                mode = system if appearance == "auto" else appearance
            else:
                mode = policy
            row["system" + system.capitalize()] = {"mode": mode, "themeColors": mode in modes}
        rows.append(row)
    return rows


def crop_window(img_w: int, img_h: int, view_w: float, view_h: float,
                fx: float, fy: float) -> Tuple[float, float, float, float]:
    """背景按 cover 铺满时，图片上可见区域（归一化坐标 x0, x1, y0, y1）。裁切窗口以 focus 为中心，碰边时推回。"""
    ri, rv = img_w / float(img_h), view_w / float(view_h)
    if ri > rv:  # 图片更“宽”：左右被裁
        fw = rv / ri
        x0 = min(max(fx - fw / 2, 0.0), 1.0 - fw)
        return x0, x0 + fw, 0.0, 1.0
    fh = ri / rv  # 图片更“高”：上下被裁
    y0 = min(max(fy - fh / 2, 0.0), 1.0 - fh)
    return 0.0, 1.0, y0, y0 + fh


def background_safe_area(img_w: int, img_h: int, focus: Tuple[float, float]) -> Dict[str, Any]:
    windows = []
    for label, vw, vh in CROP_VIEWPORTS:
        x0, x1, y0, y1 = crop_window(img_w, img_h, vw, vh, focus[0], focus[1])
        windows.append({"viewport": label, "x": [round(x0, 3), round(x1, 3)], "y": [round(y0, 3), round(y1, 3)]})
    sx0 = max(w["x"][0] for w in windows)
    sx1 = min(w["x"][1] for w in windows)
    sy0 = max(w["y"][0] for w in windows)
    sy1 = min(w["y"][1] for w in windows)
    safe = None
    if sx1 > sx0 and sy1 > sy0:
        safe = {"x": [sx0, sx1], "y": [sy0, sy1], "areaFraction": round((sx1 - sx0) * (sy1 - sy0), 3)}
    return {"imageSize": [img_w, img_h], "focus": list(focus), "windows": windows, "safeArea": safe}


# ---------------------------------------------------------------------------
# 读取包：压缩包与目录
# ---------------------------------------------------------------------------
class _Entry(object):
    __slots__ = ("name", "is_dir", "data", "flagged", "ignored", "data_start")

    def __init__(self, name: str, is_dir: bool = False, data: Optional[bytes] = None,
                 flagged: bool = False, ignored: bool = False) -> None:
        self.name = name
        self.is_dir = is_dir
        self.data = data
        self.flagged = flagged
        self.ignored = ignored
        self.data_start = 0


_LOCAL_HEADER = struct.Struct("<4sHHHHHIIIHH")  # 30 字节


def _inflate_limited(comp: memoryview, compress_size: int, budget: int) -> Tuple[str, Any]:
    """分块解压 raw deflate 数据，边解边数实际字节：
    超过 zip bomb 阈值返回 ('bomb', n)，超过总预算返回 ('total', n)，数据坏返回 ('corrupt', 说明)。"""
    d = zlib.decompressobj(-zlib.MAX_WBITS)
    out = bytearray()
    bomb_threshold = max(ZIP_BOMB_MIN_BYTES, ZIP_BOMB_RATIO * max(compress_size, 1))
    chunk = 64 * KB
    pos, n, flushed = 0, len(comp), False
    try:
        while not d.eof:
            if d.unconsumed_tail:
                piece = d.decompress(d.unconsumed_tail, chunk)
            elif pos < n:
                piece = d.decompress(comp[pos:pos + chunk], chunk)
                pos += chunk
            elif not flushed:
                piece = d.flush()
                flushed = True
            else:
                break
            out += piece
            if len(out) > bomb_threshold:
                return "bomb", len(out)
            if len(out) > budget:
                return "total", len(out)
    except zlib.error as exc:
        return "corrupt", "deflate 数据解压失败（%s）" % exc
    if not d.eof:
        return "corrupt", "deflate 数据流不完整（文件可能被截断）"
    return "ok", bytes(out)


def _read_archive(blob: bytes, rep: Report) -> Optional[List[_Entry]]:
    """压缩包安全校验第一段：大小、结构、条目数、路径、符号链接、加密、重叠、实际解压大小、zip bomb、CRC。
    返回 None 表示遇到了不能继续的错误（已记录）。"""
    rep.package["archiveBytes"] = len(blob)
    if len(blob) > MAX_ARCHIVE_BYTES:
        rep.error("archiveTooLarge", "压缩包有 %s，超过上限 20 MB。" % format_bytes(len(blob)))
        return None
    try:
        zf = zipfile.ZipFile(io.BytesIO(blob))
        infos = zf.infolist()
    except Exception as exc:  # zipfile 对坏数据可能抛多种异常
        rep.error("corruptArchive", "无法解析 ZIP 结构（%s）。文件可能被截断，或者根本不是 ZIP。" % exc)
        return None
    rep.package["entryCount"] = len(infos)
    if len(infos) > MAX_ENTRIES:
        rep.error("tooManyEntries", "压缩包有 %d 个条目，超过上限 %d（目录条目、__MACOSX/、.DS_Store 也计入）。"
                  % (len(infos), MAX_ENTRIES))
        return None

    entries: List[_Entry] = []
    seen: Dict[str, str] = {}
    for zi in infos:
        name = zi.orig_filename
        entry = _Entry(name, is_dir=name.endswith("/"), ignored=is_ignored_path(name))
        shown = _printable(name)
        problem = entry_path_problem(name)
        if problem:
            rep.error("unsafePath", "条目“%s”%s。" % (shown, problem), shown)
            entry.flagged = True
        if stat.S_ISLNK((zi.external_attr >> 16) & 0xFFFF):
            rep.error("symlinkNotAllowed", "条目“%s”是符号链接。" % shown, shown)
            entry.flagged = True
        if zi.flag_bits & 0x1:
            rep.error("encryptedEntry", "条目“%s”已加密，主题包不能加密。" % shown, shown)
            entry.flagged = True
        key = name.casefold()
        if key in seen:
            rep.error("unsafePath", "条目“%s”与“%s”重名（不区分大小写），解压时会互相覆盖。"
                      % (shown, _printable(seen[key])), shown)
            entry.flagged = True
        else:
            seen[key] = name
        entries.append(entry)

    # 本地文件头与数据区：名称一致、不越界、互不重叠（重叠是 zip bomb 的一种手法）
    spans: List[Tuple[int, int, str]] = []
    for zi, entry in zip(infos, entries):
        off = zi.header_offset
        if off < 0 or off + _LOCAL_HEADER.size > len(blob):
            rep.error("corruptArchive", "条目“%s”的本地文件头位置越界。" % _printable(zi.orig_filename))
            return None
        sig, _ver, lflags, lmethod, _t, _d, _crc, _cs, _us, nlen, elen = _LOCAL_HEADER.unpack_from(blob, off)
        if sig != b"PK\x03\x04":
            rep.error("corruptArchive", "条目“%s”的本地文件头签名错误。" % _printable(zi.orig_filename))
            return None
        # 按字节比较本地头与中央目录里的文件名（中央目录名按其 UTF-8 标志位还原成字节）
        cname = zi.orig_filename.encode("utf-8" if zi.flag_bits & 0x800 else "cp437", "surrogateescape")
        if blob[off + 30:off + 30 + nlen] != cname or lmethod != zi.compress_type:
            rep.error("corruptArchive", "条目“%s”的本地文件头与中央目录不一致。" % _printable(zi.orig_filename))
            return None
        entry.data_start = off + 30 + nlen + elen
        end = entry.data_start + zi.compress_size
        if end > len(blob):
            rep.error("corruptArchive", "条目“%s”的数据超出文件末尾（文件可能被截断）。" % _printable(zi.orig_filename))
            return None
        spans.append((off, end, zi.orig_filename))
    spans.sort()
    for (_a0, a1, an), (b0, _b1, bn) in zip(spans, spans[1:]):
        if b0 < a1:
            rep.error("zipBomb", "条目“%s”与“%s”的数据区重叠（重叠式 zip bomb）。" % (_printable(an), _printable(bn)))
            return None
    start_dir = getattr(zf, "start_dir", None)
    if spans and isinstance(start_dir, int) and spans[-1][1] > start_dir:
        rep.error("corruptArchive", "条目数据与中央目录重叠。")
        return None

    # 按实际解出的字节计数（不信头部声明的大小）
    total = 0
    for zi, entry in zip(infos, entries):
        if entry.flagged or entry.is_dir:
            continue
        shown = _printable(zi.orig_filename)
        comp = memoryview(blob)[entry.data_start:entry.data_start + zi.compress_size]
        if zi.compress_type == zipfile.ZIP_STORED:
            if total + len(comp) > MAX_EXPANDED_BYTES:
                rep.error("expandedTooLarge", "展开到“%s”时累计超过 60 MB。" % shown)
                return None
            data = bytes(comp)
        elif zi.compress_type == zipfile.ZIP_DEFLATED:
            kind, value = _inflate_limited(comp, zi.compress_size, MAX_EXPANDED_BYTES - total)
            if kind == "bomb":
                rep.error("zipBomb", "条目“%s”压缩后只有 %s，展开已超过 %s（压缩比 > %d:1 且展开 > 1 MB）。"
                          % (shown, format_bytes(zi.compress_size), format_bytes(value), ZIP_BOMB_RATIO), shown)
                return None
            if kind == "total":
                rep.error("expandedTooLarge", "展开到“%s”时累计超过 60 MB（按实际解出的字节计）。" % shown, shown)
                return None
            if kind == "corrupt":
                rep.error("corruptArchive", "条目“%s”：%s。" % (shown, value), shown)
                return None
            data = value
        else:
            rep.error("corruptArchive", "条目“%s”使用了不支持的压缩方法 %d（只支持 stored / deflate）。"
                      % (shown, zi.compress_type), shown)
            return None
        if len(data) != zi.file_size:
            rep.error("corruptArchive", "条目“%s”实际解出 %d 字节，与头部声明的 %d 字节不一致。"
                      % (shown, len(data), zi.file_size), shown)
            return None
        if (zlib.crc32(data) & 0xFFFFFFFF) != zi.CRC:
            rep.error("corruptArchive", "条目“%s”CRC 校验失败。" % shown, shown)
            return None
        total += len(data)
        entry.data = None if entry.ignored else data
    rep.package["expandedBytes"] = total
    return entries


def _scan_directory(top: str, rep: Report) -> Optional[List[_Entry]]:
    """目录源：不跟随符号链接；忽略 .DS_Store、__MACOSX/、._*；只收集文件（打包时也不写目录条目）。"""
    entries: List[_Entry] = []
    ignored: List[str] = []
    seen: Dict[str, str] = {}
    total = 0
    stack = [("", top)]
    while stack:
        rel_dir, abs_dir = stack.pop()
        with os.scandir(abs_dir) as it:
            items = sorted(it, key=lambda d: d.name)
        for de in items:
            rel = rel_dir + de.name
            if _is_ignored_in_directory(de.name):
                ignored.append(rel)
                continue
            key = rel.casefold()
            if key in seen:
                rep.error("unsafePath", "“%s”与“%s”重名（不区分大小写）。" % (rel, seen[key]), rel)
                continue
            seen[key] = rel
            if de.is_symlink():
                rep.error("symlinkNotAllowed", "“%s”是符号链接。" % _printable(rel), _printable(rel))
                entries.append(_Entry(rel, flagged=True))
                continue
            problem = entry_path_problem(rel)
            if problem:
                rep.error("unsafePath", "“%s”%s。" % (_printable(rel), problem), _printable(rel))
                entries.append(_Entry(rel, flagged=True))
                continue
            if de.is_dir(follow_symlinks=False):
                stack.append((rel + "/", de.path))
                continue
            if not de.is_file(follow_symlinks=False):
                rep.error("disallowedFile", "“%s”是特殊文件（管道、设备或套接字）。" % rel, rel)
                entries.append(_Entry(rel, flagged=True))
                continue
            file_count = sum(1 for e in entries if not e.is_dir) + 1
            if file_count > MAX_ENTRIES:
                rep.error("tooManyEntries", "目录里的文件超过 %d 个。" % MAX_ENTRIES)
                return None
            with open(de.path, "rb") as fh:
                data = fh.read(MAX_EXPANDED_BYTES - total + 1)
            total += len(data)
            if total > MAX_EXPANDED_BYTES:
                rep.error("expandedTooLarge", "目录内文件累计超过 60 MB（到“%s”为止）。" % rel, rel)
                return None
            entries.append(_Entry(rel, data=data))
    rep.package["entryCount"] = len(entries)
    rep.package["expandedBytes"] = total
    if ignored:
        rep.package["ignoredEntries"] = ignored
        rep.note("目录中有 %d 个系统生成的文件（.DS_Store、__MACOSX、._*）不会被打包。" % len(ignored))
    return entries


def _resolve_layout(entries: List[_Entry], rep: Report) -> Tuple[Optional[Dict[str, bytes]], set]:
    """确定主题根目录（根下 manifest.json，或唯一外层文件夹/manifest.json），并按位置与文件头分类。
    返回（允许的文件 {相对路径: 内容}，包内全部相对路径集合）。"""
    live = [e for e in entries if not e.ignored and not e.flagged]
    ignored = [e.name for e in entries if e.ignored]
    if ignored and rep.source_type == "archive":
        rep.package["ignoredEntries"] = ignored
        rep.note("已忽略 %d 个系统生成的条目（__MACOSX/、.DS_Store），它们仍计入条目数与展开大小。" % len(ignored))
    file_names = {e.name for e in live if not e.is_dir}
    root: Optional[str] = None
    if "manifest.json" in file_names:
        root = ""
    else:
        tops = {e.name.split("/", 1)[0] for e in live}
        if len(tops) == 1:
            top = next(iter(tops))
            if top + "/manifest.json" in file_names:
                root = top + "/"
    if root is None:
        rep.error("manifestMissing", "找不到 manifest.json：它必须在包的根目录，或者在唯一的外层文件夹里（例如 Noir/manifest.json）。")
        return None, set()
    rep.package["root"] = root or "/"
    if root:
        rep.note("包外面套了一层文件夹“%s”，App 允许这种结构。" % root[:-1])
    files: Dict[str, bytes] = {}
    present: set = set()
    for e in live:
        if root and not e.name.startswith(root):
            rep.error("disallowedFile", "“%s”在主题根目录“%s”之外。" % (e.name, root), e.name)
            continue
        rel = e.name[len(root):]
        if e.is_dir:
            if rel == "" or rel.startswith("assets/"):
                continue
            rep.error("disallowedFile", "目录“%s”不允许：包里只能有 manifest.json 和 assets/。" % e.name, e.name)
            continue
        present.add(rel)
        kind = _exec_kind(rel, e.data)
        if kind:
            rep.error("disallowedFile", "“%s”是%s，主题包不允许包含任何代码。" % (e.name, kind), e.name)
            continue
        if rel == "manifest.json":
            files[rel] = e.data or b""
            continue
        if not rel.startswith("assets/"):
            rep.error("disallowedFile", "“%s”位置不对：根目录只能有 manifest.json，图片放在 assets/ 下。" % e.name, e.name)
            continue
        if sniff_image(e.data) is None:
            hint = "（这是 macOS 资源分叉文件，请删除或用 package_theme.py 打包）" if os.path.basename(rel).startswith("._") else ""
            rep.error("disallowedFile", "“%s”不是 PNG / JPEG / WebP / HEIC 图片（按文件头识别，不看扩展名）%s。"
                      % (e.name, hint), e.name)
            continue
        files[rel] = e.data or b""
    for rel in sorted(present):
        if any(ord(c) > 0x7E for c in rel):
            rep.warn("nonAsciiPath", "“%s”含非 ASCII 字符；建议文件名只用小写字母、数字、- 和 _。" % rel, rel)
    return files, present


def _check_images(files: Dict[str, bytes], rep: Report) -> Dict[str, Dict[str, Any]]:
    """assets/ 下每张图：文件头尺寸 ≤ 4096×4096，再用 Pillow 完整解码（HEIC 只查文件头）。"""
    info: Dict[str, Dict[str, Any]] = {}
    heic_seen = False
    for rel in sorted(files):
        if rel == "manifest.json":
            continue
        data = files[rel]
        fmt = sniff_image(data)
        if fmt is None:  # 前一步已经排除，这里只是防御
            continue
        item: Dict[str, Any] = {"path": rel, "format": fmt, "bytes": len(data), "usedBy": []}
        info[rel] = item
        try:
            w, h = image_dimensions(data, fmt)
        except (ImageHeaderError, struct.error, IndexError) as exc:
            rep.error("assetInvalidImage", "“%s”看起来是 %s，但文件头损坏：%s。" % (rel, FORMAT_LABEL[fmt], exc), rel)
            item["valid"] = False
            continue
        item["width"], item["height"] = w, h
        if w > MAX_IMAGE_SIDE or h > MAX_IMAGE_SIDE:
            rep.error("assetTooLarge", "“%s”尺寸 %d×%d，超过上限 4096×4096 像素。" % (rel, w, h), rel)
            item["valid"] = False
            continue
        problem = _pil_decode_problem(data, fmt, (w, h))
        if problem:
            rep.error("assetInvalidImage", "“%s”：%s。" % (rel, problem), rel)
            item["valid"] = False
            continue
        item["valid"] = True
        heic_seen = heic_seen or fmt == "heic"
    if heic_seen:
        rep.note("HEIC 图片只校验了文件头和尺寸（Pillow 没有 HEIC 解码器），请在设备上确认能正常显示。")
    if _PILImage is None:
        rep.note("没有安装 Pillow：图片只校验了文件头和尺寸，没有做完整解码。")
    return info


# ---------------------------------------------------------------------------
# manifest
# ---------------------------------------------------------------------------
class _DuplicateKey(ValueError):
    def __init__(self, key: str) -> None:
        ValueError.__init__(self, key)
        self.key = key


def _no_duplicate_pairs(pairs: List[Tuple[str, Any]]) -> Dict[str, Any]:
    obj: Dict[str, Any] = {}
    for k, v in pairs:
        if k in obj:
            raise _DuplicateKey(k)
        obj[k] = v
    return obj


def _reject_constant(name: str) -> Any:
    raise ValueError("JSON 不允许 %s" % name)


# JSON 里不成对的 \uD800–\uDFFF 转义：Python 会照收，但它不是合法的 Unicode 文本，Swift 的 JSON 解析会拒绝
_LONE_SURROGATE = re.compile(r"[\ud800-\udfff]")


def parse_manifest_bytes(data: bytes, rep: Report) -> Optional[Dict[str, Any]]:
    if len(data) > MAX_MANIFEST_BYTES:
        rep.error("manifestInvalid", "manifest.json 有 %s，超过上限 256 KB。" % format_bytes(len(data)), "manifest.json")
        return None
    if data.startswith(b"\xef\xbb\xbf"):
        data = data[3:]
        rep.note("manifest.json 带 UTF-8 BOM，已忽略（建议保存为不带 BOM 的 UTF-8）。")
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as exc:
        rep.error("manifestInvalid", "manifest.json 不是合法的 UTF-8（第 %d 字节附近）。" % exc.start, "manifest.json")
        return None
    try:
        obj = json.loads(text, object_pairs_hook=_no_duplicate_pairs, parse_constant=_reject_constant)
    except _DuplicateKey as exc:
        rep.error("manifestInvalid", "manifest.json 中键 “%s” 在同一个对象里出现了不止一次。" % exc.key, "manifest.json")
        return None
    except json.JSONDecodeError as exc:
        rep.error("manifestInvalid", "manifest.json 不是合法 JSON：第 %d 行第 %d 列，%s。" % (exc.lineno, exc.colno, exc.msg),
                  "manifest.json")
        return None
    except (ValueError, RecursionError) as exc:
        rep.error("manifestInvalid", "manifest.json 不是合法 JSON：%s。" % exc, "manifest.json")
        return None
    if not isinstance(obj, dict):
        rep.error("manifestInvalid", "manifest.json 顶层必须是 JSON 对象（{ ... }）。", "manifest.json")
        return None
    for where, s in _walk_strings(obj, ""):
        if _LONE_SURROGATE.search(s):
            # 位置里的键名本身也可能带代理项，转成 \udxxx 文本再输出
            where = where.encode("utf-8", "backslashreplace").decode("utf-8")
            rep.error("manifestInvalid", "manifest.json 在 %s 处含有不成对的 UTF-16 代理项转义（\\uD800–\\uDFFF），"
                      "不是合法的 Unicode 文本。" % where, "manifest.json")
            return None
    return obj


def _walk_strings(value: Any, path: str) -> Iterator[Tuple[str, str]]:
    if isinstance(value, str):
        yield path, value
    elif isinstance(value, dict):
        for k, v in value.items():
            sub = "%s.%s" % (path, k) if path else k
            yield sub + "（键名）", k
            for item in _walk_strings(v, sub):
                yield item
    elif isinstance(value, list):
        for i, v in enumerate(value):
            for item in _walk_strings(v, "%s[%d]" % (path, i)):
                yield item


class _ManifestChecker(object):
    def __init__(self, m: Dict[str, Any], rep: Report, app_version: Tuple[int, int, int]) -> None:
        self.m = m
        self.rep = rep
        self.app_version = app_version
        self.summary = rep.manifest

    # ---- 通用字段检查 ----
    def number(self, obj: Dict[str, Any], key: str, lo: float, hi: float, default: float, prefix: str) -> float:
        path = "%s.%s" % (prefix, key)
        v = obj.get(key, _MISSING)
        if v is _MISSING:
            return default
        if not _is_number(v):
            self.rep.warn("invalidOptionalValue", "%s = %s 不是数字，App 会忽略并使用默认值 %s。"
                          % (path, _show(v), _fmt_num(default)), path)
            return default
        if v < lo or v > hi:
            clamped = min(max(v, lo), hi)
            self.rep.warn("valueClamped", "%s = %s 超出范围 %s–%s，App 会钳制为 %s。"
                          % (path, _fmt_num(v), _fmt_num(lo), _fmt_num(hi), _fmt_num(clamped)), path)
            return clamped
        return v

    def enum(self, obj: Dict[str, Any], key: str, choices: Sequence[str], default: Optional[str],
             prefix: str) -> Optional[str]:
        path = "%s.%s" % (prefix, key) if prefix else key
        v = obj.get(key, _MISSING)
        if v is _MISSING:
            return default
        if isinstance(v, str) and v in choices:
            return v
        fallback = "默认值 %s" % default if default is not None else "App 默认样式"
        self.rep.warn("invalidOptionalValue", "%s = %s 不是可选值（%s），App 会忽略并使用%s。"
                      % (path, _show(v), " / ".join(choices), fallback), path)
        return default

    def optional_text(self, key: str, limit: int) -> Optional[str]:
        v = self.m.get(key, _MISSING)
        if v is _MISSING:
            return None
        if not isinstance(v, str):
            self.rep.warn("invalidOptionalValue", "%s 必须是字符串，App 会忽略它。" % key, key)
            return None
        if len(v) > limit:
            self.rep.warn("invalidOptionalValue", "%s 有 %d 个字符，超过上限 %d（按 Unicode 标量计数），App 会忽略它。"
                          % (key, len(v), limit), key)
            return None
        return v

    # ---- 主流程 ----
    def run(self) -> Optional[Dict[str, Any]]:
        m, rep = self.m, self.rep
        sv = m.get("schemaVersion", _MISSING)
        if sv is _MISSING:
            rep.error("manifestInvalid", "缺少必填字段 schemaVersion（v1 主题写 1）。", "schemaVersion")
        elif not _is_int(sv):
            rep.error("manifestInvalid", "schemaVersion 必须是整数 1（不要写成 1.0 或 \"1\"），当前为 %s。" % _show(sv),
                      "schemaVersion")
        elif sv < 1:
            rep.error("manifestInvalid", "schemaVersion 必须 ≥ 1，当前为 %d。" % sv, "schemaVersion")
        elif sv > SUPPORTED_SCHEMA_VERSION:
            self.summary["schemaVersion"] = sv
            rep.error("unsupportedSchemaVersion", "schemaVersion = %d，App 只支持 %d。这个主题需要更新版本的 App。"
                      % (sv, SUPPORTED_SCHEMA_VERSION), "schemaVersion")
            return None  # 不再按 v1 解释其余字段
        else:
            self.summary["schemaVersion"] = sv

        for path, text in _walk_strings(m, ""):
            if isinstance(text, str):
                try:
                    text.encode("utf-8")
                except UnicodeEncodeError:
                    rep.error("manifestInvalid", "%s 含有无效的 Unicode（孤立的代理字符）。" % path, path)
                    continue
            found = URL_PATTERN.search(text)
            if found:
                excerpt = text[max(0, found.start() - 10):found.end() + 30]
                rep.error("embeddedURL", "%s 包含 URL（“…%s…”）。主题包不允许内嵌任何网址，作者主页等信息也不能写。"
                          % (path, excerpt), path)

        self.check_identity()
        appearance = self.check_presentation()
        token_colors, required_ok = self.check_tokens()
        dark_colors = self.check_dark_tokens(appearance)
        assets = self.check_assets()
        known = set(ROOT_FIELDS)
        for key in m:
            if key not in known:
                rep.warn("unknownField", "根字段 “%s” 不是 v1 定义的字段，App 会忽略（兼容风险）。" % key, key)
        return {
            "appearance": appearance,
            "layoutId": self.summary.get("layoutId", DEFAULT_LAYOUT_ID),
            "tokenColors": token_colors,
            "darkColors": dark_colors,
            "requiredColorsOk": required_ok,
            "assets": assets,
        }

    def check_identity(self) -> None:
        m, rep, s = self.m, self.rep, self.summary
        tid = m.get("id", _MISSING)
        if tid is _MISSING:
            rep.error("manifestInvalid", "缺少必填字段 id（反向域名，例如 com.yourname.theme.noir）。", "id")
        elif not isinstance(tid, str):
            rep.error("manifestInvalid", "id 必须是字符串。", "id")
        elif tid.lower().startswith(RESERVED_ID_PREFIX):
            s["id"] = tid
            rep.error("reservedId", "id “%s” 使用了保留前缀 app.musicmate.（只给内置主题用），请换成你自己的反向域名。" % tid, "id")
        elif len(tid) > ID_MAX_LENGTH:
            rep.error("manifestInvalid", "id 有 %d 个字符，超过上限 %d。" % (len(tid), ID_MAX_LENGTH), "id")
        elif not ID_PATTERN.fullmatch(tid):
            rep.error("manifestInvalid", "id “%s” 格式不对：只能用小写字母、数字、- 和 .，至少三段，例如 com.yourname.theme.noir。"
                      % tid, "id")
        else:
            s["id"] = tid

        name = m.get("name", _MISSING)
        if name is _MISSING:
            rep.error("manifestInvalid", "缺少必填字段 name（1–40 个字符）。", "name")
        elif not isinstance(name, str) or not name.strip():
            rep.error("manifestInvalid", "name 必须是非空字符串。", "name")
        elif len(name) > NAME_MAX_LENGTH:
            rep.error("manifestInvalid", "name 有 %d 个字符，超过上限 %d（按 Unicode 标量计数）。" % (len(name), NAME_MAX_LENGTH),
                      "name")
        else:
            s["name"] = name

        for key, limit in (("author", AUTHOR_MAX_LENGTH), ("description", DESCRIPTION_MAX_LENGTH)):
            v = self.optional_text(key, limit)
            if v is not None:
                s[key] = v

        version = m.get("version", _MISSING)
        if version is _MISSING:
            rep.error("manifestInvalid", "缺少必填字段 version（主版本.次版本.修订号，例如 1.0.0）。", "version")
        elif parse_version(version) is None:
            rep.error("manifestInvalid", "version = %s 格式不对，必须是 主版本.次版本.修订号（例如 1.0.0）。" % _show(version),
                      "version")
        else:
            s["version"] = version

        mav = m.get("minAppVersion", _MISSING)
        if mav is not _MISSING:
            parsed = parse_version(mav)
            if parsed is None:
                rep.error("manifestInvalid", "minAppVersion = %s 格式不对，必须是 主版本.次版本.修订号（例如 1.0.0）。" % _show(mav),
                          "minAppVersion")
            else:
                s["minAppVersion"] = mav
                if parsed > self.app_version:
                    rep.error("appVersionTooLow", "主题要求 App ≥ %s，当前 App 版本是 %s。"
                              % (mav, ".".join(str(x) for x in self.app_version)), "minAppVersion")

    def check_presentation(self) -> str:
        m, rep, s = self.m, self.rep, self.summary
        layout = m.get("layoutId", _MISSING)
        if layout is _MISSING:
            s["layoutId"] = DEFAULT_LAYOUT_ID
        elif isinstance(layout, str) and layout in LAYOUT_IDS:
            s["layoutId"] = layout
        else:
            s["layoutId"] = DEFAULT_LAYOUT_ID
            rep.warn("unknownLayoutId", "layoutId = %s 不是 1.0 提供的布局（%s），App 会回退为 classic。"
                     % (_show(layout), " / ".join(LAYOUT_IDS)), "layoutId")
        appearance = self.enum(m, "appearance", APPEARANCES, DEFAULT_APPEARANCE, "") or DEFAULT_APPEARANCE
        s["appearance"] = appearance
        s["declaredModes"] = list(declared_modes(appearance))
        s["motionPreset"] = self.enum(m, "motionPreset", MOTION_PRESETS, DEFAULT_MOTION_PRESET, "")

        motion = m.get("motion", _MISSING)
        eff_motion = {k: v[2] for k, v in MOTION_FIELDS.items()}
        if motion is not _MISSING:
            if not isinstance(motion, dict):
                rep.warn("invalidOptionalValue", "motion 必须是对象（{\"intensity\": 0.5, \"duration\": 0.35}），App 会忽略它。",
                         "motion")
            else:
                for key, (lo, hi, default) in MOTION_FIELDS.items():
                    eff_motion[key] = self.number(motion, key, lo, hi, default, "motion")
                for key in motion:
                    if key not in MOTION_FIELDS:
                        rep.warn("unknownField", "motion.%s 不是 v1 定义的字段，App 会忽略。" % key, "motion." + key)
        s["motion"] = eff_motion

        dyn = m.get("dynamicArtworkColors", _MISSING)
        if dyn is _MISSING:
            s["dynamicArtworkColors"] = False
        elif isinstance(dyn, bool):
            s["dynamicArtworkColors"] = dyn
        else:
            s["dynamicArtworkColors"] = False
            rep.warn("invalidOptionalValue", "dynamicArtworkColors 必须是 true 或 false，App 会按 false 处理。",
                     "dynamicArtworkColors")

        icon = m.get("suggestedAppIconId", _MISSING)
        if icon is _MISSING:
            s["suggestedAppIconId"] = None
            s["appIconSwitch"] = False
        else:
            s["suggestedAppIconId"] = icon
            s["appIconSwitch"] = isinstance(icon, str) and icon in APP_ICON_IDS
            if not s["appIconSwitch"]:
                rep.warn("unknownAppIconId", "suggestedAppIconId = %s 不是预置图标（%s）。主题照常可用，但开启“图标跟随主题”时"
                         "App 不会切换图标，并会提示用户。" % (_show(icon), " / ".join(APP_ICON_IDS)), "suggestedAppIconId")
        return appearance

    def check_tokens(self) -> Tuple[Dict[str, str], bool]:
        m, rep = self.m, self.rep
        tokens = m.get("tokens", _MISSING)
        colors: Dict[str, str] = {}
        if tokens is _MISSING:
            rep.error("manifestInvalid", "缺少必填字段 tokens（颜色、字体、形状 Token 对象）。", "tokens")
            return colors, False
        if not isinstance(tokens, dict):
            rep.error("manifestInvalid", "tokens 必须是 JSON 对象。", "tokens")
            return colors, False
        required_ok = True
        for key in REQUIRED_COLOR_TOKENS:
            v = tokens.get(key, _MISSING)
            path = "tokens." + key
            if v is _MISSING:
                rep.error("missingRequiredToken", "缺少必填颜色 %s。" % path, path)
                required_ok = False
            elif not (isinstance(v, str) and COLOR_PATTERN.fullmatch(v)):
                rep.error("invalidToken", "%s = %s 不是合法颜色（#RRGGBB 或 #RRGGBBAA）。" % (path, _show(v)), path)
                required_ok = False
            else:
                colors[key] = v.upper()
        for key in OPTIONAL_COLOR_TOKENS:
            v = tokens.get(key, _MISSING)
            if v is _MISSING:
                continue
            path = "tokens." + key
            if isinstance(v, str) and COLOR_PATTERN.fullmatch(v):
                colors[key] = v.upper()
            else:
                fallback = "黑/白中与 accent 对比度更高者" if key == "onAccent" else "默认主题同模式的值"
                rep.warn("invalidOptionalValue", "%s = %s 不是合法颜色，App 会忽略并使用%s。" % (path, _show(v), fallback), path)
        style: Dict[str, Any] = {}
        for key, (lo, hi, default) in NUMBER_TOKENS.items():
            style[key] = self.number(tokens, key, lo, hi, default, "tokens")
        for key, (choices, default) in ENUM_TOKENS.items():
            style[key] = self.enum(tokens, key, choices, default, "tokens")
        for key in tokens:
            if key not in TOKEN_KEYS:
                rep.warn("unknownField", "tokens.%s 不是 v1 定义的 Token，App 会忽略（兼容风险）。" % key, "tokens." + key)
        self.summary["style"] = style
        return colors, required_ok

    def check_dark_tokens(self, appearance: str) -> Dict[str, str]:
        m, rep = self.m, self.rep
        dark = m.get("darkTokens", _MISSING)
        colors: Dict[str, str] = {}
        if dark is _MISSING:
            if appearance == "auto":
                rep.note("appearance 为 auto 且没有 darkTokens：深色模式沿用 tokens 中的颜色。")
            return colors
        if not isinstance(dark, dict):
            rep.warn("invalidOptionalValue", "darkTokens 必须是 JSON 对象，App 会忽略它。", "darkTokens")
            return colors
        if appearance != "auto":
            rep.warn("darkTokensIgnored", "appearance 为 %s，darkTokens 只在 auto 时作为深色覆盖值，App 会忽略它。" % appearance,
                     "darkTokens")
            return colors
        for key, v in dark.items():
            path = "darkTokens." + key
            if key in COLOR_TOKENS:
                if isinstance(v, str) and COLOR_PATTERN.fullmatch(v):
                    colors[key] = v.upper()
                else:
                    rep.warn("invalidOptionalValue", "%s = %s 不是合法颜色，App 会忽略，深色模式沿用 tokens.%s（未声明则用默认值）。"
                             % (path, _show(v), key), path)
            elif key in TOKEN_KEYS:
                rep.warn("invalidOptionalValue", "darkTokens 只接受颜色键；%s 会被忽略（字体与形状只在 tokens 里写，两种模式共用）。"
                         % key, path)
            else:
                rep.warn("unknownField", "%s 不是 v1 定义的 Token，App 会忽略（兼容风险）。" % path, path)
        return colors

    def check_assets(self) -> Dict[str, Dict[str, Any]]:
        m, rep = self.m, self.rep
        assets = m.get("assets", _MISSING)
        refs: Dict[str, Dict[str, Any]] = {}
        if assets is _MISSING:
            rep.note("没有 assets：主题只用颜色、字体与形状 Token。建议至少提供 preview 预览图。")
            return refs
        if not isinstance(assets, dict):
            rep.error("manifestInvalid", "assets 必须是 JSON 对象。", "assets")
            return refs
        for slot, spec in assets.items():
            path = "assets." + slot
            ref: Dict[str, Any] = {}
            if slot == "preview":
                if not isinstance(spec, str):
                    rep.error("manifestInvalid", "assets.preview 必须是字符串路径，例如 \"assets/preview.webp\"。", path)
                    continue
                ref["path"] = spec
            elif slot in ASSET_OBJECT_SLOTS:
                if not isinstance(spec, dict):
                    rep.error("manifestInvalid", "%s 必须是对象，例如 {\"path\": \"assets/%s.png\"}。" % (path, slot), path)
                    continue
                allowed = ASSET_OBJECT_SLOTS[slot]
                for key in spec:
                    if key not in allowed:
                        rep.warn("unknownField", "%s.%s 不是 v1 定义的字段（%s 只支持 %s），App 会忽略。"
                                 % (path, key, slot, " / ".join(allowed)), "%s.%s" % (path, key))
                p = spec.get("path", _MISSING)
                if not isinstance(p, str):
                    rep.error("manifestInvalid", "%s.path 缺失或不是字符串。" % path, path + ".path")
                    continue
                ref["path"] = p
                if "focus" in allowed:
                    ref["focus"] = self.focus(spec, path)
                if "opacity" in allowed:
                    lo, hi, default = OPACITY_RANGE
                    ref["opacity"] = self.number(spec, "opacity", lo, hi, default, path)
            else:
                rep.warn("unknownField", "%s 不是 v1 支持的资源槽位（%s），App 会忽略。" % (path, " / ".join(ASSET_SLOTS)), path)
                continue
            problem = asset_path_problem(ref["path"])
            if problem:
                rep.error("unsafePath", "%s 的路径 %s %s。" % (path, _show(ref["path"]), problem), path)
                continue
            refs[slot] = ref
        return refs

    def focus(self, spec: Dict[str, Any], prefix: str) -> Tuple[float, float]:
        v = spec.get("focus", _MISSING)
        path = prefix + ".focus"
        if v is _MISSING:
            return FOCUS_DEFAULT
        if not (isinstance(v, list) and len(v) == 2 and all(_is_number(x) for x in v)):
            self.rep.warn("invalidOptionalValue", "%s 必须是两个 0–1 之间的数字 [x, y]，App 会使用默认值 [0.5, 0.5]。" % path, path)
            return FOCUS_DEFAULT
        out = []
        for i, x in enumerate(v):
            if x < 0 or x > 1:
                c = min(max(x, 0), 1)
                self.rep.warn("valueClamped", "%s[%d] = %s 超出范围 0–1，App 会钳制为 %s。" % (path, i, _fmt_num(x), _fmt_num(c)),
                              path)
                out.append(float(c))
            else:
                out.append(float(x))
        return out[0], out[1]


def _check_theme(manifest_bytes: bytes, files: Optional[Dict[str, bytes]], present: Optional[set],
                 images: Dict[str, Dict[str, Any]], rep: Report, app_version: Tuple[int, int, int]) -> None:
    """manifest 校验 → 资源引用 → 可读性 → 外观解析 → 背景裁切。files 为 None 表示只校验 manifest。"""
    m = parse_manifest_bytes(manifest_bytes, rep)
    if m is None:
        return
    theme = _ManifestChecker(m, rep, app_version).run()
    if theme is None:
        return
    layout = theme["layoutId"]
    refs = theme["assets"]

    if files is not None and present is not None:
        for slot, ref in refs.items():
            p = ref["path"]
            if p not in present:
                rep.error("assetMissing", "assets.%s 引用的 “%s” 在包内不存在（路径区分大小写）。" % (slot, p), "assets." + slot)
            elif p in images:
                images[p]["usedBy"].append(slot)
        for rel, item in sorted(images.items()):
            if not item["usedBy"]:
                rep.warn("assetUnused", "“%s” 没有被 manifest 引用，App 不会使用它，请删除以减小包体。" % rel, rel)
        disc = refs.get("vinylDisc")
        if disc and layout != "vinyl":
            rep.warn("assetUnusedByLayout", "assets.vinylDisc 只在 vinyl 布局使用；当前布局是 %s，这张图不会显示。" % layout,
                     "assets.vinylDisc")
        if disc and disc["path"] in images and images[disc["path"]].get("width"):
            w, h = images[disc["path"]]["width"], images[disc["path"]]["height"]
            if abs(w - h) > 0.02 * max(w, h):
                rep.warn("vinylDiscNotSquare", "唱片图 %d×%d 不是正方形，App 会按正方形绘制，可能变形或留边。" % (w, h),
                         "assets.vinylDisc")
        rep.assets = [images[k] for k in sorted(images)]
        bg = refs.get("background")
        if bg and bg["path"] in images and images[bg["path"]].get("valid"):
            img = images[bg["path"]]
            crop = background_safe_area(img["width"], img["height"], bg.get("focus", FOCUS_DEFAULT))
            crop["path"] = bg["path"]
            rep.background_crop = crop
    rep.manifest["assets"] = {slot: dict(ref) for slot, ref in refs.items()}

    appearance = theme["appearance"]
    rep.appearance_resolution = appearance_resolution(appearance)
    if appearance != "auto":
        other = "dark" if appearance == "light" else "light"
        rep.note("主题只声明了%s模式：用户强制%s时，颜色全部改用默认主题%s值，背景与纹理图不显示，形状与字体 Token 仍生效，"
                 "App 会提示。" % (MODE_LABEL[appearance], MODE_LABEL[other], MODE_LABEL[other]))
    if not theme["requiredColorsOk"]:
        return
    for mode in declared_modes(appearance):
        resolved = resolve_mode_colors(mode, appearance, theme["tokenColors"], theme["darkColors"])
        result = evaluate_readability(mode, resolved)
        rep.readability[mode] = result
        for fb in result["fallbacks"]:
            failed = "，".join("与 %s %.2f:1（要求 ≥ %s）" % (p["backdrop"], p["ratio"], "%.1f" % p["minimum"])
                              for p in fb["failedPairs"])
            src = {"tokens": "", "darkTokens": "（darkTokens）", "default": "（未声明，默认主题值）",
                   "computed": "（自动计算）"}[fb["fromSource"]]
            how = "默认主题同模式的值" if fb["method"] == "default" else "黑/白中对比度更高者"
            rep.warn("contrastFallback", "%s模式 %s %s%s %s，App 会回退为 %s（%s），回退后最低对比度 %.2f:1。"
                     % (MODE_LABEL[mode], fb["token"], fb["from"], src, failed, fb["to"], how, fb["minRatioAfter"]),
                     "%s.%s" % ("darkTokens" if fb["fromSource"] == "darkTokens" else "tokens", fb["token"]))
            if not fb["resolved"]:
                rep.warn("contrastUnresolved", "%s模式 %s 回退为 %s 后仍不达标（最低 %.2f:1）：background 与 surface 明暗差太大，"
                         "请调整这两个背景色。" % (MODE_LABEL[mode], fb["token"], fb["to"], fb["minRatioAfter"]),
                         "tokens." + fb["token"])


# ---------------------------------------------------------------------------
# 对外入口
# ---------------------------------------------------------------------------
def _app_version_tuple(app_version: str) -> Tuple[int, int, int]:
    parsed = parse_version(app_version)
    if parsed is None:
        raise ValueError("App 版本必须是 主版本.次版本.修订号，例如 1.0.0：%r" % app_version)
    return parsed


def validate_archive_bytes(blob: bytes, source: str, app_version: str = DEFAULT_APP_VERSION) -> Report:
    appv = _app_version_tuple(app_version)
    rep = Report(source, "archive", app_version)
    entries = _read_archive(blob, rep)
    if entries is None:
        return rep
    files, present = _resolve_layout(entries, rep)
    if files is None:
        return rep
    images = _check_images(files, rep)
    if "manifest.json" in files:
        _check_theme(files["manifest.json"], files, present, images, rep, appv)
    return rep


def validate_archive_file(path: str, app_version: str = DEFAULT_APP_VERSION) -> Report:
    size = os.path.getsize(path)
    if size > MAX_ARCHIVE_BYTES:  # 超限时不读入内存
        _app_version_tuple(app_version)
        rep = Report(path, "archive", app_version)
        rep.package["archiveBytes"] = size
        rep.error("archiveTooLarge", "压缩包有 %s，超过上限 20 MB。" % format_bytes(size))
        return rep
    with open(path, "rb") as fh:
        blob = fh.read()
    return validate_archive_bytes(blob, path, app_version)


def validate_directory(path: str, app_version: str = DEFAULT_APP_VERSION) -> Tuple[Report, Optional[Dict[str, bytes]]]:
    """校验主题源目录。返回（报告，将要打包的文件 {相对路径: 内容}）；目录结构不可用时文件为 None。"""
    appv = _app_version_tuple(app_version)
    rep = Report(path, "directory", app_version)
    entries = _scan_directory(path, rep)
    if entries is None:
        return rep, None
    files, present = _resolve_layout(entries, rep)
    if files is None:
        return rep, None
    images = _check_images(files, rep)
    if "manifest.json" in files:
        _check_theme(files["manifest.json"], files, present, images, rep, appv)
    archive_size = len(build_archive(files))
    rep.package["archiveBytes"] = archive_size
    rep.package["archiveBytesIsEstimate"] = True
    if archive_size > MAX_ARCHIVE_BYTES:
        rep.error("archiveTooLarge", "打包后约 %s，超过上限 20 MB。" % format_bytes(archive_size))
    return rep, files


def validate_manifest_file(path: str, app_version: str = DEFAULT_APP_VERSION) -> Report:
    appv = _app_version_tuple(app_version)
    rep = Report(path, "manifest", app_version)
    with open(path, "rb") as fh:
        data = fh.read(MAX_MANIFEST_BYTES + 1)
    rep.note("只校验了 manifest 本身：没有检查包结构、资源文件是否存在和图片尺寸。")
    _check_theme(data, None, None, {}, rep, appv)
    return rep


def validate_path(path: str, app_version: str = DEFAULT_APP_VERSION) -> Report:
    if os.path.isdir(path):
        return validate_directory(path, app_version)[0]
    if path.lower().endswith(".json"):
        return validate_manifest_file(path, app_version)
    return validate_archive_file(path, app_version)


# ---------------------------------------------------------------------------
# 可复现打包
# ---------------------------------------------------------------------------
FIXED_ZIP_DATE = (1980, 1, 1, 0, 0, 0)


def build_archive(files: Dict[str, bytes]) -> bytes:
    """ZIP（deflate, level 9）：manifest.json 在最前，其余按路径排序；时间戳、权限、来源系统固定，
    不写目录条目，同样的输入得到逐字节相同的输出。"""
    names = sorted(files, key=lambda n: (n != "manifest.json", n))
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        for name in names:
            info = zipfile.ZipInfo(name, date_time=FIXED_ZIP_DATE)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.create_system = 3
            info.external_attr = (stat.S_IFREG | 0o644) << 16
            zf.writestr(info, files[name], compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
    return buf.getvalue()


# ---------------------------------------------------------------------------
# 人类可读报告
# ---------------------------------------------------------------------------
def _width(s: str) -> int:
    return sum(2 if unicodedata.east_asian_width(c) in ("W", "F") else 1 for c in s)


def _pad(s: str, width: int) -> str:
    return s + " " * max(0, width - _width(s))


def _table(rows: List[List[str]], indent: str = "    ") -> List[str]:
    widths = [max(_width(r[i]) for r in rows) for i in range(len(rows[0]))]
    return [indent + "  ".join(_pad(c, widths[i]) for i, c in enumerate(r)).rstrip() for r in rows]


_SOURCE_TAG = {"tokens": "tokens", "darkTokens": "darkTokens", "default": "默认主题", "computed": "自动计算"}


def format_text(rep: Report) -> str:
    out: List[str] = []
    out.append("MusicMate 主题校验报告（validate_theme %s · manifest v%d · 对照 App 版本 %s）"
               % (TOOL_VERSION, SUPPORTED_SCHEMA_VERSION, rep.app_version))
    out.append("来源：%s（%s）" % (rep.source, SOURCE_LABEL.get(rep.source_type, rep.source_type)))
    m = rep.manifest
    if m.get("name") or m.get("id"):
        icon = m.get("suggestedAppIconId")
        icon_text = "未声明" if icon is None else ("%s" % icon if m.get("appIconSwitch") else "%s（非预置，不会切换）" % _show(icon))
        out.append("主题：%s · %s · v%s · 布局 %s · 外观 %s · 建议图标 %s"
                   % (m.get("name", "?"), m.get("id", "?"), m.get("version", "?"), m.get("layoutId", "?"),
                      m.get("appearance", "?"), icon_text))

    pkg = rep.package
    if pkg:
        out.append("")
        out.append("[包结构]")
        parts = []
        if "entryCount" in pkg:
            parts.append("%s %d 个（上限 %d）" % ("文件" if rep.source_type == "directory" else "条目", pkg["entryCount"], MAX_ENTRIES))
        if "expandedBytes" in pkg:
            parts.append("展开 %s（上限 60 MB）" % format_bytes(pkg["expandedBytes"]))
        if "archiveBytes" in pkg:
            est = "打包后约" if pkg.get("archiveBytesIsEstimate") else "压缩包"
            parts.append("%s %s（上限 20 MB）" % (est, format_bytes(pkg["archiveBytes"])))
        if parts:
            out.append("  " + "，".join(parts))
        if pkg.get("root") and pkg["root"] != "/":
            out.append("  主题根目录：%s" % pkg["root"])

    if rep.assets:
        out.append("")
        out.append("[资源]")
        rows = [["文件", "格式", "尺寸", "大小", "用于"]]
        for a in rep.assets:
            size = "%d×%d" % (a["width"], a["height"]) if a.get("width") else "-"
            rows.append([a["path"], FORMAT_LABEL.get(a["format"], a["format"]), size, format_bytes(a["bytes"]),
                         ", ".join(a["usedBy"]) or "（未引用）"])
        out.extend(_table(rows, "  "))

    if rep.readability:
        out.append("")
        out.append("[可读性] WCAG 2.x 对比度：正文 ≥ 4.5:1，次级文字与控件 ≥ 3.0:1；不达标的前景 Token 会回退，不拒绝导入")
        for mode in ("light", "dark"):
            res = rep.readability.get(mode)
            if not res:
                continue
            out.append("  %s模式" % MODE_LABEL[mode])
            rows = [["前景 / 下层", "前景色", "来源", "下层色", "对比度", "要求", "结果"]]
            for c in res["checks"]:
                if c["pass"]:
                    verdict = "通过"
                else:
                    verdict = "不达标 → %s 后 %.2f%s" % (c["finalForegroundColor"], c["finalRatio"],
                                                     "" if c["finalPass"] else "（仍不达标）")
                rows.append(["%s / %s" % (c["foreground"], c["backdrop"]), c["foregroundColor"],
                             _SOURCE_TAG[c["foregroundSource"]], c["backdropColor"], "%.2f" % c["ratio"],
                             "%.1f" % c["minimum"], verdict])
            out.extend(_table(rows))
            if res["fallbacks"]:
                out.append("    回退 %d 项：" % len(res["fallbacks"]))
                for fb in res["fallbacks"]:
                    how = "默认主题值" if fb["method"] == "default" else "黑/白"
                    out.append("      %s %s → %s（%s），最低对比度 %.2f → %.2f%s"
                               % (fb["token"], fb["from"], fb["to"], how, fb["minRatioBefore"], fb["minRatioAfter"],
                                  "" if fb["resolved"] else "（仍不达标）"))
            else:
                out.append("    回退：无")

    if rep.appearance_resolution:
        out.append("")
        out.append("[外观模式解析] 主题 appearance = %s（声明的模式：%s）"
                   % (m.get("appearance", "?"), "、".join(MODE_LABEL[x] for x in m.get("declaredModes", []))))

        def cell(c: Dict[str, Any]) -> str:
            if c["themeColors"]:
                return "%s（主题颜色）" % MODE_LABEL[c["mode"]]
            return "%s（默认主题颜色，隐藏背景/纹理图）" % MODE_LABEL[c["mode"]]

        rows = [["用户策略", "系统为浅色时", "系统为深色时"]]
        for r in rep.appearance_resolution:
            rows.append([r["policyLabel"], cell(r["systemLight"]), cell(r["systemDark"])])
        out.extend(_table(rows))

    crop = rep.background_crop
    if crop:
        out.append("")
        out.append("[背景图裁切] %s %d×%d，focus (%.2f, %.2f)，按 cover 铺满，以 focus 为裁切中心"
                   % (crop["path"], crop["imageSize"][0], crop["imageSize"][1], crop["focus"][0], crop["focus"][1]))
        rows = [["目标屏幕（宽:高）", "可见 x 范围", "可见 y 范围"]]
        for w in crop["windows"]:
            rows.append([w["viewport"], "%.2f – %.2f" % tuple(w["x"]), "%.2f – %.2f" % tuple(w["y"])])
        out.extend(_table(rows))
        safe = crop["safeArea"]
        if safe:
            out.append("    主体安全区（以上屏幕都能完整看到）：x %.2f – %.2f，y %.2f – %.2f（约占图片面积 %d%%）。主体请放在这个范围内。"
                       % (safe["x"][0], safe["x"][1], safe["y"][0], safe["y"][1], round(safe["areaFraction"] * 100)))
        else:
            out.append("    没有所有屏幕都能看到的公共区域，请调整 focus 或改用接近正方形的背景图。")

    out.append("")
    out.append("错误（%d）" % len(rep.errors))
    for e in rep.errors:
        out.append("  [%s] %s" % (e.code, e.message))
    out.append("警告（%d）" % len(rep.warnings))
    for w in rep.warnings:
        out.append("  [%s] %s" % (w.code, w.message))
    if rep.notes:
        out.append("提示")
        for n in rep.notes:
            out.append("  - %s" % n)
    out.append("")
    if rep.ok:
        out.append("结论：通过（0 个错误，%d 个警告）。" % len(rep.warnings))
    else:
        out.append("结论：不通过（%d 个错误，%d 个警告），App 会拒绝导入。错误码：%s"
                   % (len(rep.errors), len(rep.warnings), ", ".join(rep.error_codes())))
    return "\n".join(out)
