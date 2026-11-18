#!/bin/bash
# 设置 Bundle ID 前缀（本机设置，改完不要提交）。
#
# 用法：scripts/set-bundle-prefix.sh <新前缀>
# 例如：scripts/set-bundle-prefix.sh com.yourname
#
# 同时修改两处，并打印改动：
#   - Config/Shared.xcconfig 的 BUNDLE_ID_PREFIX（App 为 <前缀>.musicmate，小组件扩展为 <前缀>.musicmate.widgets，
#     测试 target 为 <前缀>.musicmate.tests；App Group 为 group.<前缀>.musicmate，App 与小组件的 entitlements、
#     两边 Info.plist 的 MMAppGroupIdentifier 都由它在构建时展开，不用另改；iCloud 容器 iCloud.<前缀>.musicmate
#     （App 的 entitlements 与 Info.plist 的 MMCloudKitContainerIdentifier）同样展开。换前缀后要在开发者网站注册对应的
#     App ID、App Group 与 iCloud 容器）
#   - Config/Products.storekit 里 Pro 商品的 productID（<前缀>.musicmate.pro，与 EntitlementStore 由 Bundle ID 推导出的一致）
# 兼容 macOS 自带的 bash 3.2。
set -euo pipefail

script_name="$(basename "${0}")"
repo_root="$(cd "$(dirname "${0}")/.." && pwd)"
xcconfig="${repo_root}/Config/Shared.xcconfig"
storekit="${repo_root}/Config/Products.storekit"
app_suffix=".musicmate"
product_suffix="${app_suffix}.pro"

# 反向域名：至少两段，用点分隔；每段只含字母、数字、连字符（Bundle ID 允许的字符），不以连字符开头或结尾。
prefix_regex='^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$'
xcconfig_line_regex='^BUNDLE_ID_PREFIX[[:space:]]*='
product_line_regex='"productID"[[:space:]]*:[[:space:]]*"[^"]*\.musicmate\.pro"'

usage() {
    echo "用法：${script_name} <新前缀>    例如：${script_name} com.yourname" >&2
}

fail() {
    echo "错误：${1}" >&2
    exit 1
}

# 用 sed 表达式改写文件；写回原文件（不用 mv），保留原有权限。
rewrite() {
    local file="${1}"
    local expression="${2}"
    local tmp
    tmp="$(mktemp "${TMPDIR:-/tmp}/set-bundle-prefix.XXXXXX")"
    sed -E "${expression}" "${file}" > "${tmp}"
    cat "${tmp}" > "${file}"
    rm -f "${tmp}"
}

current_prefix() {
    sed -n -E "s/${xcconfig_line_regex}[[:space:]]*([^[:space:]]*).*$/\1/p" "${xcconfig}"
}

current_product() {
    sed -n -E 's/^.*"productID"[[:space:]]*:[[:space:]]*"([^"]*\.musicmate\.pro)".*$/\1/p' "${storekit}"
}

if [ "${#}" -ne 1 ]; then
    usage
    exit 64
fi
if [ "${1}" = "-h" ] || [ "${1}" = "--help" ]; then
    usage
    exit 0
fi

new_prefix="${1}"
if [[ ! "${new_prefix}" =~ ${prefix_regex} ]]; then
    usage
    fail "“${new_prefix}”不能用作前缀：要求反向域名（至少两段，用点分隔），只能含字母、数字和连字符"
fi

[ -f "${xcconfig}" ] || fail "找不到 ${xcconfig}"
[ -f "${storekit}" ] || fail "找不到 ${storekit}"

xcconfig_count="$(grep -c -E "${xcconfig_line_regex}" "${xcconfig}" || true)"
[ "${xcconfig_count}" = "1" ] || fail "Config/Shared.xcconfig 里应恰好有一行 BUNDLE_ID_PREFIX = …，实际 ${xcconfig_count} 行"
product_count="$(grep -c -E "${product_line_regex}" "${storekit}" || true)"
[ "${product_count}" = "1" ] || fail "Config/Products.storekit 里应恰好有一个以 ${product_suffix} 结尾的 productID，实际 ${product_count} 个"

old_prefix="$(current_prefix)"
old_product="$(current_product)"
new_product="${new_prefix}${product_suffix}"

if [ "${old_prefix}" = "${new_prefix}" ] && [ "${old_product}" = "${new_product}" ]; then
    echo "前缀已经是 ${new_prefix}，Pro 商品 ID 已经是 ${new_product}，没有改动。"
    exit 0
fi

rewrite "${xcconfig}" "s/^(BUNDLE_ID_PREFIX[[:space:]]*=[[:space:]]*)[^[:space:]]*/\1${new_prefix}/"
rewrite "${storekit}" "s/(\"productID\"[[:space:]]*:[[:space:]]*\")[^\"]*\.musicmate\.pro\"/\1${new_product}\"/"

[ "$(current_prefix)" = "${new_prefix}" ] || fail "改写 Config/Shared.xcconfig 失败"
[ "$(current_product)" = "${new_product}" ] || fail "改写 Config/Products.storekit 失败"

echo "已修改："
echo "  Config/Shared.xcconfig    BUNDLE_ID_PREFIX  ${old_prefix:-（空）} -> ${new_prefix}"
echo "  Config/Products.storekit  productID         ${old_product} -> ${new_product}"
echo "App 的 Bundle ID：${new_prefix}${app_suffix}；测试 target：${new_prefix}${app_suffix}.tests；Pro 商品 ID：${new_product}"
echo "提醒：这是本机设置，不要提交。还要在 Apple Developer 后台为 ${new_prefix}${app_suffix} 开启 MusicKit，并在 App Store Connect 建同 ID 的非消耗型内购（见 README“首次在真机运行”）。"
