#!/usr/bin/env bash
# 为 iOS Simulator 编译 App（不签名）。
# 用法：scripts/build.sh [Debug|Beta|Release]        默认 Debug
# 环境变量：DERIVED_DATA  DerivedData 路径（默认 build/DerivedData；多个代理并行构建时各设一个）
# 输出：成功只打印一行；失败只打印含 "error:" 的行（去重，最多 40 行）和完整日志路径。
set -euo pipefail
cd "$(dirname "$0")/.."

config="${1:-Debug}"
case "$config" in
  Debug | Beta | Release) ;;
  *)
    echo "用法：$0 [Debug|Beta|Release]" >&2
    exit 2
    ;;
esac

# 完整日志：成功即删，失败保留并打印路径。不要改用 EXIT trap 清理：macOS 自带的
# bash 3.2 在 set -u 报错时，带 EXIT trap 的脚本会以 0 退出，失败会被误报成成功。
log="$(mktemp -t mm-build)"

status=0
xcodebuild \
  -project MusicMate.xcodeproj \
  -scheme MusicMate \
  -configuration "$config" \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "${DERIVED_DATA:-build/DerivedData}" \
  -quiet \
  CODE_SIGNING_ALLOWED=NO \
  build >"$log" 2>&1 || status=$?

if [ "$status" -eq 0 ]; then
  rm -f "$log"
  echo "BUILD SUCCEEDED ($config)"
  exit 0
fi

# 跳过 Swift 诊断里的源码摘录行（"  |  `- error: …"）和无信息的 "produced no further output"，
# 去掉仓库绝对路径前缀，缩短输出
errors="$(grep -F 'error:' "$log" | grep -vE '^[[:space:]]*([0-9]+ )?\||produced no further output' \
  | sed "s|$PWD/||g" | awk '!seen[$0]++' | head -n 40 || true)"
if [ -n "$errors" ]; then
  printf '%s\n' "$errors"
else
  tail -n 20 "$log"
fi
echo "BUILD FAILED (${config})（完整日志：${log}）"
exit "$status"
