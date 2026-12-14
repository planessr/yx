#!/usr/bin/env bash
# 萤讯服务端 一键安装 / 更新 / 重装 / 卸载 脚本
# 用法：sudo bash install.sh          打开菜单，按数字选（推荐）
#       sudo bash install.sh install  直接安装或更新
#       sudo bash install.sh check    只看有没有新版本，不动服务
#       sudo bash install.sh mirror   设置下载加速源
#       sudo bash install.sh status   查看状态
#       sudo bash install.sh uninstall 卸载

set -uo pipefail

# ============ 可改的配置 ============
APP_NAME="萤讯"
SERVICE="yingxun"
INSTALL_DIR="/opt/yingxun"
CONF_DIR="/etc/yingxun"
BIN_NAME="yingxun-server"
RUN_USER="yingxun"
REPO="planessr/yx"
DEFAULT_PORT="8080"
# 国内下载慢可设成镜像前缀，例如：export GH_PROXY=https://ghfast.top/
GH_PROXY="${GH_PROXY:-}"
# ====================================

MIRROR_FILE="$CONF_DIR/mirror.conf"
ENV_FILE="$CONF_DIR/yingxun.env"
BIN_PATH="$INSTALL_DIR/$BIN_NAME"
DATA_DIR="$INSTALL_DIR/data"
SERVICE_FILE="/etc/systemd/system/$SERVICE.service"
NEW_BIN="/tmp/$BIN_NAME.new"

C_G=$'\033[32m'; C_R=$'\033[31m'; C_Y=$'\033[33m'; C_B=$'\033[36m'; C_D=$'\033[2m'; C_N=$'\033[0m'

ok()   { echo "${C_G}✓${C_N} $*"; }
err()  { echo "${C_R}✗${C_N} $*"; }
warn() { echo "${C_Y}!${C_N} $*"; }
info() { echo "${C_B}·${C_N} $*"; }
line() { echo "${C_D}────────────────────────────────────────${C_N}"; }

need_root() {
  if [ "$(id -u)" -ne 0 ]; then
    err "需要管理员权限，请用：sudo bash $0"
    exit 1
  fi
}

need_systemd() {
  if [ ! -d /run/systemd/system ]; then
    err "这台机器没有运行 systemd，没法把服务装成开机自启的后台服务"
    echo
    info "常见于 Docker 容器、WSL、精简系统。"
    info "如果是容器，直接在容器里跑程序更合适："
    echo "     ${BIN_NAME} 配合环境变量 ADDR、DB_PATH、JWT_SECRET"
    info "如果是正常的云服务器或物理机，请确认是 Ubuntu/Debian/CentOS 等标准系统"
    exit 1
  fi
  if ! systemctl is-system-running >/dev/null 2>&1; then
    if [ "$(systemctl is-system-running 2>/dev/null)" != "running" ] && \
       [ "$(systemctl is-system-running 2>/dev/null)" != "degraded" ]; then
      err "systemd 状态异常：$(systemctl is-system-running 2>&1 | head -1)"
      exit 1
    fi
  fi
}

gen_password() {
  # 只取字母数字，避免 systemd 环境文件转义问题
  local len="${1:-14}"
  head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c "$len"
}

detect_arch() {
  case "$(uname -m)" in
    x86_64|amd64)  echo "linux-amd64" ;;
    aarch64|arm64) echo "linux-arm64" ;;
    *) err "不支持的处理器架构：$(uname -m)"; exit 1 ;;
  esac
}

is_installed() { [ -f "$BIN_PATH" ] && [ -f "$SERVICE_FILE" ]; }

current_version() { [ -f "$INSTALL_DIR/version" ] && cat "$INSTALL_DIR/version" || echo "未记录"; }

current_port() {
  if [ -f "$ENV_FILE" ]; then
    local a; a=$(grep -E '^ADDR=' "$ENV_FILE" | head -1 | cut -d= -f2-)
    echo "${a#:}"
  else
    echo "$DEFAULT_PORT"
  fi
}

local_ip() { hostname -I 2>/dev/null | awk '{print $1}'; }

# ---------- 下载 ----------
# 默认：GitHub 直连 + 多个国内加速源，谁先成功用谁。
# 想固定某个源：菜单里选「下载加速源」，或 export GH_PROXY=xxx
DL_SOURCES=(
  "https://ghfast.top/"
  "https://gh-proxy.com/"
  "https://ghproxy.net/"
  ""
)
DL_DIRECT_ONLY=0

# 读上次在菜单里选的加速源
load_mirror() {
  [ -n "${GH_PROXY:-}" ] && return 0
  [ -f "$MIRROR_FILE" ] || return 0
  local v
  v=$(tr -d ' \t\r\n' < "$MIRROR_FILE" 2>/dev/null || true)
  if [ "$v" = "direct" ]; then
    DL_DIRECT_ONLY=1
  elif [ -n "$v" ]; then
    GH_PROXY="$v"
  fi
  return 0
}

# 拿文件大小，用于判断下载有没有下完（经过任意能连通的源）
remote_size() {
  local rel="$1" p sz
  for p in "${DL_SOURCES[@]}"; do
    sz=$(curl -fsIL --connect-timeout 8 --max-time 20 "${p}https://github.com/${REPO}/releases/latest/download/${rel}" 2>/dev/null \
      | awk 'tolower($1)=="content-length:"{gsub(/\r/,"",$2); print $2}' | tail -1)
    if [ -n "${sz:-}" ] && [ "$sz" -gt 0 ] 2>/dev/null; then echo "$sz"; return 0; fi
  done
  return 1
}

# 把字节数说成人话
human_size() {
  local n="${1:-0}"
  if [ "$n" -ge 1048576 ]; then echo "$((n / 1048576)).$(((n % 1048576) * 10 / 1048576)) MB"
  elif [ "$n" -ge 1024 ]; then echo "$((n / 1024)) KB"
  else echo "$n B"; fi
}

