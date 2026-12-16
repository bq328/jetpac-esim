#!/usr/bin/env bash
# jetpac.sh v2.0 —— Jetpac eSIM 免流节点菜单式工具箱
#   VLESS-Reality (TCP 443) + Hysteria2 (UDP 443)，白名单 SNI，BBR/fq/MSS
# 用法: bash <(curl -Ls https://raw.githubusercontent.com/bq328/jetpac-esim/main/jp.sh)
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

BASE=/etc/sing-box
BIN=$BASE/sing-box
CONF=$BASE/config.json
STATE=$BASE/jetpac.env
UNIT=/etc/systemd/system/sing-box.service
SVC=sing-box
QRENC=""
PICKED=""

G=$'\e[1;32m'; Y=$'\e[1;33m'; R=$'\e[1;31m'; C=$'\e[1;36m'; P=$'\e[1;35m'; N=$'\e[0m'
say(){ printf '\n%s[*]%s %s\n' "$C" "$N" "$*"; }
ok(){ printf '%s[ok]%s %s\n' "$G" "$N" "$*"; }
warn(){ printf '%s[!]%s %s\n' "$Y" "$N" "$*"; }
err(){ printf '%s[x]%s %s\n' "$R" "$N" "$*"; }

[ "$(id -u)" = 0 ] || { echo "请用 root 运行"; exit 1; }
command -v systemctl >/dev/null 2>&1 || { echo "需要 systemd 的 Linux 系统（Debian/Ubuntu 等）"; exit 1; }

pause(){ read -rp $'\n按回车返回主菜单...' _ 2>/dev/null || true; }

# ============================================================
#  基础函数
# ============================================================
list_tcp_443(){ ss -lntp 2>/dev/null | grep -E 'LISTEN.*:443[[:space:]]' || true; }
list_udp_443(){ ss -lunp 2>/dev/null | grep -E ':443[[:space:]]' || true; }

stop_holders(){
  local proto=$1 lines names pids ans i
  if [ "$proto" = tcp ]; then lines=$(list_tcp_443); else lines=$(list_udp_443); fi
  [ -z "$lines" ] && return 0
  echo "  当前占用 443/$proto 的进程："
  printf '%s\n' "$lines" | sed 's/^/    /'
  names=$(printf '%s\n' "$lines" | grep -oE '"[^"]+"' | tr -d '"' | sort -u | tr '\n' ' ')
  warn "443/$proto 被占用：$names"
  read -rp "是否停止这些进程并继续？[Y/n]: " ans || true
  [ -z "$ans" ] && ans=Y
  case "$ans" in y|Y) ;; *) return 1;; esac
  for n in $names; do systemctl stop "$n" >/dev/null 2>&1 || true; done
  sleep 1
  if [ "$proto" = tcp ]; then lines=$(list_tcp_443); else lines=$(list_udp_443); fi
  for i in 1 2 3; do
    [ -z "$lines" ] && break
    pids=$(printf '%s\n' "$lines" | grep -oE 'pid=[0-9]+' | cut -d= -f2 | sort -u | tr '\n' ' ')
    [ -n "$pids" ] && kill $pids >/dev/null 2>&1 || true
    sleep 1
    if [ "$proto" = tcp ]; then lines=$(list_tcp_443); else lines=$(list_udp_443); fi
  done
  if [ -n "$lines" ]; then
    err "443/$proto 仍未释放，请手动处理："
    printf '%s\n' "$lines" | sed 's/^/    /'
    return 1
  fi
  ok "443/$proto 已释放"
  return 0
}

detect_arch(){
  case "$(uname -m)" in
    x86_64|amd64) ARCH=amd64; EOARCH=amd64;;
    aarch64|arm64) ARCH=arm64; EOARCH=arm64;;
    armv7l) ARCH=armv7; EOARCH=armv7;;
    armv6l) ARCH=armv6; EOARCH=armv7;;
    i386|i686) ARCH=386; EOARCH=386;;
    s390x) ARCH=s390x; EOARCH=s390x;;
    *) ARCH=amd64; EOARCH=amd64;;
  esac
}

