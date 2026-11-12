#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
把主题源目录打包成 .mtheme（ZIP）。

用法：
  python3 tools/package_theme.py <主题源目录> [-o 输出.mtheme] [--app-version 1.0.0]

- 先跑与 validate_theme.py 完全相同的校验；有任何错误就不打包（退出码 1）。
- 打包规则（可复现：同样的输入、同一环境得到逐字节相同的文件）：
  deflate 压缩；manifest.json 排第一，其余按路径排序；时间戳固定为 1980-01-01 00:00:00；
  权限固定为 0644；不写目录条目；排除 .DS_Store、__MACOSX/、._*。
- 写出后再把生成的包按 .mtheme 重新校验一遍，然后原子替换目标文件。
- 默认输出到 ThemeSpec/dist/<源目录名>.mtheme。

退出码：0 成功（可能有警告），1 校验未通过，2 用法错误或读写失败。
"""

from __future__ import annotations

import argparse
import hashlib
import os
import sys
from typing import List, Optional

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # 用 python3 -I 运行时也能找到 themekit

import themekit  # noqa: E402

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_DIST = os.path.join(REPO_ROOT, "ThemeSpec", "dist")


def main(argv: Optional[List[str]] = None) -> int:
    themekit.ensure_utf8_stdio()
    parser = argparse.ArgumentParser(
        prog="package_theme.py",
        description="校验并把 MusicMate 主题源目录打包成可复现的 .mtheme。",
        epilog="退出码：0 成功（可有警告），1 校验未通过，2 用法错误或读写失败。",
    )
    parser.add_argument("source", help="主题源目录（里面是 manifest.json 和 assets/）")
    parser.add_argument("-o", "--output", help="输出文件（默认 ThemeSpec/dist/<源目录名>.mtheme）")
    parser.add_argument("--app-version", default=themekit.DEFAULT_APP_VERSION, metavar="X.Y.Z",
                        help="按这个 App 版本判断 minAppVersion（默认 %(default)s）")
    args = parser.parse_args(argv)

    if themekit.parse_version(args.app_version) is None:
        parser.error("--app-version 必须是 主版本.次版本.修订号，例如 1.0.0")
    source = os.path.abspath(args.source)
    if not os.path.isdir(source):
        print("不是目录：%s" % args.source, file=sys.stderr)
        return 2
    name = os.path.basename(source.rstrip(os.sep))
    output = os.path.abspath(args.output) if args.output else os.path.join(DEFAULT_DIST, name + ".mtheme")
    if os.path.commonpath([source, output]) == source:
        print("输出文件不能放在主题源目录里面：%s" % output, file=sys.stderr)
        return 2

    try:
        report, files = themekit.validate_directory(source, args.app_version)
    except OSError as exc:
        print("读取失败：%s" % exc, file=sys.stderr)
        return 2
    if not report.ok or files is None:
        print(themekit.format_text(report))
        print("\n未打包：请先修正以上错误。", file=sys.stderr)
        return 1

    blob = themekit.build_archive(files)
    check = themekit.validate_archive_bytes(blob, output, args.app_version)
    if not check.ok:  # 理论上不会发生：目录校验通过的内容打成包后应同样通过
        print(themekit.format_text(check))
        print("\n未写出：打包结果没有通过 .mtheme 校验（工具内部问题，请反馈）。", file=sys.stderr)
        return 1

    try:
        os.makedirs(os.path.dirname(output), exist_ok=True)
        tmp = "%s.tmp-%d" % (output, os.getpid())
        with open(tmp, "wb") as fh:
            fh.write(blob)
        os.replace(tmp, output)
    except OSError as exc:
        print("写入失败：%s" % exc, file=sys.stderr)
        return 2

    m = check.manifest
    print("已打包：%s" % output)
    print("  主题：%s · %s · v%s" % (m.get("name", "?"), m.get("id", "?"), m.get("version", "?")))
    print("  大小：%s（%d 字节），条目 %d 个，展开 %s"
          % (themekit.format_bytes(len(blob)), len(blob), len(files), themekit.format_bytes(sum(len(v) for v in files.values()))))
    print("  SHA-256：%s" % hashlib.sha256(blob).hexdigest())
    print("  校验：0 个错误，%d 个警告" % len(check.warnings))
    for w in check.warnings:
        print("    [%s] %s" % (w.code, w.message))
    print("  完整报告：python3 tools/validate_theme.py %s" % os.path.relpath(output, os.getcwd()))
    return 0


if __name__ == "__main__":
    sys.exit(main())