# 多线路同时下，谁先完整下完用谁，其余的立刻掐掉。
# 以前这里一条进度都不打，十几兆卡住的时候人只能干瞪眼，
# 所以现在：每 3 秒报一次已下多少，25 秒一点没动就换线，最多等 8 分钟。
dl_race() {
  local rel="$1" out="$2"; shift 2
  local -a srcs=("$@")
  local i=0 p f url want="" got best lastbest=0 beg lastchange tick
  local -a pids=() files=()
  want=$(remote_size "$rel" 2>/dev/null || true)
  rm -f "$out".part*
  for p in "${srcs[@]}"; do
    i=$((i + 1))
    f="$out.part$i"
    url="${p}https://github.com/${REPO}/releases/latest/download/${rel}"
    info "并发线路 $i/${#srcs[@]}：$([ -z "$p" ] && echo 'GitHub 直连' || echo "$p")"
    curl -fL --connect-timeout 8 --max-time 480 -o "$f" "$url" >/dev/null 2>&1 &
    pids+=($!)
    files+=("$f")
  done
  beg=$SECONDS
  lastchange=$SECONDS
  tick=$SECONDS
  while [ $((SECONDS - beg)) -lt 480 ]; do
    best=0
    for i in "${!pids[@]}"; do
      if ! kill -0 "${pids[$i]}" 2>/dev/null; then
        if [ -s "${files[$i]}" ]; then
          got=$(stat -c%s "${files[$i]}" 2>/dev/null || echo 0)
          if [ -z "$want" ] || [ "$got" = "$want" ]; then
            mv -f "${files[$i]}" "$out"
            for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done
            wait 2>/dev/null
            rm -f "$out".part*
            echo
            ok "第 $i 条线路先下完（$(du -h "$out" | cut -f1)），其余已停"
            return 0
          fi
        fi
      fi
      if [ -s "${files[$i]}" ]; then
        got=$(stat -c%s "${files[$i]}" 2>/dev/null || echo 0)
        [ "$got" -gt "$best" ] 2>/dev/null && best=$got
      fi
    done

    # 有进展就重置"卡住"计时
    if [ "$best" -gt "$lastbest" ] 2>/dev/null; then
      lastbest=$best
      lastchange=$SECONDS
    fi

    # 每 3 秒报一次进度，手机上也能看出到底在不在动
    if [ $((SECONDS - tick)) -ge 3 ]; then
      tick=$SECONDS
      if [ -n "$want" ] && [ "$want" -gt 0 ] 2>/dev/null; then
        printf '  %s / %s（%d%%）· 已用 %d 秒\n' \
          "$(human_size "$best")" "$(human_size "$want")" \
          "$((best * 100 / want))" "$((SECONDS - beg))"
      else
        printf '  %s · 已用 %d 秒\n' "$(human_size "$best")" "$((SECONDS - beg))"
      fi
    fi

    # 25 秒一个字节都没涨：这条线路废了，别陪着干等 8 分钟
    if [ $((SECONDS - lastchange)) -ge 25 ]; then
      echo
      warn "25 秒没有进展，换成一条一条试"
      break
    fi
    sleep 0.3
  done
  for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done
  wait 2>/dev/null
  rm -f "$out".part*
  return 1
}

# 第一次用（还没在菜单里选过）就自动跑一遍短测速，挑当前能通且最快的那条，
# 免得碰上某个加速站当天挂了还干等超时
auto_pick_mirror() {
  [ -f "$MIRROR_FILE" ] && return 0
  [ -n "${GH_PROXY:-}" ] && return 0
  [ "${YX_NO_AUTOPICK:-0}" = "1" ] && return 0
  local p t best="" bestt=""
  for p in "${DL_SOURCES[@]}"; do
    [ -z "$p" ] && continue
    t=$(curl -fsSL -o /dev/null --connect-timeout 3 --max-time 6 -w "%{time_total}" \
      "${p}https://github.com/${REPO}/releases/latest/download/version.txt" 2>/dev/null) || t=""
    [ -z "$t" ] && continue
    if [ -z "$bestt" ] || awk "BEGIN{exit !($t < $bestt)}"; then bestt="$t"; best="$p"; fi
  done
  if [ -n "$best" ]; then
    mkdir -p "$CONF_DIR" 2>/dev/null
    printf '%s\n' "$best" > "$MIRROR_FILE" 2>/dev/null || true
    GH_PROXY="$best"
    info "自动挑了当前最快的一条下载线路：$best（${bestt} 秒）"
  fi
  return 0
}

dl_release() { # dl_release <文件名> <保存到>
  local rel="$1" out="$2" p url i=0 total
  local -a list=()
  load_mirror
  auto_pick_mirror
  if [ "$DL_DIRECT_ONLY" = "1" ]; then
    list=("")
  else
    # 测速选出的最快源排第一，其余加速源跟上，直连放最后兜底
    if [ -n "${GH_PROXY:-}" ]; then list+=("$GH_PROXY"); fi
    for p in "${DL_SOURCES[@]}"; do
      [ -n "${GH_PROXY:-}" ] && [ "$p" = "${GH_PROXY:-}" ] && continue
      list+=("$p")
    done
  fi
  total=${#list[@]}

  # 服务端程序体积十几兆，几条线路一起抢，明显更快
  case "$rel" in
    yingxun-server-*)
      if [ "$total" -ge 2 ]; then
        dl_race "$rel" "$out" "${list[@]}" && return 0
        warn "并发线路都没下完，改成一条一条试"
      fi
      ;;
  esac

  for p in "${list[@]}"; do
    i=$((i + 1))
    url="${p}https://github.com/${REPO}/releases/latest/download/${rel}"
    if [ -z "$p" ]; then
      info "下载 $rel · 第 $i/$total 条线路（GitHub 直连）"
    else
      info "下载 $rel · 第 $i/$total 条线路（$p）"
    fi
    if command -v curl >/dev/null 2>&1; then
      # -# 是进度条：一条一条试的时候能看出下了多少
      curl -fL -# --connect-timeout 10 --max-time 300 -o "$out" "$url" || true
      echo
    else
      wget -q --timeout=20 --tries=1 --show-progress -O "$out" "$url" 2>/dev/null
    fi
    if [ -s "$out" ]; then return 0; fi
    rm -f "$out"
    [ "$i" -lt "$total" ] && warn "这条没通，换下一条"
  done
  return 1
}

fetch_bin() {
  local arch
  arch=$(detect_arch)

  if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
    warn "缺少下载工具，正在安装 curl"
    if command -v apt-get >/dev/null 2>&1; then apt-get update -qq && apt-get install -y -qq curl
    elif command -v dnf >/dev/null 2>&1; then dnf install -y -q curl
    elif command -v yum >/dev/null 2>&1; then yum install -y -q curl
    fi
  fi

  rm -f "$NEW_BIN"
  dl_release "${BIN_NAME}-${arch}" "$NEW_BIN" || { err "所有下载源都失败了，可以指定加速源重试：export GH_PROXY=https://ghfast.top/"; return 1; }

  [ -s "$NEW_BIN" ] || { err "下载到的文件是空的"; return 1; }
  chmod +x "$NEW_BIN"
  # 简单校验：能不能识别出是 Linux 可执行文件
  if ! head -c 4 "$NEW_BIN" | grep -q ELF; then
    err "下载内容不是可执行程序，可能被网络拦截了"; rm -f "$NEW_BIN"; return 1
  fi
  ok "下载完成（$(du -h "$NEW_BIN" | cut -f1)）"
}

# ---------- 环境准备 ----------
ensure_user() {
  if ! id -u "$RUN_USER" >/dev/null 2>&1; then
    useradd -r -s /usr/sbin/nologin -d "$INSTALL_DIR" "$RUN_USER" 2>/dev/null \
      || useradd -r -s /sbin/nologin -d "$INSTALL_DIR" "$RUN_USER"
    ok "已创建运行账号 $RUN_USER"
  fi
}