ensure_bin(){
  mkdir -p "$BASE"
  if [ -x "$BIN" ] && "$BIN" version >/dev/null 2>&1; then return 0; fi
  if [ -x /usr/local/bin/sing-box ] && /usr/local/bin/sing-box version >/dev/null 2>&1; then
    cp /usr/local/bin/sing-box "$BIN"; chmod +x "$BIN"; return 0
  fi
  command -v curl >/dev/null 2>&1 || { err "缺少 curl"; return 1; }
  detect_arch
  say "下载 sing-box (linux-$ARCH) ..."
  local tmp=$BASE/.sb.download dir asset f
  rm -f "$tmp"
  if curl -fsSL --connect-timeout 10 --max-time 120 -o "$tmp" "https://$EOARCH.eooce.com/sb" 2>/dev/null; then
    chmod +x "$tmp"
    if "$tmp" version >/dev/null 2>&1; then mv -f "$tmp" "$BIN"; ok "sing-box 已就绪（eooce 镜像）"; return 0; fi
  fi
  rm -f "$tmp"
  say "镜像失败，改从 GitHub 官方下载 ..."
  asset=$(curl -fsSL --max-time 25 https://api.github.com/repos/SagerNet/sing-box/releases/latest 2>/dev/null | grep -oE 'https://[^"]*sing-box-[0-9.]+-linux-'"$ARCH"'\.tar\.gz' | head -1)
  [ -n "$asset" ] || { err "拿不到 sing-box 下载地址"; return 1; }
  dir=/tmp/sb_dl_$$
  mkdir -p "$dir"
  curl -fL --max-time 240 -o "$dir/sb.tgz" "$asset" || { rm -rf "$dir"; err "下载 sing-box 失败"; return 1; }
  tar -xzf "$dir/sb.tgz" -C "$dir" 2>/dev/null || { rm -rf "$dir"; err "解压 sing-box 失败"; return 1; }
  f=$(find "$dir" -type f -name sing-box | head -1)
  [ -n "$f" ] || { rm -rf "$dir"; err "找不到 sing-box 可执行文件"; return 1; }
  cp "$f" "$BIN"; chmod +x "$BIN"; rm -rf "$dir"
  "$BIN" version >/dev/null 2>&1 || { err "sing-box 无法执行"; return 1; }
  ok "sing-box 已就绪（GitHub 官方）"
  return 0
}

ensure_qrencode(){
  QRENC=""
  if [ -x "$BASE/qrencode" ]; then QRENC=$BASE/qrencode; return 0; fi
  if command -v qrencode >/dev/null 2>&1; then QRENC=qrencode; return 0; fi
  if curl -fsSL --connect-timeout 8 --max-time 40 -o "$BASE/qrencode" "https://$EOARCH.eooce.com/qrencode" 2>/dev/null; then
    chmod +x "$BASE/qrencode"
    if [ -s "$BASE/qrencode" ]; then QRENC=$BASE/qrencode; return 0; fi
  fi
  rm -f "$BASE/qrencode"
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq >/dev/null 2>&1 || true
    apt-get install -y -qq qrencode >/dev/null 2>&1 || true
    if command -v qrencode >/dev/null 2>&1; then QRENC=qrencode; return 0; fi
  fi
  return 0
}

get_ip(){
  local ip=""
  ip=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')
  [ -n "$ip" ] || ip=$(curl -4 -s --max-time 6 https://api.ipify.org 2>/dev/null || true)
  [ -n "$ip" ] || ip=$(curl -4 -s --max-time 6 https://ifconfig.me 2>/dev/null || true)
  echo "$ip"
}

check_dest(){
  local d=$1 out=""
  command -v openssl >/dev/null 2>&1 || return 0
  if command -v timeout >/dev/null 2>&1; then
    out=$(echo | timeout 8 openssl s_client -connect "$d:443" -servername "$d" -tls1_3 -alpn h2 2>/dev/null || true)
  else
    out=$(echo | openssl s_client -connect "$d:443" -servername "$d" -tls1_3 -alpn h2 2>/dev/null || true)
  fi
  if grep -q 'TLSv1.3' <<<"$out" && grep -q 'ALPN protocol: h2' <<<"$out"; then
    ok "$d 支持 TLS1.3 + h2"
  else
    warn "$d 从本机握手失败：Reality 会连不上（大陆VPS请选 3=grab.com）"
  fi
}

# ============================================================
#  配置/状态
# ============================================================
load_state(){
  [ -f "$STATE" ] || { err "尚未安装（找不到 $STATE），请先选 1 安装"; return 1; }
  . "$STATE"
  [ -n "${DOMAIN:-}" ] && [ -n "${UUID:-}" ] && [ -n "${PRIV:-}" ] || { err "状态文件损坏，请重新安装"; return 1; }
  return 0
}

save_state(){
  cat > "$STATE" <<EOF
DOMAIN="$DOMAIN"
UUID="$UUID"
PRIV="$PRIV"
PUB="$PUB"
SID="$SID"
FP="$FP"
EOF
chmod 600 "$STATE"
}

gen_cert(){
  local d=$1
  openssl ecparam -genkey -name prime256v1 -out "$BASE/private.key" 2>/dev/null || return 1
  openssl req -new -x509 -days 3650 -key "$BASE/private.key" -out "$BASE/cert.pem" -subj "/CN=$d" 2>/dev/null || return 1
  FP=$(openssl x509 -noout -fingerprint -sha256 -in "$BASE/cert.pem" | cut -d'=' -f2 | sed 's/:/%3A/g')
  [ -n "$FP" ]
}

write_config(){
cat > "$CONF" <<EOF
{
  "log": { "level": "warn", "timestamp": false },
  "inbounds": [
    {
      "type": "vless",
      "tag": "vless-reality",
      "listen": "::",
      "listen_port": 443,
      "users": [ { "uuid": "$UUID", "flow": "xtls-rprx-vision" } ],
      "tls": {
        "enabled": true,
        "server_name": "$DOMAIN",
        "reality": {
          "enabled": true,
          "handshake": { "server": "$DOMAIN", "server_port": 443 },
          "private_key": "$PRIV",
          "short_id": [ "$SID" ]
        }
      },
      "tcp_fast_open": true
    },
    {
      "type": "hysteria2",
      "tag": "hysteria2",
      "listen": "::",
      "listen_port": 443,
      "users": [ { "password": "$UUID" } ],
      "ignore_client_bandwidth": false,
      "masquerade": "https://$DOMAIN",
      "tls": {
        "enabled": true,
        "alpn": [ "h3" ],
        "min_version": "1.3",
        "max_version": "1.3",
        "certificate_path": "$BASE/cert.pem",
        "key_path": "$BASE/private.key"
      }
    }
  ],
  "outbounds": [
    { "type": "direct", "tag": "direct" }
  ]
}
EOF
chmod 600 "$CONF"
}

write_unit(){
cat > "$UNIT" <<'EOF'
[Unit]
Description=Jetpac sing-box service
After=network.target nss-lookup.target
Wants=network-online.target

[Service]
User=root
WorkingDirectory=/etc/sing-box
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
ExecStart=/etc/sing-box/sing-box run -c /etc/sing-box/config.json
Restart=on-failure
RestartSec=5
LimitNOFILE=infinity

[Install]
WantedBy=multi-user.target
EOF
}

tune_sysctl(){
  cat > /etc/sysctl.d/99-jetpac-speed.conf <<'EOS'
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
net.ipv4.tcp_fastopen=3
net.ipv4.tcp_slow_start_after_idle=0
net.ipv4.tcp_mtu_probing=1
net.core.rmem_max=67108864
net.core.wmem_max=67108864
net.core.rmem_default=1048576
net.core.wmem_default=1048576
net.ipv4.tcp_rmem=4096 87380 67108864
net.ipv4.tcp_wmem=4096 65536 67108864
net.ipv4.udp_rmem_min=65536
net.ipv4.udp_wmem_min=65536
EOS
  sysctl --system >/dev/null 2>&1 || true
  if command -v iptables >/dev/null 2>&1; then
    iptables -t mangle -C OUTPUT -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1360 2>/dev/null || \
      iptables -t mangle -A OUTPUT -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1360 2>/dev/null || true
  fi
}

open_firewall(){
  if command -v ufw >/dev/null 2>&1; then
    ufw allow 443/tcp >/dev/null 2>&1 || true
    ufw allow 443/udp >/dev/null 2>&1 || true
  fi
  if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    firewall-cmd --permanent --add-port=443/tcp >/dev/null 2>&1 || true
    firewall-cmd --permanent --add-port=443/udp >/dev/null 2>&1 || true
    firewall-cmd --reload >/dev/null 2>&1 || true
  fi
  if command -v iptables >/dev/null 2>&1; then
    iptables -C INPUT -p tcp --dport 443 -j ACCEPT 2>/dev/null || iptables -I INPUT 4 -p tcp --dport 443 -j ACCEPT 2>/dev/null || true
    iptables -C INPUT -p udp --dport 443 -j ACCEPT 2>/dev/null || iptables -I INPUT 4 -p udp --dport 443 -j ACCEPT 2>/dev/null || true
  fi
  if command -v ip6tables >/dev/null 2>&1; then
    ip6tables -C INPUT -p tcp --dport 443 -j ACCEPT 2>/dev/null || ip6tables -I INPUT 4 -p tcp --dport 443 -j ACCEPT 2>/dev/null || true
    ip6tables -C INPUT -p udp --dport 443 -j ACCEPT 2>/dev/null || ip6tables -I INPUT 4 -p udp --dport 443 -j ACCEPT 2>/dev/null || true
  fi
}

pick_domain(){
  local sel
  echo "请选择免流域名:" >&2
  echo "  1) maps.google.com      (默认; 海外VPS首选)" >&2
  echo "  2) api.whatsapp.com" >&2
  echo "  3) grab.com             (VPS在中国大陆选这个)" >&2
  echo "  4) wa.me" >&2
  read -rp "输入 1-4 后回车 [默认1]: " sel || true
  [ -z "$sel" ] && sel=1
  case "$sel" in
    1|maps.google.com) PICKED=maps.google.com;;
    2|api.whatsapp.com) PICKED=api.whatsapp.com;;
    3|grab.com) PICKED=grab.com;;
    4|wa.me) PICKED=wa.me;;
    *) err "无效选择: $sel（请输入 1-4）"; return 1;;
  esac
  return 0
}

