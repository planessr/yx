#!/usr/bin/env bash
# 萤讯 · 语音通话中转一键安装
# 适用场景：家里或内网服务器通过 Cloudflare Tunnel 对公网提供信令，
#          语音通话需要一台带公网 IP 的机器做中转兜底。
# 这台机器只跑中转，不装萤讯主体，1 核 1G 的小机器就够。
#
# 用法：sudo bash turn.sh

set -u

C_R='\033[31m'; C_G='\033[32m'; C_Y='\033[33m'; C_B='\033[36m'; C_D='\033[90m'; C_N='\033[0m'
ok()   { echo -e "${C_G}✓${C_N} $*"; }
err()  { echo -e "${C_R}✗${C_N} $*"; }
warn() { echo -e "${C_Y}!${C_N} $*"; }
info() { echo -e "${C_B}·${C_N} $*"; }
line() { echo -e "${C_D}────────────────────────────────────────${C_N}"; }

PORT=3478
MIN_PORT=49152
MAX_PORT=65535
CONF=/etc/turnserver.conf

need_root() {
  [ "$(id -u)" = "0" ] || { err "请用 root 执行：sudo bash turn.sh"; exit 1; }
}

detect_pm() {
  if command -v apt-get >/dev/null 2>&1; then echo apt
  elif command -v dnf >/dev/null 2>&1; then echo dnf
  elif command -v yum >/dev/null 2>&1; then echo yum
  else echo none; fi
}

public_ip() {
  local ip
  for u in https://api.ipify.org https://ifconfig.me/ip https://ip.sb https://ipinfo.io/ip; do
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

gen_pass() {
  head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 18
}

install_coturn() {
  local pm; pm=$(detect_pm)
  if command -v turnserver >/dev/null 2>&1; then
    info "coturn 已存在，跳过安装"
    return 0
  fi
  info "安装 coturn…"
  case "$pm" in
    apt)
      apt-get update -qq >/dev/null 2>&1
      DEBIAN_FRONTEND=noninteractive apt-get install -y -qq coturn >/dev/null 2>&1
      ;;
    dnf)
      dnf install -y -q coturn >/dev/null 2>&1
      ;;
    yum)
      yum install -y -q coturn >/dev/null 2>&1
      ;;
    *)
      err "认不出系统包管理器，请手动安装 coturn 后重跑"
      exit 1
      ;;
  esac
  command -v turnserver >/dev/null 2>&1 || { err "coturn 安装失败"; exit 1; }
  ok "coturn 已安装"
}

write_conf() {
  local ip="$1" user="$2" pass="$3"
  cat > "$CONF" <<EOF
# 萤讯语音通话中转（由 turn.sh 生成）
listening-port=$PORT
fingerprint
lt-cred-mech
user=$user:$pass
realm=yingxun
external-ip=$ip
min-port=$MIN_PORT
max-port=$MAX_PORT
no-cli
no-multicast-peers
no-tls
no-dtls
EOF
  ok "配置已写入 $CONF"
}

# 给服务端留一个助手：网页上点「开启中转」时由它来写配置、重启 coturn。
# 有了它，改中转这件事就完全在后台点，不用再上 SSH 敲脚本。
install_apply_helper() {
  cat > /usr/local/bin/yingxun-turn-apply <<'EOS'
#!/usr/bin/env bash
# 由萤讯服务端调用：yingxun-turn-apply <公网IP> <账号> <密码>
set -u
HOST="${1:-}"; USER="${2:-yingxun}"; PASS="${3:-}"
if [ -z "$HOST" ] || [ -z "$PASS" ]; then
  echo "用法：yingxun-turn-apply <公网IP> <账号> <密码>"
  exit 2
fi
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
if systemctl is-active --quiet coturn; then
  echo "OK 中转已就绪 turn:$HOST:3478"
  exit 0
fi
echo "coturn 没起来：journalctl -u coturn -n 30"
exit 1
EOS
  chmod 755 /usr/local/bin/yingxun-turn-apply

  if [ -d /etc/sudoers.d ]; then
    local su="yingxun"
    id -u "$su" >/dev/null 2>&1 || su="$(id -un)"
    cat > /etc/sudoers.d/yingxun-coturn <<EOF3
$su ALL=(root) NOPASSWD: /usr/local/bin/yingxun-turn-apply, /bin/systemctl restart coturn, /bin/systemctl start coturn, /usr/bin/systemctl restart coturn, /usr/bin/systemctl start coturn
EOF3
    chmod 440 /etc/sudoers.d/yingxun-coturn
  fi
}