# 老配置文件里没有的新选项，升级时自动补上
patch_env() {
  [ -f "$ENV_FILE" ] || return 0
  if ! grep -q '^UPLOAD_DIR=' "$ENV_FILE"; then
    cat >> "$ENV_FILE" <<EOF

UPLOAD_DIR=$DATA_DIR/uploads
# 语音通话打不通时，可在这里填自建中转服（见 README 第十六节）
# TURN_URL=turn:你的服务器IP:3478
# TURN_USER=yingxun
# TURN_PASS=换成你的密码
EOF
    ok "已补充附件相关配置（旧版本的配置文件缺这些）"
  fi
}

write_env() {
  local port="$1"
  mkdir -p "$CONF_DIR"
  if [ -f "$ENV_FILE" ]; then
    # 已有配置文件就地补，绝不整份重写：
    # 重写会把 TURN_URL / TURN_USER / TURN_PASS 这类手工加的东西一起抹掉，
    # 表现就是「升完级电话打不通，得再跑一遍 turn.sh」。
    sed -i "s|^ADDR=.*|ADDR=:$port|" "$ENV_FILE"
    grep -q '^ADDR=' "$ENV_FILE" || echo "ADDR=:$port" >> "$ENV_FILE"
    if ! grep -q '^JWT_SECRET=' "$ENV_FILE"; then
      local s2; s2=$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')
      echo "JWT_SECRET=$s2" >> "$ENV_FILE"
      warn "配置文件里缺登录密钥，已补上（需要重新登录一次）"
    fi
    grep -q '^DB_PATH=' "$ENV_FILE" || echo "DB_PATH=$DATA_DIR/yingxun.db" >> "$ENV_FILE"
    patch_env
    ok "已更新端口为 $port（登录状态、通话中转配置都保持不变）"
    return
  fi
  local secret; secret=$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')
  cat > "$ENV_FILE" <<EOF
ADDR=:$port
DB_PATH=$DATA_DIR/yingxun.db
JWT_SECRET=$secret
UPLOAD_DIR=$DATA_DIR/uploads
# 附件不会自动过期：清理交给后台的自动清理 / 手动清理
# 语音通话打不通时，可在这里填自建中转服（见 README 第十六节）
# TURN_URL=turn:你的服务器IP:3478
# TURN_USER=yingxun
# TURN_PASS=换成你的密码
EOF
  chmod 640 "$ENV_FILE"
  ok "已生成配置文件 $ENV_FILE"
}

write_service() {
  cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=$APP_NAME 服务端
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=$RUN_USER
Group=$RUN_USER
WorkingDirectory=$INSTALL_DIR
EnvironmentFile=$ENV_FILE
ExecStart=$BIN_PATH
Restart=always
RestartSec=3
LimitNOFILE=65535
NoNewPrivileges=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable "$SERVICE" >/dev/null 2>&1
  ok "已注册系统服务"
}

wait_health() {
  local port="$1" i
  for i in $(seq 1 20); do
    sleep 1
    if command -v curl >/dev/null 2>&1; then
      curl -fsS "http://127.0.0.1:$port/healthz" >/dev/null 2>&1 && return 0
    else
      (echo > /dev/tcp/127.0.0.1/"$port") >/dev/null 2>&1 && return 0
    fi
  done
  return 1
}

open_firewall() {
  local port="$1"
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow "$port"/tcp >/dev/null 2>&1 && ok "防火墙已放行 $port 端口"
  elif command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld; then
    firewall-cmd --permanent --add-port="$port"/tcp >/dev/null 2>&1
    firewall-cmd --reload >/dev/null 2>&1 && ok "防火墙已放行 $port 端口"
  fi
}

show_access() {
  local port="$1" ip; ip=$(local_ip)
  line
  echo "  服务地址（手机端填写）："
  if [ -n "$ip" ]; then
    echo "  ${C_G}http://$ip:$port${C_N}"
  else
    echo "  ${C_G}http://<服务器公网IP>:$port${C_N}"
  fi
  echo
  echo "  管理面板（浏览器打开）："
  # 后台入口可以在面板里改成自定义路径，改过就读 data/admin_path.txt
  admpath="/admin"
  if [ -f "$DATA_DIR/admin_path.txt" ]; then
    _ap="$(tr -d ' \t\r\n' < "$DATA_DIR/admin_path.txt")"
    [ -n "$_ap" ] && admpath="$_ap"
  fi
  if [ -n "$ip" ]; then
    echo "  ${C_G}http://$ip:$port$admpath${C_N}"
  else
    echo "  ${C_G}http://<服务器公网IP>:$port$admpath${C_N}"
  fi
  echo "  ${C_Y}管理员就是你注册的第一个账号${C_N}，用它的用户名和密码登录面板"
  echo "  ${C_D}配置目录 $CONF_DIR${C_N}"
  echo "  ${C_D}数据目录 $DATA_DIR（删了聊天记录就没了）${C_N}"
  line
}

