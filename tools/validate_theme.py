#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
校验 MusicMate 主题（manifest v1）：主题源目录、.mtheme 包，或单独的 manifest.json。

用法：
  python3 tools/validate_theme.py <主题源目录 | 主题包.mtheme | manifest.json> [--json] [--app-version 1.0.0]

退出码：
  0  通过（可能有警告）
  1  有错误：App 会拒绝导入
  2  用法错误，或文件读不了

规则与 App 内 ThemeValidator 一致，权威定义见 docs/dev/theme-manifest-v1.md，作者说明见 ThemeSpec/README.md。
只依赖 Python 3.9+ 标准库；装了 Pillow 时会对 PNG / JPEG / WebP 做一次完整解码。
"""

from __future__ import annotations

import argparse
import json
import os
import sys
from typing import List, Optional

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # 用 python3 -I 运行时也能找到 themekit

import themekit  # noqa: E402


def main(argv: Optional[List[str]] = None) -> int:
    themekit.ensure_utf8_stdio()
    parser = argparse.ArgumentParser(
        prog="validate_theme.py",
        description="校验 MusicMate 主题目录、.mtheme 主题包或 manifest.json（manifest v1）。",
        epilog="退出码：0 通过（可有警告），1 有错误（App 会拒绝导入），2 用法错误或无法读取。",
    )
    parser.add_argument("path", help="主题源目录、.mtheme 文件，或 .json（只校验 manifest 本身）")
    parser.add_argument("--json", action="store_true", help="输出机器可读的 JSON（含错误码与警告码）")
    parser.add_argument("--app-version", default=themekit.DEFAULT_APP_VERSION, metavar="X.Y.Z",
                        help="按这个 App 版本判断 minAppVersion（默认 %(default)s）")
    args = parser.parse_args(argv)

    if themekit.parse_version(args.app_version) is None:
        parser.error("--app-version 必须是 主版本.次版本.修订号，例如 1.0.0")
    if not os.path.exists(args.path):
        print("找不到：%s" % args.path, file=sys.stderr)
        return 2
    try:
        report = themekit.validate_path(args.path, args.app_version)
    except OSError as exc:
        print("读取失败：%s" % exc, file=sys.stderr)
        return 2

    if args.json:
        json.dump(report.to_json(), sys.stdout, ensure_ascii=False, indent=2)
        sys.stdout.write("\n")
    else:
        print(themekit.format_text(report))
    return 0 if report.ok else 1


if __name__ == "__main__":
    sys.exit(main())