enable_service() {
  if [ -f /etc/default/coturn ]; then
    sed -i 's/^#*TURNSERVER_ENABLED=.*/TURNSERVER_ENABLED=1/' /etc/default/coturn
    grep -q '^TURNSERVER_ENABLED=1' /etc/default/coturn || echo 'TURNSERVER_ENABLED=1' >> /etc/default/coturn
  fi

  if [ -d /run/systemd/system ]; then
    systemctl enable coturn >/dev/null 2>&1
    systemctl restart coturn >/dev/null 2>&1
    sleep 1.5
    if systemctl is-active --quiet coturn; then
      ok "中转服务已启动"
    else
      err "服务没起来，执行 journalctl -u coturn -n 50 看原因"
      exit 1
    fi
  else
    # 容器之类没有 systemd 的环境，直接前台拉起
    warn "当前环境没有 systemd，改用后台进程方式启动"
    pkill -x turnserver >/dev/null 2>&1
    nohup turnserver -c "$CONF" >/var/log/turnserver.log 2>&1 &
    sleep 1.5
    if pgrep -x turnserver >/dev/null 2>&1; then
      ok "中转服务已在后台运行"
    else
      err "启动失败，看 /var/log/turnserver.log"
      exit 1
    fi
  fi
}

open_firewall() {
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow $PORT/tcp >/dev/null 2>&1
    ufw allow $PORT/udp >/dev/null 2>&1
    ufw allow $MIN_PORT:$MAX_PORT/udp >/dev/null 2>&1
    ok "已在 ufw 放行端口"
  elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
    firewall-cmd --permanent --add-port=$PORT/tcp >/dev/null 2>&1
    firewall-cmd --permanent --add-port=$PORT/udp >/dev/null 2>&1
    firewall-cmd --permanent --add-port=$MIN_PORT-$MAX_PORT/udp >/dev/null 2>&1
    firewall-cmd --reload >/dev/null 2>&1
    ok "已在 firewalld 放行端口"
  else
    info "没检测到开启的本地防火墙，跳过"
  fi
}

self_check() {
  info "自检：监听端口"
  if command -v ss >/dev/null 2>&1; then
    if ss -lun 2>/dev/null | grep -q ":$PORT\b"; then
      ok "UDP $PORT 正在监听"
    else
      warn "没看到 UDP $PORT 监听，可能被占用或启动失败"
    fi
  fi
}

main() {
  need_root
  echo
  line
  echo "  萤讯 · 语音通话中转安装"
  line

  local ip; ip=$(public_ip)
  if [ -z "$ip" ]; then
    err "拿不到公网 IP。这台机器必须直接有公网地址（云服务器一般都有）"
    exit 1
  fi
  if is_private_ip "$ip"; then
    err "探测到的是内网地址 $ip，这台机器对外不可直达"
    err "语音中转必须用带公网 IP 的机器，云服务器才能用"
    exit 1
  fi
  ok "公网 IP：$ip"

  install_coturn

  local user="yingxun"
  local pass; pass=$(gen_pass)

  write_conf "$ip" "$user" "$pass"
  # 另存一份到 /etc/yingxun/turn.conf：服务端跑在普通用户下，
  # 读不到 /etc/turnserver.conf 就会以为这台机器没配中转，网页开关点了也没用
  mkdir -p /etc/yingxun
  cp -f "$CONF" /etc/yingxun/turn.conf
  chmod 644 /etc/yingxun/turn.conf
  ok "配置副本已写到 /etc/yingxun/turn.conf（服务端读得到）"
  install_apply_helper
  ok "后台一键配置助手已装好"
  enable_service
  open_firewall
  self_check

  echo
  line
  echo -e "  ${C_G}中转服已就绪${C_N}"
  line
  echo

  # 本机就装着萤讯的话，直接把配置写进去并重启，不用再手动抄一遍
  ENV_FILE="/etc/yingxun/yingxun.env"
  if [ -f "$ENV_FILE" ]; then
    sed -i '/^TURN_URL=/d;/^TURN_USER=/d;/^TURN_PASS=/d' "$ENV_FILE"
    {
      echo ""
      echo "TURN_URL=turn:$ip:$PORT?transport=udp,turn:$ip:$PORT?transport=tcp"
      echo "TURN_USER=$user"
      echo "TURN_PASS=$pass"
    } >> "$ENV_FILE"
    ok "已写入 $ENV_FILE"
    if systemctl restart yingxun 2>/dev/null; then
      ok "萤讯已重启，通话音量中转生效"
    else
      warn "萤讯没重启成功，手动执行：sudo systemctl restart yingxun"
    fi
    echo
    echo "  手机端不用做任何设置，重新打一通电话就会自动用上中转。"
    echo
    exit 0
  fi

  echo "  把下面三行加到家里那台服务器的配置文件末尾："
  echo -e "  ${C_D}/etc/yingxun/yingxun.env${C_N}"
  echo
  echo -e "  ${C_B}TURN_URL=turn:$ip:$PORT?transport=udp,turn:$ip:$PORT?transport=tcp${C_N}"
  echo -e "  ${C_B}TURN_USER=$user${C_N}"
  echo -e "  ${C_B}TURN_PASS=$pass${C_N}"
  echo
  echo "  然后在家里的服务器上执行："
  echo -e "  ${C_B}sudo systemctl restart yingxun${C_N}"
  echo
  warn "云厂商控制台的安全组还要单独放行，别忘了："
  echo "     TCP $PORT"
  echo "     UDP $PORT"
  echo "     UDP $MIN_PORT-$MAX_PORT"
  echo
  info "语音一路只占 30~40 kbps，一小时约 15MB，3M 带宽足够"
  echo
}

main "$@"