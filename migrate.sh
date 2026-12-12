#!/usr/bin/env bash
# 萤讯 一键迁移脚本
#
# 在新服务器上执行（推荐）：
#     sudo bash migrate.sh remote
#
# 也可以拆开手动做：
#     sudo bash migrate.sh pack      在旧服务器上打包
#     sudo bash migrate.sh restore   在新服务器上恢复（包要已经在 /root/yingxun-migrate.tar.gz）
#
# 不带参数运行会进入菜单。

set -uo pipefail

APP_NAME="萤讯"
SERVICE="yingxun"
INSTALL_DIR="/opt/yingxun"
CONF_DIR="/etc/yingxun"
ENV_FILE="$CONF_DIR/yingxun.env"
BIN_PATH="$INSTALL_DIR/yingxun-server"
SERVICE_FILE="/etc/systemd/system/$SERVICE.service"
PKG="/root/yingxun-migrate.tar.gz"
REPO="planessr/yx"
GH_PROXY="${GH_PROXY:-https://gh-proxy.com/}"

C_G=$'\033[32m'; C_R=$'\033[31m'; C_Y=$'\033[33m'; C_B=$'\033[36m'; C_D=$'\033[2m'; C_N=$'\033[0m'
ok()   { echo "${C_G}✓${C_N} $*"; }
err()  { echo "${C_R}✗${C_N} $*"; }
warn() { echo "${C_Y}!${C_N} $*"; }
info() { echo "${C_B}·${C_N} $*"; }
title(){ echo; echo "${C_B}== $* ==${C_N}"; }

need_root() {
  if [ "$(id -u)" -ne 0 ]; then
    err "要用管理员权限跑：sudo bash $0"
    exit 1
  fi
}

is_installed() { [ -f "$BIN_PATH" ] && [ -f "$SERVICE_FILE" ]; }

current_port() {
  local p=""
  [ -f "$ENV_FILE" ] && p=$(grep -E '^ADDR=' "$ENV_FILE" | head -1 | sed 's/^ADDR=//;s/.*://')
  [ -n "$p" ] || p="8080"
  echo "$p"
}