make_links(){
  local ip
  ip=$(get_ip)
  [ -n "$ip" ] || { err "获取公网 IP 失败"; return 1; }
  VLESS="vless://$UUID@$ip:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$DOMAIN&fp=firefox&pbk=$PUB&sid=$SID&type=tcp&headerType=none#Jetpac-$DOMAIN"
  HY2="hysteria2://$UUID@$ip:443/?sni=$DOMAIN&insecure=1&pinSHA256=$FP&alpn=h3&obfs=none#Jetpac-hy2-$DOMAIN"
  return 0
}

print_qr(){
  [ -n "$QRENC" ] || return 0
  "$QRENC" -t ANSIUTF8 "$1" 2>/dev/null || "$QRENC" "$1" 2>/dev/null || true
}

print_links(){
  make_links || return 1
  echo
  echo "=================================================================="
  echo " 节点 1: VLESS-Reality+Vision (TCP 443)   免流首选"
  echo "$VLESS"
  echo
  print_qr "$VLESS"
  echo "------------------------------------------------------------------"
  echo " 节点 2: Hysteria2 (UDP 443)  提速用（UDP 被封则用它不通）"
  echo "$HY2"
  echo
  print_qr "$HY2"
  echo "=================================================================="
  echo "客户端: 关 mux、开 sniffing；Hysteria2 填上下行带宽(如 50 Mbps)"
}