# ---------- TLS 证书 ----------
# 自签根证书 + 服务器证书直接内嵌：装完就是加密传输，不依赖域名、不涉及备案。
# 证书绑定服务器 IP 47.108.151.153，换了 IP 需要重签（见 README 说明）。
TLS_CA_B64="LS0tLS1CRUdJTiBDRVJUSUZJQ0FURS0tLS0tCk1JSURhRENDQWxDZ0F3SUJBZ0lVZkQvSlVOQ24rb1Jwd0twSUtPMlZQdmxrSUNNd0RRWUpLb1pJaHZjTkFRRUwKQlFBd09qRUxNQWtHQTFVRUJoTUNRMDR4RURBT0JnTlZCQW9NQjFscGJtZFlkVzR4R1RBWEJnTlZCQU1NRUZscApibWRZZFc0Z1RHOWpZV3dnUTBFd0hoY05Nall4TWpFek1UWXpOREF4V2hjTk16WXhNakV3TVRZek5EQXhXakE2Ck1Rc3dDUVlEVlFRR0V3SkRUakVRTUE0R0ExVUVDZ3dIV1dsdVoxaDFiakVaTUJjR0ExVUVBd3dRV1dsdVoxaDEKYmlCTWIyTmhiQ0JEUVRDQ0FTSXdEUVlKS29aSWh2Y05BUUVCQlFBRGdnRVBBRENDQVFvQ2dnRUJBTW0xTTZUZQpteXlBWERiM1RDaGRpTHV5SWZOcERZUGhsK3MzWEZWUE1KODZXZlFFRWpncXMxUjFVT2xyWlFPaGcxMXVtT1hECk9iMFk4MVlVYWhKdEZyM3B4VjVVdjFIZUJ0S0ZYM3B3czJsNm8zclI1UnRFK1daZ3hDREN1SUUvWXR2WWJhRkMKUnJVWVN2ejNINHEvMTZEL2V5ZEtiNW4yMHgwdG9sd25CTzhaUWpuQ1pSdStvVGtSbnZoTlVmc1FvTTVHK3ZjMApMNk5GR0RYNUMzcGpaM2dyTVF2QzNmRGVHeXZuaERIaHhYb0E2WmdqTWJtVkZxNUJubU1tRGJUeHZ1WjlwRFNwCkhsY0ZmWlM5V1JvV3NYeG42TVFoNytCZjk0M0ZFSnhhOU5kYVRyQTdzUGRNMVFwV2c3dWdLQklDdnJVVFY2WXYKa1FqT05KeGhlczJZUjNNQ0F3RUFBYU5tTUdRd0hRWURWUjBPQkJZRUZNekRDQWVNTjhVUWEwNEh6VFVpSFJregpYTDRoTUI4R0ExVWRJd1FZTUJhQUZNekRDQWVNTjhVUWEwNEh6VFVpSFJrelhMNGhNQklHQTFVZEV3RUIvd1FJCk1BWUJBZjhDQVFBd0RnWURWUjBQQVFIL0JBUURBZ0VHTUEwR0NTcUdTSWIzRFFFQkN3VUFBNElCQVFCdlVTZVkKeExZUVpGejRrWUhQSm1TQXpsTmV3V0hLdFdlNll1NVptTTJweUp1Qm1lMTdoRTFoNk5pRVJLeUI1aTNTRk1DOApmTmEwRTU3aDhSR0k3eFBoR2ZrSC9ybVI3ZXRQQXNKQlVZT0txOXc3azYwdVEvcEllZTU1QyttNW9tUlRCTWh5CjZGOVhiYkUxRFJLaWt4N3drNm5JUlNpK2U1dnpyL1h2YVQvRDVoTWRiNWtSOFhEdXpCczRNZFNvVzJ2TWh3RWkKbklEcnYyL1pWN2YwTzRoV1FMais3WWVleTFZd1ZtNnhHeE9iUUxkQnBSMUxZSzlwQXplVGZqenJta1M1OWJTbQpCM2NncEdyY1lkUHNQVG5TbGVXc3dqbENSQXZYTDZWZXpvUEJIQ2pFSFg2ZlQyL0FWTTFoWithcVcydXJYSnRHCm1Ua2dMZnR5NkVyYzhjM3EKLS0tLS1FTkQgQ0VSVElGSUNBVEUtLS0tLQo="
TLS_CRT_B64="LS0tLS1CRUdJTiBDRVJUSUZJQ0FURS0tLS0tCk1JSURoVENDQW0yZ0F3SUJBZ0lVT3hwTFhZWUZZVHRsVUsyQmRabjlpRjk1eEFVd0RRWUpLb1pJaHZjTkFRRUwKQlFBd09qRUxNQWtHQTFVRUJoTUNRMDR4RURBT0JnTlZCQW9NQjFscGJtZFlkVzR4R1RBWEJnTlZCQU1NRUZscApibWRZZFc0Z1RHOWpZV3dnUTBFd0hoY05Nall4TWpFek1UWXpOREF4V2hjTk16WXhNakV3TVRZek5EQXhXakE0Ck1Rc3dDUVlEVlFRR0V3SkRUakVRTUE0R0ExVUVDZ3dIV1dsdVoxaDFiakVYTUJVR0ExVUVBd3dPTkRjdU1UQTQKTGpFMU1TNHhOVE13Z2dFaU1BMEdDU3FHU0liM0RRRUJBUVVBQTRJQkR3QXdnZ0VLQW9JQkFRQ1BlR25Hb1JIegprblY4RWhkUll4TjNKeEl0RHRLblZPR3FNRTk1TDZWUU5UUnZDSWVyc1k1ZlRDSFpMTHBIT2FxWmRPYzRtemNvCkJCREx6Wml2YllqdUM0ZUYzUG9oU0NNMGdkQXhibVk5cjljTmQ3QktmWE1hR29jR0ttTDhxeWRrRlVWQnM3MXoKSWcyOWV3aThzcS9NQ2RNTG05ZS9hemptUWZLZk5vOEVNenprRVRwTnU2QlYvQ2xhdjlBMFR5WGFFYTVNek5Dcgo4U3pEdXpoSDJTSG5nMFhrYnJmc2N2YURtcUFPZCtVUllBZmhuSnZSUGNMUTUzMTZZQmZDWTY5Mk1wdlNLMWpnCnlkVkprbzk1MnQ4c2UvdGlUeTZHQlB2VUtEbzFnaUI4WUJSMDVqOWQzSGIxZnhuTWQraHpsWFhDN0xNdGlLcHIKV3VISUJkUjNreDhUQWdNQkFBR2pnWVF3Z1lFd0R3WURWUjBSQkFnd0JvY0VMMnlYbVRBSkJnTlZIUk1FQWpBQQpNQTRHQTFVZER3RUIvd1FFQXdJRm9EQVRCZ05WSFNVRUREQUtCZ2dyQmdFRkJRY0RBVEFkQmdOVkhRNEVGZ1FVCmFNd3ZjQ0xGZDFvQkc2OUdaVTZhN0RXL1QwRXdId1lEVlIwakJCZ3dGb0FVek1NSUI0dzN4UkJyVGdmTk5TSWQKR1ROY3ZpRXdEUVlKS29aSWh2Y05BUUVMQlFBRGdnRUJBSFVyN0NncHdkazRCYllyT3VQT1B3bnd3aXphUUhtMgpMVGV4MVl3eHMxeTVyb1lpWGRMRE1raWp2RDZVZGtUeW5ZdFlNcTZTbUFkWkFkb213SnZBeVNsME1ZMjlGdVV4ClZ4UlhqbExqWlhUbGN4WWtrL292M256TzFjN0dsenFSRjduNnUrbnJYcVB5cmlpTDduTkFGWUZyaUlkbVdBVVkKNTJ0ZWVFdkFIN0IrUVVXZDFTMUpGMVVScGdOK3A4NnVNNjBrcVZEK2FJY1JXNC9RU0xYUFZJSSsrY25ydlFjRApmbHdrTkVEZ3QzM1BUcmxMd01lb3lvWm9TUlp2VXlBbjg0Wmh4QzFZNk1OMmswWVBsSEs4clIrOE00NWNOZG92CjNyb09ZazFRRVpMSE83S0hhT0ZSOHdLMnlVOURQekRXVkk2VnhQOWpsb0wxU3MwRWtQOHVHK1E9Ci0tLS0tRU5EIENFUlRJRklDQVRFLS0tLS0K"
TLS_KEY_B64="LS0tLS1CRUdJTiBQUklWQVRFIEtFWS0tLS0tCk1JSUV2Z0lCQURBTkJna3Foa2lHOXcwQkFRRUZBQVNDQktnd2dnU2tBZ0VBQW9JQkFRQ1BlR25Hb1JIemtuVjgKRWhkUll4TjNKeEl0RHRLblZPR3FNRTk1TDZWUU5UUnZDSWVyc1k1ZlRDSFpMTHBIT2FxWmRPYzRtemNvQkJETAp6Wml2YllqdUM0ZUYzUG9oU0NNMGdkQXhibVk5cjljTmQ3QktmWE1hR29jR0ttTDhxeWRrRlVWQnM3MXpJZzI5CmV3aThzcS9NQ2RNTG05ZS9hemptUWZLZk5vOEVNenprRVRwTnU2QlYvQ2xhdjlBMFR5WGFFYTVNek5DcjhTekQKdXpoSDJTSG5nMFhrYnJmc2N2YURtcUFPZCtVUllBZmhuSnZSUGNMUTUzMTZZQmZDWTY5Mk1wdlNLMWpneWRWSgprbzk1MnQ4c2UvdGlUeTZHQlB2VUtEbzFnaUI4WUJSMDVqOWQzSGIxZnhuTWQraHpsWFhDN0xNdGlLcHJXdUhJCkJkUjNreDhUQWdNQkFBRUNnZ0VBSUZUaGVYcTQ0ZXdpZjdoUCt1NVo1Nk10Ykd3SHV0L2REdzVlQ3BCYkw4MGQKcU53Q1B3WC9jS2htaEZ1WkN3NEt6UlJVT3lSM2RKUWQrTiszUmVsb1QwVFg0S25nMEhsQ1BjWDNWZnhzSEFDeApkUDZCQXZoc1pQaVBieXRFTFc2Z3JPUkNQRUUyTTJqOE1iUTFUdGp4MXdocndCVDV0TkNEL1JmbGhrMjBReHkyCmQ4TjVBRXdXdThaQVNTM05mL2gwd1ZGUkZuNldZSG1jZTlaMnB3STRuWVdIUGF6eUdvQXlYYkFNMkFDcUtTR2MKOTg0MGhaVmZPVzVrRFNtcStCWTdxRTl0V1dxQkJSSXRvRktqdHNTb1AvZmxyWTNIZmpqUWpDQjBmLzBjelE5bwpJRFZmR3V6VUlJaDF2VnBDY3Nnc3hRRVd6Sy9ESGxEUURacjgra1cwZVFLQmdRREVhcC9Mem50WDlRRGRqQ1ZWCmJCZ3RiY1BUNzR1cU45eTVpbm1wUEt3ZDQzVkdhOTlzMUUyQWlTMkR5dGtqT3NsdnFyOFZ6NGlmdDJTTVdGTXAKcDZ5OWVIZCtvTk1QWmxUSWVYaExTcWRBdC9CVm5NSjJUVXJwRE4rdXNyMDE3YWxkRVVRaVJTQk4zamtNWTA2bwpTeTMyaTVuVzJzQlJoU0l4NlVDNFZNQUFSd0tCZ1FDNi9oU3piOUtZVzhPMHlnc01zMGJJalRPNVppYjZpOXllCmlGVTVVaC9kc2hsU0poRGRxTmVRNGNtMjhzUjBkdTJTcVFudExoRHIvK0c3SllXb0IySllLYzhOdDNDdmFFVlYKL0pmbVVOdG9idEttOFVxeDhtRzZYRm95Y1d6THZEN1o3S1dUTDNGenAyQURiZ3lhQTdjdjhrbFFMMkN0cU1abQpjQk9zUzR2ODFRS0JnQU4zc215QnI3SEUxSWdVd2svNHdaQ0R3SkpNUjFYdytJZWFCejNTb1dOQnNiOVZoak5BCnFFR2RxbDBLUnIwVmU1cnFFOGVKeTJxdWJTc0JJQzY3RkJTZ1BOUFNlUWRya2hHYisyQ3c1N1QveWxGb25CSkUKbVE3Mk9EaTRWUmpQb2s3UFVEbWVxTXhYSVFDei9CNkNmVVErQUxCSFdsL1dEdDE4dGJUTFlqeGZBb0dCQUpiQQo2U2VRNjVQeHgySWwwYXEzamtWNXNVMnpVWkdFMktUbS9PNXRpMHRNbnFWZ0V4RGhZb2xudnh4RHRLYkFpdUJHCmI3NUwrVkNLeHczK1BqY3RYTmYvUFBLdUJhY2t4V0dCZDJVem92QWJDTEdXcnNXdng2SmJla3hZcllIRGpsaGIKTlZIb1dlc0g4WnhTU002U1dFbkxaOWZCbW92bkdhelVoc2ZOVUZyUkFvR0JBSlNucVhtMlhrRHJ4SnRtbk5KagphMVdNSHVtSDNmSDIrUjltSjBVL0JIVWlibFR4aTdwQ2dFTGQ3UWJ5eFVPQjBTSklWZ1lVbFAyVitLbC8yeUNiCitIbzNpcldWMmhqSUNCRkdMUzdBZlFMd2ZhZjgyVnpZRGVUaVlOdFJLcFpFVURkWWRZNmJRdXZXWXNHT1YvWmoKbC9JYjNnMFZsVHNLV01QRGZUcDYzYi9DCi0tLS0tRU5EIFBSSVZBVEUgS0VZLS0tLS0K"