public_ip() {
  local ip
  ip=$(curl -fsS --max-time 6 https://api.ipify.org 2>/dev/null) \
    || ip=$(curl -fsS --max-time 6 https://ifconfig.me 2>/dev/null) \
    || ip=""
  echo "${ip:-}"
}

# ---------------- 打包（旧服务器） ----------------

do_pack() {
  need_root
  title "第一步：把旧服务器的数据打包"
  if ! is_installed; then
    err "这台机器上没找到萤讯服务，确认一下是不是旧服务器"
    exit 1
  fi
  info "打包期间会暂停服务，通常十几秒，别人发消息会稍后再收到"

  systemctl stop "$SERVICE" >/dev/null 2>&1
  rm -f "$PKG"
  if tar czf "$PKG" -C / opt/yingxun/data etc/yingxun/yingxun.env; then
    ok "打包完成"
  else
    err "打包失败"
    systemctl start "$SERVICE" >/dev/null 2>&1
    exit 1
  fi
  systemctl start "$SERVICE" >/dev/null 2>&1
  ok "服务已恢复运行"

  local size; size=$(du -h "$PKG" | cut -f1)
  echo
  ok "数据包：$PKG（$size）"
  echo
  info "把它拷到新服务器："
  echo "    ${C_D}scp $PKG root@新服务器IP:/root/${C_N}"
  echo
  info "然后在新服务器上执行："
  echo "    ${C_D}sudo bash migrate.sh restore${C_N}"
}

# ---------------- 恢复（新服务器） ----------------

ensure_installed() {
  if is_installed; then
    ok "本机已经装好萤讯，跳过安装"
    return 0
  fi
  info "本机还没装，先自动安装（国内会走加速源，约一两分钟）"
  local tmp="/tmp/yingxun-install.sh" p url ok_dl=1
  for p in "${GH_PROXY}" "" "https://ghfast.top/" "https://gh-proxy.com/" "https://ghproxy.net/" "https://mirror.ghproxy.com/"; do
    url="${p}https://github.com/${REPO}/releases/latest/download/install.sh"
    info "尝试下载：$url"
    if curl -fL --connect-timeout 10 --max-time 300 -o "$tmp" "$url" 2>/dev/null && [ -s "$tmp" ]; then
      ok_dl=0; break
    fi
    rm -f "$tmp"
  done
  if [ "$ok_dl" != "0" ]; then
    err "安装脚本下载失败（直连和加速源都试过了），检查网络后重试"
    return 1
  fi
  # 端口用默认，安装过程里的提问一律回车
  if printf '\n\n\n\n' | bash "$tmp" install; then
    ok "安装完成"
  else
    err "安装没成功，看看上面的输出"
    return 1
  fi
  is_installed || { err "安装后仍找不到服务，先手动跑一次安装脚本"; return 1; }
}

do_restore() {
  need_root
  title "第二步：把数据恢复到新服务器"

  if [ ! -f "$PKG" ]; then
    err "没找到数据包 $PKG"
    info "先在旧服务器执行 sudo bash migrate.sh pack，再把它拷过来"
    exit 1
  fi
  if ! tar tzf "$PKG" >/dev/null 2>&1; then
    err "数据包是坏的，重新打包一次"
    exit 1
  fi

  ensure_installed || exit 1

  local port; port=$(current_port)

  info "停下服务，准备替换数据"
  systemctl stop "$SERVICE" >/dev/null 2>&1

  # 现有数据留一份，万一不对还能回滚
  if [ -d "$INSTALL_DIR/data" ]; then
    local bak="$INSTALL_DIR/data.bak.$(date +%Y%m%d%H%M%S)"
    mv "$INSTALL_DIR/data" "$bak" && info "旧数据已备份到 $bak"
  fi
  mkdir -p "$INSTALL_DIR/data"

  # 只解数据，配置文件绝不能覆盖（旧机里的端口和通话地址都是旧的）
  if ! tar xzf "$PKG" -C / opt/yingxun/data 2>/dev/null; then
    err "解包失败"
    exit 1
  fi
  ok "数据已解包（数据库、头像、附件）"

  # 只沿用旧的登录密钥，端口和通话配置用新机器的
  local secret
  secret=$(tar xzOf "$PKG" etc/yingxun/yingxun.env 2>/dev/null | sed -n 's/^JWT_SECRET=//p' | head -1)
  if [ -n "$secret" ] && [ -f "$ENV_FILE" ]; then
    sed -i "s|^JWT_SECRET=.*|JWT_SECRET=$secret|" "$ENV_FILE"
    ok "已沿用旧的登录密钥，大家不用重新登录"
  else
    warn "没读到旧密钥，所有人需要重新登录一次"
  fi

  chown -R "$SERVICE:$SERVICE" "$INSTALL_DIR" 2>/dev/null \
    || chown -R yingxun:yingxun "$INSTALL_DIR" 2>/dev/null
  chmod 640 "$ENV_FILE" 2>/dev/null

  systemctl restart "$SERVICE"
  info "等它起来…"
  local i code
  for i in $(seq 1 20); do
    sleep 2
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://127.0.0.1:$port/api/v1/version" 2>/dev/null)
    if [ "$code" = "200" ]; then
      ok "服务正常，健康检查通过"
      break
    fi
  done
  if [ "$code" != "200" ]; then
    err "服务起来了但没响应，看看日志："
    journalctl -u "$SERVICE" -n 30 --no-pager
    exit 1
  fi

  local ip; ip=$(public_ip)
  echo
  ok "迁移完成"
  if [ -n "$ip" ]; then
    info "新的访问地址：${C_G}http://$ip:$port${C_N}"
    info "手机浏览器打开 http://$ip:$port/api/v1/version 能出内容就说明公网通了"
  fi
  warn "记得去云厂商控制台的安全组放行 $port 端口（脚本只管机器自带的防火墙）"
  echo
  info "最后一步：把上面的地址发给我，我写进客户端重新打一版"
}

# ---------------- 远程直拉（新服务器上一条命令搞定） ----------------

do_remote() {
  need_root
  title "从旧服务器直接拉数据过来"

  if is_installed && [ -d "$INSTALL_DIR/data" ] && [ -f "$INSTALL_DIR/data/yingxun.db" ]; then
    warn "本机已经有数据了，继续会覆盖（旧数据会自动备份）"
    read -r -p "确认继续？(y/N)：" go
    [ "${go:-N}" = "y" ] || { info "已取消"; exit 0; }
  fi

  local host port user pass
  read -r -p "旧服务器 IP：" host
  [ -n "$host" ] || { err "IP 不能空"; exit 1; }
  read -r -p "SSH 端口 [回车默认 22]：" port
  port="${port:-22}"
  read -r -p "SSH 用户 [回车默认 root]：" user
  user="${user:-root}"

  echo
  info "认证方式："
  echo "  1) 输入密码（简单，推荐）"
  echo "  2) 用本机已有的 SSH 密钥（旧服务器上已配好免密）"
  read -r -p "选 [1]：" auth
  auth="${auth:-1}"

  local ssh_base="ssh -p $port -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=15"
  local scp_base="scp -P $port -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=15"

  if [ "$auth" = "1" ]; then
    read -r -s -p "旧服务器 root 密码（输入时不显示）：" pass
    echo
    if ! command -v sshpass >/dev/null 2>&1; then
      info "装一下 sshpass…"
      (apt-get update -qq && apt-get install -y -qq sshpass) >/dev/null 2>&1 \
        || (dnf install -y -q sshpass) >/dev/null 2>&1 \
        || (yum install -y -q sshpass) >/dev/null 2>&1
      command -v sshpass >/dev/null 2>&1 || { err "sshpass 装不上，改用密钥方式或在旧服务器手动打包"; exit 1; }
    fi
    export SSHPASS="$pass"
    SSH() { sshpass -e $ssh_base "$user@$host" "$@"; }
    SCP() { sshpass -e $scp_base "$user@$host:$1" "$2"; }
  else
    SSH() { $ssh_base "$user@$host" "$@"; }
    SCP() { $scp_base "$user@$host:$1" "$2"; }
  fi

  info "先试试能不能连上旧服务器"
  if ! SSH "echo ok" >/dev/null 2>&1; then
    err "连不上，检查 IP、端口、密码，或旧服务器的 SSH 是否对外开放"
    exit 1
  fi
  ok "连接正常"

  if ! SSH "[ -f $BIN_PATH ]" >/dev/null 2>&1; then
    err "旧服务器上没找到 $BIN_PATH，确认一下服务装的位置"
    exit 1
  fi

  info "在旧服务器上打包（服务会暂停十几秒）"
  SSH "systemctl stop $SERVICE >/dev/null 2>&1; rm -f $PKG; tar czf $PKG -C / opt/yingxun/data etc/yingxun/yingxun.env; systemctl start $SERVICE >/dev/null 2>&1; ls -l $PKG" \
    || { err "旧服务器上打包失败"; exit 1; }

  info "把数据包拉过来"
  rm -f "$PKG"
  SCP "$PKG" "$PKG" || { err "下载数据包失败"; exit 1; }
  [ -s "$PKG" ] || { err "数据包是空的"; exit 1; }
  ok "已拿到数据包（$(du -h "$PKG" | cut -f1)）"

  do_restore
}

# ---------------- 菜单 ----------------

menu() {
  need_root
  echo
  echo "${C_B}萤讯 数据迁移${C_N}"
  echo "${C_D}────────────────────────────${C_N}"
  echo "  1) 我在新服务器上，自动从旧服务器拉数据（推荐）"
  echo "  2) 我在旧服务器上，只打包数据"
  echo "  3) 我在新服务器上，恢复已经拷过来的数据包"
  echo "  0) 退出"
  echo
  read -r -p "选一个 [1]：" c
  case "${c:-1}" in
    1) do_remote ;;
    2) do_pack ;;
    3) do_restore ;;
    0) exit 0 ;;
    *) err "没有这个选项" ;;
  esac
}

case "${1:-}" in
  remote)  do_remote ;;
  pack)    do_pack ;;
  restore) do_restore ;;
  "" )     menu ;;
  *)       err "用法：sudo bash $0 [remote|pack|restore]"; exit 1 ;;
esac