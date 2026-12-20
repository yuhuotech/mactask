#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

repo="${MACTASK_GH_REPO:-yuhuotech/mactask}"
team_id="${APPLE_TEAM_ID:-3BH46GJY6D}"
notary_profile="${MACTASK_NOTARY_PROFILE:-mactask-notary}"

cert_sha1="$(python3 scripts/select-identity.py --team-id "$team_id" --format sha1)"
cert_name="$(python3 scripts/select-identity.py --team-id "$team_id" --format name)"
cert_summary="$(python3 scripts/select-identity.py --team-id "$team_id" --format summary)"

printf '检测到推荐签名证书：%s\n' "$cert_summary"
printf '目标 GitHub 仓库：%s\n\n' "$repo"

read -r -p "请输入 Apple ID 邮箱: " apple_id
if [[ -z "$apple_id" ]]; then
    printf 'error: Apple ID 不能为空\n' >&2
    exit 1
fi

read -r -s -p "请输入 Apple App 专用密码 (App-Specific Password): " apple_app_password
printf '\n'
if [[ -z "$apple_app_password" ]]; then
    printf 'error: App 专用密码不能为空\n' >&2
    exit 1
fi

printf '\n[1/4] 写入本机 notarytool 钥匙串凭据 (%s)...\n' "$notary_profile"
xcrun notarytool store-credentials "$notary_profile" \
    --apple-id "$apple_id" \
    --team-id "$team_id" \
    --password "$apple_app_password"

printf '[2/4] 校验 Apple 公证凭据连通性...\n'
xcrun notarytool history --keychain-profile "$notary_profile" > /dev/null
printf '公证凭据校验通过。\n'

printf '\n[3/4] 准备 Developer ID Application .p12 证书（供 GitHub Actions 使用）...\n'
read -r -p "若已有现成 .p12 路径请直接输入，留空则从本机钥匙串导出: " p12_path

tmp_dir=""
verify_keychain=""
cleanup() {
    if [[ -n "$verify_keychain" && -f "$verify_keychain" ]]; then
        security delete-keychain "$verify_keychain" >/dev/null 2>&1 || true
    fi
    if [[ -n "$tmp_dir" && -d "$tmp_dir" ]]; then
        rm -rf "$tmp_dir"
    fi
}
trap cleanup EXIT

tmp_dir="$(mktemp -d)"
chmod 700 "$tmp_dir"

if [[ -n "$p12_path" ]]; then
    p12_path="${p12_path/#\~/$HOME}"
    if [[ ! -f "$p12_path" ]]; then
        printf 'error: 文件不存在：%s\n' "$p12_path" >&2
        exit 1
    fi
    read -r -s -p "请输入该 .p12 文件的密码: " p12_password
    printf '\n'
else
    p12_path="$tmp_dir/mactask-devid.p12"
    p12_password="$(openssl rand -base64 24)"
    printf '正在从本机登录钥匙串导出 .p12（系统若弹出钥匙串授权框，请允许）...\n'
    security export \
        -k "$HOME/Library/Keychains/login.keychain-db" \
        -t identities \
        -f pkcs12 \
        -P "$p12_password" \
        -o "$p12_path"
fi

if [[ -z "$p12_password" ]]; then
    printf 'error: .p12 密码不能为空\n' >&2
    exit 1
fi

# Verify the .p12 imports cleanly and contains a valid Developer ID Application identity for the team.
verify_keychain="$tmp_dir/verify.keychain-db"
verify_pw="$(openssl rand -hex 16)"
security create-keychain -p "$verify_pw" "$verify_keychain"
security unlock-keychain -p "$verify_pw" "$verify_keychain"
security import "$p12_path" -P "$p12_password" -t cert -f pkcs12 -k "$verify_keychain" >/dev/null
if ! python3 scripts/select-identity.py --team-id "$team_id" --keychain "$verify_keychain" --format summary; then
    printf 'error: 该 .p12 中未找到 Team %s 的有效 Developer ID Application 证书（注意不要误选 Apple Distribution 证书）\n' "$team_id" >&2
    exit 1
fi
security delete-keychain "$verify_keychain" >/dev/null 2>&1 || true
verify_keychain=""

printf '\n[4/4] 同步 Variables 和 Secrets 到 GitHub (%s)...\n' "$repo"
gh variable set APPLE_TEAM_ID --repo "$repo" --body "$team_id"
gh variable set MACOS_SIGN_IDENTITY --repo "$repo" --body "$cert_name"
printf '%s' "$apple_id" | gh secret set APPLE_ID --repo "$repo"
printf '%s' "$apple_app_password" | gh secret set APPLE_APP_SPECIFIC_PASSWORD --repo "$repo"
printf '%s' "$p12_password" | gh secret set MACOS_CERTIFICATE_PASSWORD --repo "$repo"
base64 < "$p12_path" | tr -d '\n' | gh secret set MACOS_CERTIFICATE_P12_BASE64 --repo "$repo"

printf '\n全部配置完成！当前仓库配置状态：\n'
GH_PAGER=cat gh variable list --repo "$repo"
GH_PAGER=cat gh secret list --repo "$repo"
printf '\n本机可直接运行 `bash scripts/release.sh` 发布，或推送 `v*` 标签触发 GitHub Actions 自动发版。\n'