deploy_tls() {
  local dir="$DATA_DIR/tls"
  mkdir -p "$dir"
  # 已经有证书就不动，免得覆盖掉用户自己换过的
  if [ -s "$dir/server.crt" ] && [ -s "$dir/server.key" ]; then
    ok "加密证书已存在，保留原样"
    return 0
  fi
  printf '%s' "$TLS_CRT_B64" | base64 -d > "$dir/server.crt" 2>/dev/null
  printf '%s' "$TLS_KEY_B64" | base64 -d > "$dir/server.key" 2>/dev/null
  if [ -s "$dir/server.crt" ] && [ -s "$dir/server.key" ]; then
    chmod 644 "$dir/server.crt"
    chmod 600 "$dir/server.key"
    chown -R "$RUN_USER:$RUN_USER" "$dir" 2>/dev/null
    ok "已部署加密证书，HTTPS 生效"
  else
    warn "证书部署失败，服务将以明文方式运行"
    rm -f "$dir/server.crt" "$dir/server.key"
  fi
}

# ---------- 安装 / 更新 ----------
do_install() {
  local fresh="$1"   # 1=全新安装  0=更新
  need_root; need_systemd
  echo
  info "${APP_NAME}服务端部署开始"

  if [ "$fresh" = "1" ] && is_installed; then
    warn "检测到已经装过了，改用更新流程"
    fresh=0
  fi

  local port
  if [ "$fresh" = "1" ]; then
    port=$(current_port)
    read -r -p "监听端口 [回车默认 $port]：" ans
    [ -n "${ans:-}" ] && port="$ans"
    if ! echo "$port" | grep -qE '^[0-9]+$' || [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
      err "端口不合法"; return 1
    fi
  else
    port=$(current_port)
  fi

  mkdir -p "$INSTALL_DIR" "$DATA_DIR"
  ensure_user
  deploy_tls
  write_env "$port"

  # 更新时先备份，出事能回滚
  if [ "$fresh" = "0" ] && [ -f "$BIN_PATH" ]; then
    cp -f "$BIN_PATH" "$BIN_PATH.bak" && info "已备份旧程序"
  fi

  fetch_bin || { err "下载失败，什么都没改"; return 1; }

  systemctl stop "$SERVICE" >/dev/null 2>&1
  mv -f "$NEW_BIN" "$BIN_PATH"
  chmod +x "$BIN_PATH"
  chown -R "$RUN_USER:$RUN_USER" "$INSTALL_DIR" 2>/dev/null

  write_service
  systemctl restart "$SERVICE"

  if wait_health "$port"; then
    # 记下装的是哪个版本，方便「检查更新」比对
    local vtmp; vtmp=$(mktemp)
    if dl_release version.txt "$vtmp" >/dev/null 2>&1 && [ -s "$vtmp" ]; then
      tr -d ' \t\r\n' < "$vtmp" > "$INSTALL_DIR/version"
    else
      date '+%Y-%m-%d %H:%M:%S' > "$INSTALL_DIR/version"
    fi
    rm -f "$vtmp"
    ok "服务已启动，健康检查通过"
    open_firewall "$port"
    ensure_turn_alive

    # 没配过中转服就顺手配上，跨城通话才能稳
    if ! grep -q '^TURN_URL=' "$ENV_FILE" 2>/dev/null; then
      setup_turn || warn "中转服没配成，跨城通话可能打不通，可在菜单里重试"
    fi
    show_access "$port"
    [ "$fresh" = "0" ] && ok "更新完成，聊天数据未动"
  else
    err "启动后没响应，正在回滚"
    if [ -f "$BIN_PATH.bak" ]; then
      mv -f "$BIN_PATH.bak" "$BIN_PATH"
      systemctl restart "$SERVICE"
      warn "已恢复到更新前的版本"
    fi
    echo
    warn "下面是最近的日志，方便排查："
    journalctl -u "$SERVICE" -n 20 --no-pager
    return 1
  fi
}

# ---------- 重装 ----------
do_reinstall() {
  need_root
  if ! is_installed; then warn "还没装过，直接走安装"; do_install 1; return; fi
  echo
  warn "重装会把程序整个替换掉，聊天数据保留"
  read -r -p "确认继续？(y/N)：" c
  [ "${c:-N}" = "y" ] || [ "${c:-N}" = "Y" ] || { info "已取消"; return 0; }
  do_install 0
}

# ---------- 卸载 ----------
do_uninstall() {
  need_root
  if ! is_installed; then warn "没检测到安装记录"; return 0; fi
  echo
  warn "即将停止并移除服务"
  read -r -p "确认卸载？(y/N)：" c
  [ "${c:-N}" = "y" ] || [ "${c:-N}" = "Y" ] || { info "已取消"; return 0; }

  systemctl stop "$SERVICE" >/dev/null 2>&1
  systemctl disable "$SERVICE" >/dev/null 2>&1
  rm -f "$SERVICE_FILE"; systemctl daemon-reload
  ok "服务已移除"

  read -r -p "要不要连聊天数据一起删掉？删了无法恢复 (y/N)：" d
  if [ "${d:-N}" = "y" ] || [ "${d:-N}" = "Y" ]; then
    rm -rf "$DATA_DIR" && ok "数据已删除"
  else
    info "数据保留在 $DATA_DIR"
  fi

  rm -f "$BIN_PATH" "$BIN_PATH.bak" "$INSTALL_DIR/version"
  read -r -p "配置文件（含登录密钥）也删掉？(y/N)：" e
  if [ "${e:-N}" = "y" ] || [ "${e:-N}" = "Y" ]; then
    rm -rf "$CONF_DIR" && ok "配置已删除"
  else
    info "配置保留在 $CONF_DIR"
  fi
  ok "卸载完成"
}

# ---------- 前台运行（容器、没有 systemd 的环境） ----------
do_run() {
  local port="${2:-$DEFAULT_PORT}"
  mkdir -p "$INSTALL_DIR" "$DATA_DIR"
  fetch_bin || exit 1
  mv -f "$NEW_BIN" "$BIN_PATH"; chmod +x "$BIN_PATH"
  cd "$INSTALL_DIR" || exit 1
  ok "准备就绪，Ctrl+C 停止"
  info "管理员账号密码会在下面启动日志里打印"
  show_access "$port"
  ADDR=":$port" DB_PATH="$DATA_DIR/yingxun.db" exec "$BIN_PATH"
}

# ---------- 状态 ----------
do_status() {
  need_root
  if ! is_installed; then warn "还没安装"; return 0; fi
  local port; port=$(current_port)
  line
  echo "  ${APP_NAME}服务端"
  echo "  运行状态：$(systemctl is-active "$SERVICE" 2>/dev/null)"
  echo "  开机自启：$(systemctl is-enabled "$SERVICE" 2>/dev/null)"
  echo "  监听端口：$port"
  echo "  安装时间：$(current_version)"
  echo "  程序大小：$(du -h "$BIN_PATH" 2>/dev/null | cut -f1)"
  echo "  数据大小：$(du -sh "$DATA_DIR" 2>/dev/null | cut -f1)"
  line
  show_access "$port"
}

# ---------- 日志 ----------
do_logs() {
  need_root
  is_installed || { warn "还没安装"; return 0; }
  warn "进入日志后按 q 退出"
  journalctl -u "$SERVICE" -n 100 -f
}

# ---------- 改端口 ----------
do_port() {
  need_root
  is_installed || { warn "还没安装"; return 0; }
  local old; old=$(current_port)
  read -r -p "新的端口 [当前 $old]：" p
  [ -z "${p:-}" ] && { info "没改"; return 0; }
  if ! echo "$p" | grep -qE '^[0-9]+$' || [ "$p" -lt 1 ] || [ "$p" -gt 65535 ]; then
    err "端口不合法"; return 1
  fi
  sed -i "s|^ADDR=.*|ADDR=:$p|" "$ENV_FILE"
  systemctl restart "$SERVICE"
  if wait_health "$p"; then
    ok "端口已改为 $p"
    open_firewall "$p"
    show_access "$p"
  else
    err "改完起不来，正在还原"
    sed -i "s|^ADDR=.*|ADDR=:$old|" "$ENV_FILE"
    systemctl restart "$SERVICE"
    warn "已恢复为 $old"
  fi
}


# ---------- 语音通话中转 ----------
# 公网直连在部分网络下打不通，这里装一个中转服兜底。
# 装好之后任何网络环境都能打通，语音码率很低，一台小机器能同时扛几十路。

public_ip() {
  local ip
  for u in https://api.ipify.org https://ifconfig.me/ip https://ip.sb; do
    ip=$(curl -s --max-time 6 "$u" 2>/dev/null | head -c 64 | tr -d '\r\n ')
    if echo "$ip" | grep -qE '^[0-9]{1,3}(\.[0-9]{1,3}){3}$'; then
      echo "$ip"; return 0
    fi
  done
  echo ""
}

is_private_ip() {
  case "$1" in
    10.*|192.168.*|127.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*) return 0 ;;
    *) return 1 ;;
  esac
}

