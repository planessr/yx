#!/usr/bin/env bash
# 萤讯服务端一键升级
#   用法（root）：bash upgrade.sh
#   作用：换源下载最新服务端 → 备份旧程序 → 替换 → 重启 → 健康检查
#         顺带把最新的安卓安装包放到服务器上，让 App 内更新走自己的服务器
set -uo pipefail

REPO="${REPO:-planessr/yx}"
BIN_NAME="yingxun-server"
DATA_DIR="${DATA_DIR:-/opt/yingxun/data}"

blue()  { printf '\033[36m%s\033[0m\n' "$*"; }
green() { printf '\033[32m%s\033[0m\n' "$*"; }
red()   { printf '\033[31m%s\033[0m\n' "$*"; }

[ "$(id -u)" = "0" ] || { red "请用 root 运行：sudo bash upgrade.sh"; exit 1; }

detect_arch() {
  case "$(uname -m)" in
    x86_64|amd64) echo amd64 ;;
    aarch64|arm64) echo arm64 ;;
    *) red "不认识的架构：$(uname -m)"; exit 1 ;;
  esac
}

# GitHub 直连 + 多个国内加速源，谁先成功用谁
# 想固定某个源：export GH_PROXY=https://ghfast.top/
GH_PROXY="${GH_PROXY:-}"
SOURCES=(
  ""
  "https://ghfast.top/"
  "https://gh-proxy.com/"
  "https://ghproxy.net/"
  "https://mirror.ghproxy.com/"
  "https://gh.llkk.cc/"
  "https://hub.gitmirror.com/"
)

dl() { # dl <release 里的文件名> <保存到>
  local rel="$1" out="$2" p url list=()
  if [ -n "$GH_PROXY" ]; then list+=("$GH_PROXY"); fi
  list+=("${SOURCES[@]}")
  for p in "${list[@]}"; do
    url="${p}https://github.com/${REPO}/releases/latest/download/${rel}"
    blue "  尝试 ${url}"
    if command -v curl >/dev/null 2>&1; then
      curl -fL --connect-timeout 10 --max-time 900 --retry 1 -o "$out" "$url" 2>/dev/null
    else
      wget -q --timeout=20 --tries=1 -O "$out" "$url" 2>/dev/null
    fi
    if [ -s "$out" ]; then
      green "  ✓ 下载成功（$(du -h "$out" | cut -f1)）"
      return 0
    fi
    rm -f "$out"
  done
  return 1
}

arch=$(detect_arch)
blue "当前架构：${arch}"

[ -e /run/systemd/system ] || { red "这台机器没有 systemd，请手动替换程序"; exit 1; }

BIN=$(systemctl show -p ExecStart --value yingxun 2>/dev/null | sed 's/.*path=//;s/ .*//')
if [ -z "$BIN" ] || [ ! -f "$BIN" ]; then
  red "没找到萤讯服务端的可执行文件，确认服务名是不是 yingxun（systemctl status yingxun 看一下）"
  exit 1
fi
blue "服务端程序：$BIN"

TMP=$(mktemp /tmp/yingxun-new.XXXXXX)
blue "开始下载服务端程序…"
if ! dl "${BIN_NAME}-linux-${arch}" "$TMP"; then
  red "所有下载源都失败了。可以手动指定一个能用的源再跑："
  red "  sudo GH_PROXY=https://你的加速域名/ bash upgrade.sh"
  rm -f "$TMP"; exit 1
fi

if ! head -c 4 "$TMP" | grep -q ELF; then
  red "下载到的不是可执行文件（可能被网络劫持了），已放弃"
  rm -f "$TMP"; exit 1
fi
chmod +x "$TMP"

blue "备份旧程序…"
OWNER=$(stat -c '%U:%G' "$BIN")
cp -f "$BIN" "${BIN}.bak.$(date +%Y%m%d%H%M%S)"

blue "替换并重启…"
systemctl stop yingxun
mv -f "$TMP" "$BIN"
chown "$OWNER" "$BIN" 2>/dev/null
systemctl start yingxun
sleep 2

if systemctl is-active --quiet yingxun; then
  green "服务端升级完成，正在运行 ✓"
else
  red "服务没能起来，日志如下（旧程序已备份，可以回滚）"
  journalctl -u yingxun -n 30 --no-pager
  exit 1
fi

# 把最新安装包也放到服务器，App 内更新就不用走 GitHub 了
if [ -d "$DATA_DIR" ]; then
  blue "同步最新安卓安装包到 ${DATA_DIR}/yingxun.apk …"
  if dl "yingxun.apk" "${DATA_DIR}/yingxun.apk.new"; then
    mv -f "${DATA_DIR}/yingxun.apk.new" "${DATA_DIR}/yingxun.apk"
    OWNER=$(stat -c '%U:%G' "$DATA_DIR")
    chown "$OWNER" "${DATA_DIR}/yingxun.apk" 2>/dev/null
    chmod 644 "${DATA_DIR}/yingxun.apk" 2>/dev/null
    green "安装包已就位（$(du -h "${DATA_DIR}/yingxun.apk" | cut -f1)），App 内更新会从此处下载 ✓"
  else
    red "安装包下载失败，App 内更新会退回 GitHub 源（不影响使用）"
  fi
fi

PORT=$(grep -E '^ADDR=' /etc/yingxun/yingxun.env 2>/dev/null | head -1 | cut -d= -f2-)
PORT=${PORT##*:}
PORT=${PORT:-8080}
if curl -fsS --max-time 5 "http://127.0.0.1:${PORT}/api/v1/version" >/dev/null 2>&1; then
  green "接口自检通过：http://127.0.0.1:${PORT}/api/v1/version ✓"
else
  red "接口没响应，看一下 journalctl -u yingxun -n 50"
fi