# ============================================================
#  动作
# ============================================================
install_flow(){
  say "安装 Jetpac eSIM 免流节点"
  pick_domain || return 1
  local domain=$PICKED
  say "已选免流域名: $domain"
  check_dest "$domain"

  # 释放 443（TCP/UDP）—— 先停掉旧 sing-box/argo/nginx
  say "检查 443 端口 ..."
  systemctl stop "$SVC" >/dev/null 2>&1 || true
  systemctl stop argo >/dev/null 2>&1 || true
  systemctl disable argo >/dev/null 2>&1 || true
  pkill -x sing-box >/dev/null 2>&1 || true
  if [ -f /etc/nginx/conf.d/sing-box.conf ]; then
    systemctl stop nginx >/dev/null 2>&1 || true
    systemctl disable nginx >/dev/null 2>&1 || true
    local oldport
    oldport=$(grep -E 'listen [0-9]+;' /etc/nginx/conf.d/sing-box.conf 2>/dev/null | awk '{print $2}' | tr -d ';' | head -1)
    if [ -n "$oldport" ] && command -v ufw >/dev/null 2>&1; then
      ufw delete allow "$oldport/tcp" >/dev/null 2>&1 || true
    fi
    ok "已停用旧 eooce 的 nginx 订阅服务（不再需要，节点只走 443）"
  fi
  sleep 1
  stop_holders tcp || return 1
  stop_holders udp || return 1

  detect_arch
  ensure_bin || return 1
  ensure_qrencode

  say "生成密钥和证书 ..."
  UUID=$("$BIN" generate uuid | tr -d '\r\n')
  local keys
  keys=$("$BIN" generate reality-keypair)
  PRIV=$(printf '%s\n' "$keys" | awk -F': *' '/[Pp]rivate/{print $2; exit}' | tr -d ' \r')
  PUB=$(printf '%s\n' "$keys" | awk -F': *' '/([Pp]ublic|[Pp]assword)/{print $2; exit}' | tr -d ' \r')
  SID=$(openssl rand -hex 4)
  [ -n "$UUID" ] && [ -n "$PRIV" ] && [ -n "$PUB" ] || { err "生成密钥失败"; return 1; }
  DOMAIN=$domain
  gen_cert "$DOMAIN" || { err "生成证书失败"; return 1; }
  save_state

  write_config
  write_unit
  "$BIN" check -c "$CONF" || { err "sing-box 配置检查失败"; return 1; }

  systemctl daemon-reload
  systemctl enable "$SVC" >/dev/null 2>&1 || true
  systemctl restart "$SVC" || true
  sleep 2
  if ! systemctl is-active --quiet "$SVC"; then
    err "sing-box 启动失败，最近日志："
    journalctl -u "$SVC" -n 30 --no-pager
    return 1
  fi
  ok "sing-box 已启动"

  tune_sysctl
  open_firewall
  ok "443/tcp + 443/udp 已放行，BBR + MSS 已配置"
  ok "安装完成！"
  print_links
}