open_turn_firewall() {
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow 3478/tcp >/dev/null 2>&1
    ufw allow 3478/udp >/dev/null 2>&1
    ufw allow 49152:65535/udp >/dev/null 2>&1
    info "已在 ufw 放行中转端口"
  elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
    firewall-cmd --permanent --add-port=3478/tcp >/dev/null 2>&1
    firewall-cmd --permanent --add-port=3478/udp >/dev/null 2>&1
    firewall-cmd --permanent --add-port=49152-65535/udp >/dev/null 2>&1
    firewall-cmd --reload >/dev/null 2>&1
    info "已在 firewalld 放行中转端口"
  fi
}

setup_turn() {
  need_root
  echo
  info "配置语音通话中转（跨城通话必需）"

  local ip; ip=$(public_ip)
  if [ -z "$ip" ]; then
    warn "拿不到公网 IP，跳过自动配置"
    warn "请确认这台机器有公网地址，然后重新执行本项"
    return 1
  fi
  if is_private_ip "$ip"; then
    warn "检测到的地址 $ip 是内网地址，这台机器对外不可直达"
    warn "如果路由器上没做端口映射，中转服外部访问不到，跨城仍然打不通"
    read -r -p "仍然继续配置？(y/N)：" go
    [ "${go:-}" = "y" ] || return 1
  fi
  info "公网 IP：$ip"

  if ! command -v turnserver >/dev/null 2>&1; then
    info "安装 coturn…"
    (apt-get update -qq && apt-get install -y -qq coturn) >/dev/null 2>&1
    if ! command -v turnserver >/dev/null 2>&1; then
      err "coturn 安装失败，检查一下 apt 源和网络"
      return 1
    fi
  fi

  local user="yingxun"
  local pass; pass=$(gen_password 16)

  cat > /etc/turnserver.conf <<EOF
# 萤讯语音通话中转配置（由安装脚本生成）
listening-port=3478
fingerprint
lt-cred-mech
user=$user:$pass
realm=yingxun
external-ip=$ip
min-port=49152
max-port=65535
no-cli
no-multicast-peers
no-tls
no-dtls
EOF

  # 另存一份到 /etc/yingxun/turn.conf，权限放宽：服务端进程是 yingxun 用户，
  # 直接读 /etc/turnserver.conf 可能读不到，读不到就发不出去中转地址，电话就打不通
  mkdir -p "$CONF_DIR"
  cp -f /etc/turnserver.conf "$CONF_DIR/turn.conf"
  chmod 644 "$CONF_DIR/turn.conf"

  # 允许服务账号自己重启 coturn：后台点「开启中转」「检查并修复」要能真的把服务拉起来，
  # 不然只能在 SSH 里手动 systemctl restart
  if [ -d /etc/sudoers.d ]; then
    cat > /etc/sudoers.d/yingxun-coturn <<EOF
$RUN_USER ALL=(root) NOPASSWD: /usr/local/bin/yingxun-turn-apply, /bin/systemctl restart coturn, /bin/systemctl start coturn, /bin/systemctl is-active coturn, /usr/bin/systemctl restart coturn, /usr/bin/systemctl start coturn
EOF
    chmod 440 /etc/sudoers.d/yingxun-coturn
  fi

  # 后台一键配置助手：网页上点「开启中转」就由它来写配置、重启 coturn
  cat > /usr/local/bin/yingxun-turn-apply <<'EOS'
#!/usr/bin/env bash
set -u
HOST="${1:-}"; USER="${2:-yingxun}"; PASS="${3:-}"
if [ -z "$HOST" ] || [ -z "$PASS" ]; then echo "用法：yingxun-turn-apply <公网IP> <账号> <密码>"; exit 2; fi
CONF=/etc/turnserver.conf
cat > "$CONF" <<EOF2
# 萤讯语音通话中转（服务端自动写入，手动改会被覆盖）
listening-port=3478
fingerprint
lt-cred-mech
user=$USER:$PASS
realm=yingxun
external-ip=$HOST
min-port=49152
max-port=65535
no-cli
no-multicast-peers
no-tls
no-dtls
EOF2
mkdir -p /etc/yingxun
cp -f "$CONF" /etc/yingxun/turn.conf
chmod 644 /etc/yingxun/turn.conf
systemctl enable coturn >/dev/null 2>&1
systemctl restart coturn >/dev/null 2>&1
sleep 1
if systemctl is-active --quiet coturn; then echo "OK 中转已就绪 turn:$HOST:3478"; exit 0; fi
echo "coturn 没起来：journalctl -u coturn -n 30"
exit 1
EOS
  chmod 755 /usr/local/bin/yingxun-turn-apply

  if [ -f /etc/default/coturn ]; then
    sed -i 's/^#*TURNSERVER_ENABLED=.*/TURNSERVER_ENABLED=1/' /etc/default/coturn
    grep -q '^TURNSERVER_ENABLED=1' /etc/default/coturn || echo 'TURNSERVER_ENABLED=1' >> /etc/default/coturn
  fi

  systemctl enable coturn >/dev/null 2>&1
  systemctl restart coturn >/dev/null 2>&1
  sleep 1
  if ! systemctl is-active --quiet coturn; then
    err "中转服没起来，用 journalctl -u coturn 看看原因"
    return 1
  fi

  open_turn_firewall

  # 写进服务端配置，客户端会自动拉取
  sed -i '/^TURN_URL=/d; /^TURN_USER=/d; /^TURN_PASS=/d' "$ENV_FILE" 2>/dev/null
  cat >> "$ENV_FILE" <<EOF
TURN_URL=turn:$ip:3478?transport=udp,turn:$ip:3478?transport=tcp
TURN_USER=$user
TURN_PASS=$pass
EOF

  systemctl restart "$SERVICE" >/dev/null 2>&1
  sleep 1

  ok "中转服已就绪：turn:$ip:3478"
  info "客户端不需要重新安装，下次通话自动生效"
  echo
  info "如果云厂商有安全组，还要在控制台放行："
  echo "    TCP 3478、UDP 3478、UDP 49152-65535"
}

