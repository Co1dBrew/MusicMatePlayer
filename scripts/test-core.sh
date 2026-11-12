#!/usr/bin/env bash
# 在 macOS 主机上跑 MusicMateCore 包单测。
# 用法：scripts/test-core.sh [swift test 的额外参数，例如 --filter ZipArchiveIOTests]
# 输出：成功只打印测试汇总一行；失败打印失败用例与错误（去重，最多 60 行）和完整日志路径。
set -euo pipefail
cd "$(dirname "$0")/.."

# 完整日志：成功即删，失败保留并打印路径。不要改用 EXIT trap 清理：macOS 自带的
# bash 3.2 在 set -u 报错时，带 EXIT trap 的脚本会以 0 退出，失败会被误报成成功。
log="$(mktemp -t mm-test-core)"

status=0
swift test --package-path Packages/MusicMateCore "$@" >"$log" 2>&1 || status=$?

# 去掉 Swift Testing 行首的状态符号与仓库绝对路径前缀
clean() { LC_ALL=C sed -E -e 's/^[^ -~]+ //' -e "s|$PWD/||g"; }

testing_summary="$(grep -E 'Test run with [0-9]+ tests?' "$log" | tail -n 1 | clean || true)"
xctest_summary="$(grep -E 'Executed [1-9][0-9]* tests?' "$log" | tail -n 1 | sed -E 's/^[[:space:]]+//' || true)"
summary="${testing_summary:-}"
if [ -n "$xctest_summary" ]; then
  summary="${summary:+$summary | }XCTest: $xctest_summary"
fi

if [ "$status" -eq 0 ]; then
  rm -f "$log"
  echo "CORE TESTS PASSED: ${summary:-（未找到测试汇总行）}"
  exit 0
fi

details="$(grep -E "error:|Fatal error|recorded an issue|failed after|' failed \(" "$log" \
  | grep -vE 'Test run with|^[[:space:]]*([0-9]+ )?\|' | clean | awk '!seen[$0]++' | head -n 60 || true)"
if [ -n "$details" ]; then
  printf '%s\n' "$details"
else
  tail -n 30 "$log"
fi
echo "CORE TESTS FAILED: ${summary:-exit ${status}}（完整日志：${log}）"
exit "$status"