switch_flow(){
  load_state || return 1
  say "切换免流域名（当前: $DOMAIN）"
  pick_domain || return 1
  DOMAIN=$PICKED
  check_dest "$DOMAIN"
  gen_cert "$DOMAIN" || { err "生成证书失败"; return 1; }
  save_state
  write_config
  "$BIN" check -c "$CONF" || { err "配置检查失败"; return 1; }
  systemctl restart "$SVC" || true
  sleep 2
  systemctl is-active --quiet "$SVC" || { err "重启失败"; journalctl -u "$SVC" -n 20 --no-pager; return 1; }
  ok "已切换免流域名: $DOMAIN"
  print_links
}

show_flow(){
  load_state || return 1
  ensure_qrencode
  print_links
}

status_flow(){
  echo "服务状态: $(systemctl is-active "$SVC" 2>/dev/null || echo 未安装)"
  echo "二进制  : $BIN $([ -x "$BIN" ] && "$BIN" version | head -1)"
  if load_state >/dev/null 2>&1; then echo "当前域名: $DOMAIN"; else echo "当前域名: 未安装"; fi
  echo "拥塞控制: $(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)  qdisc: $(sysctl -n net.core.default_qdisc 2>/dev/null)"
  echo "443/tcp 监听:"; ss -lntp 2>/dev/null | grep -E ':443[[:space:]]' || echo "  (无)"
  echo "443/udp 监听:"; ss -lunp 2>/dev/null | grep -E ':443[[:space:]]' || echo "  (无)"
  echo "sing-box 进程:"; pgrep -a -x sing-box || echo "  (无)"
}

uninstall_flow(){
  read -rp "确定卸载 Jetpac 节点（停止 sing-box 并删除 /etc/sing-box）？[y/N]: " ans || true
  case "$ans" in y|Y) ;; *) echo "已取消"; return 0;; esac
  systemctl stop "$SVC" >/dev/null 2>&1 || true
  systemctl disable "$SVC" >/dev/null 2>&1 || true
  pkill -x sing-box >/dev/null 2>&1 || true
  rm -f "$UNIT"
  systemctl daemon-reload
  rm -rf "$BASE"
  ok "已卸载（443 端口已释放）"
}

# ============================================================
#  主菜单
# ============================================================
main_menu(){
  local st dom choice
  while true; do
    clear
    st=$(systemctl is-active "$SVC" 2>/dev/null || true)
    dom=$( ( . "$STATE" 2>/dev/null; printf '%s' "${DOMAIN:-}" ) 2>/dev/null )
    echo "=================================================="
    echo "  Jetpac eSIM 免流节点工具箱  (sing-box)  v2.0"
    echo "  白名单: WhatsApp / Google Maps / Grab / wa.me"
    echo "=================================================="
    echo "  服务状态: ${st:-未安装}    免流域名: ${dom:-未设置}"
    echo "  （节点端口只有 443：VLESS-Reality TCP / Hysteria2 UDP）"
    echo "--------------------------------------------------"
    echo "  1) 安装 / 重装 Jetpac 免流节点"
    echo "  2) 卸载节点"
    echo "  3) 查看节点链接 / 二维码"
    echo "  4) 切换免流域名"
    echo "  5) 运行状态 / 端口检测"
    echo "  0) 退出"
    echo "--------------------------------------------------"
    read -rp "请输入选择: " choice || break
    echo
    case "$choice" in
      1) install_flow; pause;;
      2) uninstall_flow; pause;;
      3) show_flow; pause;;
      4) switch_flow; pause;;
      5) status_flow; pause;;
      0) exit 0;;
      *) err "无效选择: $choice"; sleep 1;;
    esac
  done
}

main_menu