# 升级、重启之后把通话中转顺手拉起来：配置在、服务没跑，就重启一次，
# 免得每次更新完都要人再跑一遍 turn.sh
ensure_turn_alive() {
  [ -f /etc/turnserver.conf ] || return 0
  command -v systemctl >/dev/null 2>&1 || return 0
  systemctl is-active --quiet coturn 2>/dev/null && return 0
  systemctl enable coturn >/dev/null 2>&1
  systemctl restart coturn >/dev/null 2>&1
  sleep 1
  if systemctl is-active --quiet coturn; then
    ok "通话中转服务已自动拉起"
  else
    warn "通话中转没起来，执行 journalctl -u coturn -n 50 看原因"
  fi
}

# ---------- 菜单 ----------
# ---------- 检查更新（只看，不动服务） ----------
do_check_update() {
  need_root
  echo
  local tmp rv cur
  tmp=$(mktemp)
  if ! dl_release version.txt "$tmp"; then
    err "拉不到版本信息，先去 9) 换个加速源再试"
    rm -f "$tmp"
    return 1
  fi
  rv=$(tr -d ' \t\r\n' < "$tmp")
  rm -f "$tmp"
  case "$rv" in
    ""|*[!0-9A-Za-z._-]*)
      err "拉到的不是版本号（加速站有时会用网页顶替文件），换个源再试"
      return 1 ;;
  esac
  cur=$(current_version)
  line
  info "这台服务器上装的：${C_B}$cur${C_N}"
  info "GitHub 上最新的：${C_B}$rv${C_N}"
  line
  if [ "$rv" = "$cur" ]; then
    ok "已经是最新版，什么都不用做"
  else
    warn "有新版本，回菜单选 1) 更新到最新版（聊天数据不动）"
  fi
  echo
}

