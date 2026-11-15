#!/usr/bin/env bash
# 在 iOS 模拟器上跑 App 单测（MusicMateTests，scheme 的 Test 动作固定用 Debug 配置）。
# 用法：scripts/test-app.sh [xcodebuild 额外参数，例如 -only-testing:MusicMateTests/BuildFlavorTests]
# 环境变量：SIM_ID        模拟器 UDID（不设时按名称找 SIM_NAME 对应的可用模拟器，优先已启动的）
#           SIM_NAME      模拟器名称（默认 iPhone 18 Pro）
#           DERIVED_DATA  DerivedData 路径（默认 build/DerivedData；多个代理并行构建时各设一个）
# 输出：成功只打印汇总一行；失败打印编译错误、失败用例（各自去重限量）、汇总、结果包与完整日志路径。
set -euo pipefail
cd "$(dirname "$0")/.."

derived_data="${DERIVED_DATA:-build/DerivedData}"
sim_name="${SIM_NAME:-iPhone 18 Pro}"
sim_id="${SIM_ID:-}"
if [ -z "$sim_id" ]; then
  # UDID 每台机器不同，不写死：按名称在可用模拟器里找，已启动的优先。
  sim_id="$(xcrun simctl list devices available | awk -v name="$sim_name" '
    {
      line = $0
      sub(/^[[:space:]]+/, "", line)
      prefix = name " ("
      if (index(line, prefix) != 1) next
      rest = substr(line, length(prefix) + 1)
      udid = substr(rest, 1, index(rest, ")") - 1)
      if (udid !~ /^[0-9A-Fa-f-]+$/ || length(udid) != 36) next
      if (line ~ /\(Booted\)/) { print udid; found = 1; exit }
      if (first == "") first = udid
    }
    END { if (!found && first != "") print first }
  ')"
  if [ -z "$sim_id" ]; then
    echo "APP TESTS FAILED: 找不到名为“${sim_name}”的可用模拟器（用 SIM_NAME 换一个名称，或用 SIM_ID 指定 UDID）"
    exit 1
  fi
fi
result_bundle="$derived_data/Logs/Test/LastRun.xcresult"
mkdir -p "$(dirname "$result_bundle")"
rm -rf "$result_bundle"

# 完整日志：成功即删，失败保留并打印路径。不要改用 EXIT trap 清理：macOS 自带的
# bash 3.2 在 set -u 报错时，带 EXIT trap 的脚本会以 0 退出，失败会被误报成成功。
log="$(mktemp -t mm-test-app)"

status=0
xcodebuild \
  -project MusicMate.xcodeproj \
  -scheme MusicMate \
  -destination "platform=iOS Simulator,id=$sim_id" \
  -derivedDataPath "$derived_data" \
  -resultBundlePath "$result_bundle" \
  -quiet \
  "$@" \
  test >"$log" 2>&1 || status=$?

# 从结果包读汇总：最后一行是汇总，前面是失败用例（最多 20 条）
report=""
if [ -d "$result_bundle" ]; then
  report="$(xcrun xcresulttool get test-results summary --path "$result_bundle" 2>/dev/null | python3 -c '
import json, sys
try:
    s = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for f in (s.get("testFailures") or [])[:20]:
    name = f.get("testIdentifierString") or f.get("testName") or "?"
    text = " ".join(str(f.get("failureText", "")).split())
    print("FAIL %s: %s" % (name, text))
print("%d tests: %d passed, %d failed, %d skipped" % (
    s.get("totalTestCount", 0), s.get("passedTests", 0),
    s.get("failedTests", 0), s.get("skippedTests", 0)))
' || true)"
fi
summary="$(printf '%s\n' "$report" | tail -n 1)"

if [ "$status" -eq 0 ]; then
  rm -f "$log"
  echo "APP TESTS PASSED: ${summary:-（未找到测试汇总）}"
  exit 0
fi

# 跳过 Swift 诊断里的源码摘录行和无信息的 "produced no further output"，去掉仓库绝对路径前缀
errors="$(grep -F 'error:' "$log" | grep -vE '^[[:space:]]*([0-9]+ )?\||produced no further output' \
  | sed "s|$PWD/||g" | awk '!seen[$0]++' | head -n 40 || true)"
failures="$(printf '%s\n' "$report" | sed '$d')"
if [ -n "$errors" ]; then printf '%s\n' "$errors"; fi
if [ -n "$failures" ]; then printf '%s\n' "$failures"; fi
if [ -z "$errors" ] && [ -z "$failures" ]; then tail -n 20 "$log"; fi
# 编译失败或宿主 App 没起来时结果包里是 0 个测试，"0 failed" 容易误读，改报退出码
case "$summary" in "0 tests:"*) summary="exit ${status}，未运行任何测试" ;; esac
# 变量紧挨全角字符时必须写成 ${var}：bash 3.2 会把全角字符的首字节当成变量名的一部分
echo "APP TESTS FAILED: ${summary:-exit ${status}}（结果包：${result_bundle}；完整日志：${log}）"
exit "$status"