# ---------- 下载加速源 ----------
do_mirror() {
  need_root
  local prefixes=("" "https://ghfast.top/" "https://gh-proxy.com/" "https://ghproxy.net/")
  local cur="自动（加速源优先，直连兜底）"
  if [ -f "$MIRROR_FILE" ]; then
    local v; v=$(tr -d ' \t\r\n' < "$MIRROR_FILE" 2>/dev/null || true)
    [ "$v" = "direct" ] && cur="只走 GitHub 直连"
    [ -n "$v" ] && [ "$v" != "direct" ] && cur="$v"
  elif [ -n "${GH_PROXY:-}" ]; then
    cur="$GH_PROXY （环境变量指定）"
  fi
  echo
  line
  echo "  ${C_B}下载加速源${C_N}"
  line
  echo "  当前：${C_G}$cur${C_N}"
  echo
  echo "  0) 自动：先挨个试下面的加速源，全不通再走直连"
  echo "  1) 只走 GitHub 直连（不用加速）"
  echo "  2) ghfast.top（最快，默认推荐）"
  echo "  3) gh-proxy.com"
  echo "  4) ghproxy.net"
  echo "  5) 自己填一个前缀"
  echo "  6) 测速，自动选最快的那条"
  line
  read -r -p "请选择：" c
  mkdir -p "$CONF_DIR" 2>/dev/null
  case "${c:-}" in
    0)
      rm -f "$MIRROR_FILE"; GH_PROXY=""; DL_DIRECT_ONLY=0
      ok "已设为自动" ;;
    1)
      printf 'direct\n' > "$MIRROR_FILE"; DL_DIRECT_ONLY=1; GH_PROXY=""
      ok "已设为只走 GitHub 直连" ;;
    2|3|4)
      local idx=$((c - 1))
      printf '%s\n' "${prefixes[$idx]}" > "$MIRROR_FILE"
      GH_PROXY="${prefixes[$idx]}"; DL_DIRECT_ONLY=0
      ok "已设好：${prefixes[$idx]}" ;;
    5)
      read -r -p "输入前缀（例如 https://ghfast.top/）：" mp
      if [ -z "${mp:-}" ]; then warn "没填，保持原样"; return 0; fi
      case "$mp" in */) ;; *) mp="$mp/" ;; esac
      printf '%s\n' "$mp" > "$MIRROR_FILE"
      GH_PROXY="$mp"; DL_DIRECT_ONLY=0
      ok "已设好：$mp" ;;
    6)
      do_speedtest ;;
    *) warn "没有这个选项" ;;
  esac
}

# 逐个源跑一遍，谁快用谁，结果记下来
do_speedtest() {
  need_root
  local -a srcs=("" "https://ghfast.top/" "https://gh-proxy.com/" "https://ghproxy.net/")
  local p t name best="" bestt=""
  echo
  info "测速中：每个源各下一遍 install.sh（约 30KB），看完再选，别急"
  line
  for p in "${srcs[@]}"; do
    if [ -z "$p" ]; then name="GitHub 直连"; else name="$p"; fi
    printf "  %-28s " "$name"
    t=$(curl -fsSL -o /dev/null --connect-timeout 6 --max-time 30 -w "%{time_total}" \
      "${p}https://github.com/${REPO}/releases/latest/download/install.sh" 2>/dev/null) || t=""
    if [ -z "$t" ]; then
      echo "连不上"
      continue
    fi
    printf "%s 秒\n" "$t"
    if [ -z "$bestt" ] || awk "BEGIN{exit !($t < $bestt)}"; then
      bestt="$t"; best="$p"
    fi
  done
  line
  if [ -z "$bestt" ]; then
    err "一个都没测通，先看看这台机器能不能上外网"
    return 1
  fi
  mkdir -p "$CONF_DIR" 2>/dev/null
  if [ -z "$best" ]; then
    printf 'direct\n' > "$MIRROR_FILE"
    DL_DIRECT_ONLY=1; GH_PROXY=""
    ok "最快是 GitHub 直连（${bestt} 秒），已记下"
  else
    printf '%s\n' "$best" > "$MIRROR_FILE"
    DL_DIRECT_ONLY=0; GH_PROXY="$best"
    ok "最快是 $best（${bestt} 秒），已记下，以后下载都走它"
  fi
  echo
}

menu() {
  while true; do
    echo
    line
    echo "  ${C_B}${APP_NAME}服务端管理${C_N}"
    line
    if is_installed; then
      local st; st=$(systemctl is-active "$SERVICE" 2>/dev/null)
      if [ "$st" = "active" ]; then
        echo "  当前状态：${C_G}运行中${C_N} · 端口 $(current_port) · 版本 $(current_version)"
      else
        echo "  当前状态：${C_R}$st${C_N} · 版本 $(current_version)"
      fi
    else
      echo "  当前状态：${C_Y}未安装${C_N}"
    fi
    line
    if is_installed; then
      echo "  1) 更新到最新版（保留数据）"
      echo "  2) 重新安装（保留数据）"
      echo "  3) 卸载"
      echo "  4) 查看运行状态"
      echo "  5) 实时日志"
      echo "  6) 修改端口"
      echo "  7) 配置通话中转（跨城打不通时用）"
      echo "  8) 检查有没有新版本（只看，不动服务）"
      echo "  9) 下载加速源"
    else
      echo "  1) 立即安装"
      echo "  2) 查看安装说明"
      echo "  3) 下载加速源"
    fi
    echo "  0) 退出"
    line
    read -r -p "请选择：" choice
    if is_installed; then
      case "${choice:-}" in
        1) do_install 0 ;;
        2) do_reinstall ;;
        3) do_uninstall ;;
        4) do_status ;;
        5) do_logs ;;
        6) do_port ;;
        7) setup_turn ;;
        8) do_check_update ;;
        9) do_mirror ;;
        0|q|Q) echo "再见"; exit 0 ;;
        *) warn "没有这个选项" ;;
      esac
    else
      case "${choice:-}" in
        1) do_install 1 ;;
        2) help_text ;;
        3) do_mirror ;;
        0|q|Q) echo "再见"; exit 0 ;;
        *) warn "没有这个选项" ;;
      esac
    fi
  done
}

help_text() {
  echo
  echo "  安装位置：$INSTALL_DIR"
  echo "  配置位置：$CONF_DIR/yingxun.env（端口、数据库路径、登录密钥）"
  echo "  数据位置：$DATA_DIR（聊天记录和账号都在这）"
  echo "  系统服务：$SERVICE.service，开机自启、崩了自动拉起"
  echo
  echo "  装完手机端填：http://服务器IP:端口"
  echo
}

case "${1:-}" in
  install)   do_install 1 ;;
  update)    do_install 0 ;;
  reinstall) do_reinstall ;;
  uninstall) do_uninstall ;;
  status)    do_status ;;
  check)     do_check_update ;;
  mirror)    do_mirror ;;
  run)       do_run "$@" ;;
  *)         need_root; menu ;;
esac