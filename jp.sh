#!/usr/bin/env bash
# jetpac.sh v3.0 —— Jetpac eSIM 免流节点工具箱（多节点 / 自定义分流域名 / 自定义端口 / 健康自检 / 二维码）
# 协议: VLESS-Reality+Vision(TCP) + Hysteria2(UDP)，每节点默认使用同一端口（默认 443）
# 用法: bash <(curl -Ls https://raw.githubusercontent.com/bq328/jetpac-esim/main/jp.sh)
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

BASE=/etc/sing-box
BIN=$BASE/sing-box
CONF=$BASE/config.json
NODES=$BASE/jetpac.nodes
CERTDIR=$BASE/certs
UNIT=/etc/systemd/system/sing-box.service
SVC=sing-box
QRENC=""
PICKED=""
VLESS=""
HY2=""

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
port_lines(){ ss -l$1p 2>/dev/null | grep -E ":$2[[:space:]]" || true; }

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
  if [ -n "${EOARCH:-}" ] && curl -fsSL --connect-timeout 8 --max-time 40 -o "$BASE/qrencode" "https://$EOARCH.eooce.com/qrencode" 2>/dev/null; then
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

rand_port(){
  local lo=$1 hi=$2 n
  if command -v shuf >/dev/null 2>&1; then
    shuf -i "$lo-$hi" -n 1
  else
    n=$(od -An -N2 -tu2 /dev/urandom 2>/dev/null | tr -d " \n")
    [ -n "$n" ] || n=$$RANDOM
    echo $(( lo + n % (hi - lo + 1) ))
  fi
}

valid_domain(){
  printf '%s' "$1" | grep -Eq '^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,}$'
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
    return 0
  else
    warn "$d 从本机握手失败（Reality dest 需 TLS1.3+h2）"
    return 1
  fi
}

# ============================================================
#  节点存储（每行: NAME|DOMAIN|PORT|UUID|PRIV|PUB|SID|FP）
# ============================================================
node_count(){ if [ -f "$NODES" ]; then grep -c '^[^#]' "$NODES" 2>/dev/null; else echo 0; fi; }

node_get(){
  local name=$1 field=$2
  awk -F'|' -v n="$name" -v f="$field" '$1==n{print $f; exit}' "$NODES" 2>/dev/null
}

node_port_used(){
  local port=$1 skip=${2:-}
  [ -f "$NODES" ] || return 1
  awk -F'|' -v p="$port" -v sk="$skip" '$1!="" && $1!~/^#/ && $3==p && $1!=sk {found=1} END{exit !found}' "$NODES"
}

node_domain_used(){
  local d=$1 skip=${2:-}
  [ -f "$NODES" ] || return 1
  awk -F'|' -v d="$d" -v sk="$skip" '$1!="" && $1!~/^#/ && $2==d && $1!=sk {found=1} END{exit !found}' "$NODES"
}

next_free_port(){
  local d=${1:-443} n i p cand
  n=$(node_count); [ -z "$n" ] && n=0
  if [ "$n" = 0 ]; then echo "$d"; return 0; fi
  for p in 443 8443 9443 2053 2083 2087 2096 10443 18443 20443 30443 40443 50443; do
    if ! node_port_used "$p" && [ -z "$(port_lines t "$p")" ] && [ -z "$(port_lines u "$p")" ]; then echo "$p"; return 0; fi
  done
  for i in 1 2 3 4 5 6 7 8 9 10; do
    cand=$(rand_port 20000 60000)
    if ! node_port_used "$cand" && [ -z "$(port_lines t "$cand")" ] && [ -z "$(port_lines u "$cand")" ]; then echo "$cand"; return 0; fi
  done
  echo 8443
}

next_node_name(){
  local i=1
  while [ -n "$(node_get "node$i" 1)" ]; do i=$((i+1)); done
  echo "node$i"
}

# ============================================================
#  配置生成 / 系统集成
# ============================================================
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
RestartSec=3
LimitNOFILE=infinity

[Install]
WantedBy=multi-user.target
EOF
}

build_config(){
  mkdir -p "$CERTDIR"
  local first=1 name domain port uuid priv pub sid fp
  {
    echo '{'
    echo '  "log": { "level": "warn", "timestamp": false },'
    echo '  "inbounds": ['
    if [ -f "$NODES" ]; then
      while IFS='|' read -r name domain port uuid priv pub sid fp; do
        case "$name" in ''|\#*) continue;; esac
        if [ "$first" = 0 ]; then echo ','; fi
        first=0
        cat <<EOF
    {
      "type": "vless",
      "tag": "vl-$name",
      "listen": "::",
      "listen_port": $port,
      "users": [ { "uuid": "$uuid", "flow": "xtls-rprx-vision" } ],
      "tls": {
        "enabled": true,
        "server_name": "$domain",
        "reality": {
          "enabled": true,
          "handshake": { "server": "$domain", "server_port": 443 },
          "private_key": "$priv",
          "short_id": [ "$sid" ]
        }
      },
      "tcp_fast_open": true
    },
    {
      "type": "hysteria2",
      "tag": "hy2-$name",
      "listen": "::",
      "listen_port": $port,
      "users": [ { "password": "$uuid" } ],
      "ignore_client_bandwidth": false,
      "masquerade": "https://$domain",
      "tls": {
        "enabled": true,
        "alpn": [ "h3" ],
        "min_version": "1.3",
        "max_version": "1.3",
        "certificate_path": "$CERTDIR/$name.pem",
        "key_path": "$CERTDIR/$name.key"
      }
    }
EOF
      done < "$NODES"
    fi
    echo
    echo '  ],'
    echo '  "outbounds": [ { "type": "direct", "tag": "direct" } ]'
    echo '}'
  } > "$CONF.tmp"
  mv "$CONF.tmp" "$CONF"
  chmod 600 "$CONF"
}

gen_cert_for(){
  local name=$1 domain=$2
  mkdir -p "$CERTDIR"
  openssl ecparam -genkey -name prime256v1 -out "$CERTDIR/$name.key" 2>/dev/null || return 1
  openssl req -new -x509 -days 3650 -key "$CERTDIR/$name.key" -out "$CERTDIR/$name.pem" -subj "/CN=$domain" 2>/dev/null || return 1
  FP=$(openssl x509 -noout -fingerprint -sha256 -in "$CERTDIR/$name.pem" | cut -d'=' -f2 | sed 's/:/%3A/g')
  [ -n "$FP" ]
}

open_port_fw(){
  local port=$1
  if command -v ufw >/dev/null 2>&1; then
    ufw allow "$port/tcp" >/dev/null 2>&1 || true
    ufw allow "$port/udp" >/dev/null 2>&1 || true
  fi
  if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    firewall-cmd --permanent --add-port="$port/tcp" >/dev/null 2>&1 || true
    firewall-cmd --permanent --add-port="$port/udp" >/dev/null 2>&1 || true
    firewall-cmd --reload >/dev/null 2>&1 || true
  fi
  if command -v iptables >/dev/null 2>&1; then
    iptables -C INPUT -p tcp --dport "$port" -j ACCEPT 2>/dev/null || iptables -I INPUT 4 -p tcp --dport "$port" -j ACCEPT 2>/dev/null || true
    iptables -C INPUT -p udp --dport "$port" -j ACCEPT 2>/dev/null || iptables -I INPUT 4 -p udp --dport "$port" -j ACCEPT 2>/dev/null || true
  fi
  if command -v ip6tables >/dev/null 2>&1; then
    ip6tables -C INPUT -p tcp --dport "$port" -j ACCEPT 2>/dev/null || ip6tables -I INPUT 4 -p tcp --dport "$port" -j ACCEPT 2>/dev/null || true
    ip6tables -C INPUT -p udp --dport "$port" -j ACCEPT 2>/dev/null || ip6tables -I INPUT 4 -p udp --dport "$port" -j ACCEPT 2>/dev/null || true
  fi
}

close_port_fw(){
  local port=$1
  if command -v ufw >/dev/null 2>&1; then
    ufw delete allow "$port/tcp" >/dev/null 2>&1 || true
    ufw delete allow "$port/udp" >/dev/null 2>&1 || true
  fi
  if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    firewall-cmd --permanent --remove-port="$port/tcp" >/dev/null 2>&1 || true
    firewall-cmd --permanent --remove-port="$port/udp" >/dev/null 2>&1 || true
    firewall-cmd --reload >/dev/null 2>&1 || true
  fi
  if command -v iptables >/dev/null 2>&1; then
    iptables -D INPUT -p tcp --dport "$port" -j ACCEPT 2>/dev/null || true
    iptables -D INPUT -p udp --dport "$port" -j ACCEPT 2>/dev/null || true
  fi
  if command -v ip6tables >/dev/null 2>&1; then
    ip6tables -D INPUT -p tcp --dport "$port" -j ACCEPT 2>/dev/null || true
    ip6tables -D INPUT -p udp --dport "$port" -j ACCEPT 2>/dev/null || true
  fi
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

# ============================================================
#  链接 / 二维码
# ============================================================
make_links_for(){
  local name=$1 domain=$2 port=$3 uuid=$4 pub=$5 sid=$6 fp=$7 ip=$8
  VLESS="vless://$uuid@$ip:$port?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$domain&fp=firefox&pbk=$pub&sid=$sid&type=tcp&headerType=none#Jetpac-$name-$domain"
  HY2="hysteria2://$uuid@$ip:$port/?sni=$domain&insecure=1&pinSHA256=$fp&alpn=h3&obfs=none#Jetpac-hy2-$name-$domain"
}

print_qr(){
  [ -n "$QRENC" ] || return 0
  "$QRENC" -t ANSIUTF8 "$1" 2>/dev/null || "$QRENC" "$1" 2>/dev/null || true
}

print_node(){
  local name=$1 ip=$2
  local domain port uuid pub sid fp
  domain=$(node_get "$name" 2); port=$(node_get "$name" 3); uuid=$(node_get "$name" 4)
  pub=$(node_get "$name" 6); sid=$(node_get "$name" 7); fp=$(node_get "$name" 8)
  [ -n "$domain" ] || { err "找不到节点 $name"; return 1; }
  make_links_for "$name" "$domain" "$port" "$uuid" "$pub" "$sid" "$fp" "$ip"
  echo
  echo "=================================================================="
  echo " 节点 [$name]  域名=$domain  端口=$port"
  echo " VLESS-Reality+Vision (TCP $port)  免流首选"
  echo "$VLESS"
  echo
  print_qr "$VLESS"
  echo "------------------------------------------------------------------"
  echo " Hysteria2 (UDP $port)  提速用（客户端上下行带宽填 40-50 Mbps）"
  echo "$HY2"
  echo
  print_qr "$HY2"
  echo "=================================================================="
}

# ============================================================
#  选域名 / 选端口
# ============================================================
pick_domain(){
  local sel d
  echo "请选择分流域名 (SNI / Reality dest):" >&2
  echo "  1) maps.google.com      (默认; 海外VPS首选)" >&2
  echo "  2) api.whatsapp.com" >&2
  echo "  3) grab.com             (VPS在中国大陆选这个)" >&2
  echo "  4) wa.me" >&2
  echo "  5) 自定义域名           (如 custom.example.com)" >&2
  read -rp "输入 1-5 后回车 [默认1]: " sel || true
  [ -z "$sel" ] && sel=1
  case "$sel" in
    1|maps.google.com) PICKED=maps.google.com;;
    2|api.whatsapp.com) PICKED=api.whatsapp.com;;
    3|grab.com) PICKED=grab.com;;
    4|wa.me) PICKED=wa.me;;
    5)
      read -rp "请输入自定义域名: " d || true
      d=$(printf '%s' "$d" | tr -d ' \r\n' | tr 'A-Z' 'a-z')
      if ! valid_domain "$d"; then err "域名格式不合法: $d"; return 1; fi
      PICKED=$d;;
    *)
      if valid_domain "$sel"; then
        PICKED=$(printf '%s' "$sel" | tr 'A-Z' 'a-z')
      else
        err "无效选择或域名格式不合法: $sel"; return 1
      fi;;
  esac
  return 0
}

ask_port(){
  local skip=${1:-} def input
  def=$(next_free_port 443)
  echo "已用端口: $(awk -F'|' 'NF>=3 && $1!~/^#/{printf "%s(%s) ",$1,$3}' "$NODES" 2>/dev/null)" >&2
  echo "提示: 连接 eSIM 免流只有 443 能通；其它端口仅供 Wi-Fi/普通网络使用" >&2
  read -rp "请输入本节点监听端口 [默认 $def]: " input || true
  [ -z "$input" ] && input=$def
  if ! printf '%s' "$input" | grep -Eq '^[0-9]+$' || [ "$input" -lt 1 ] || [ "$input" -gt 65535 ]; then
    err "端口不合法: $input（1-65535）"; return 1
  fi
  if node_port_used "$input" "$skip"; then
    err "端口 $input 已被其它节点使用，请换一个"; return 1
  fi
  local t u
  t=$(port_lines t "$input"); u=$(port_lines u "$input")
  if [ -n "$t" ] || [ -n "$u" ]; then
    warn "端口 $input 上系统已有监听:"
    [ -n "$t" ] && printf '%s\n' "$t" | sed 's/^/    TCP /'
    [ -n "$u" ] && printf '%s\n' "$u" | sed 's/^/    UDP /'
    echo "    （下一步会询问是否停止这些占用进程）"
  fi
  PICKED_PORT=$input
  return 0
}

release_port(){
  local port=$1 lines names pids ans i
  if [ -z "$(port_lines t "$port")" ] && [ -z "$(port_lines u "$port")" ]; then return 0; fi
  echo "端口 $port 当前被以下监听占用:"
  port_lines t "$port" | sed 's/^/    TCP /'
  port_lines u "$port" | sed 's/^/    UDP /'
  names=$( { port_lines t "$port"; port_lines u "$port"; } | grep -oE '"[^"]+"' | tr -d '"' | sort -u | tr '\n' ' ' )
  read -rp "是否停止这些进程并释放端口 $port？[Y/n]: " ans || true
  [ -z "$ans" ] && ans=Y
  case "$ans" in y|Y) ;; *) return 1;; esac
  for n in $names; do systemctl stop "$n" >/dev/null 2>&1 || true; done
  sleep 1
  for i in 1 2 3; do
    if [ -z "$(port_lines t "$port")" ] && [ -z "$(port_lines u "$port")" ]; then break; fi
    pids=$( { port_lines t "$port"; port_lines u "$port"; } | grep -oE 'pid=[0-9]+' | cut -d= -f2 | sort -u | tr '\n' ' ' )
    [ -n "$pids" ] && kill $pids >/dev/null 2>&1 || true
    sleep 1
  done
  if [ -n "$(port_lines t "$port")" ] || [ -n "$(port_lines u "$port")" ]; then
    err "端口 $port 仍被占用:"
    port_lines t "$port" | sed 's/^/    TCP /'
    port_lines u "$port" | sed 's/^/    UDP /'
    return 1
  fi
  ok "端口 $port 已释放"
  return 0
}

get_ip_cached(){
  if [ -n "${SERVER_IP:-}" ]; then echo "$SERVER_IP"; return; fi
  SERVER_IP=$(get_ip); echo "$SERVER_IP"
}

# ============================================================
#  健康自检
# ============================================================
health_one(){
  local name=$1 ip=$2
  local domain port uuid priv pub sid fp tcp_ok udp_ok hs_ok tmp hcode lv lh VPID HPID e2e_v e2e_h verdict hout
  domain=$(node_get "$name" 2); port=$(node_get "$name" 3); uuid=$(node_get "$name" 4)
  priv=$(node_get "$name" 5); pub=$(node_get "$name" 6); sid=$(node_get "$name" 7); fp=$(node_get "$name" 8)
  echo
  echo "---------- [$name] $domain : $port ----------"
  if [ -f "$CONF" ] && "$BIN" check -c "$CONF" >/dev/null 2>&1; then ok "配置语法: OK"; else err "配置语法: 失败"; fi
  if systemctl is-active --quiet "$SVC" 2>/dev/null; then ok "sing-box 服务: active"; else err "sing-box 服务: 未运行"; fi

  tcp_ok=0; udp_ok=0; hs_ok=0; e2e_v=0; e2e_h=0
  if port_lines t "$port" | grep -q .; then tcp_ok=1; ok "TCP $port 监听: OK"; else err "TCP $port 监听: 无"; fi
  if port_lines u "$port" | grep -q .; then udp_ok=1; ok "UDP $port 监听: OK"; else err "UDP $port 监听: 无"; fi

  if command -v openssl >/dev/null 2>&1 && [ "$tcp_ok" = 1 ]; then
    if command -v timeout >/dev/null 2>&1; then
      hout=$(echo | timeout 6 openssl s_client -connect "127.0.0.1:$port" -servername "$domain" -tls1_3 -alpn h2 2>/dev/null || true)
    else
      hout=$(echo | openssl s_client -connect "127.0.0.1:$port" -servername "$domain" -tls1_3 -alpn h2 2>/dev/null || true)
    fi
    if grep -q 'TLSv1.3' <<<"$hout"; then hs_ok=1; ok "Reality 本地握手: TLSv1.3 OK"; else err "Reality 本地握手: 失败"; fi
  fi

  if [ -x "$BIN" ] && command -v curl >/dev/null 2>&1; then
    tmp=$(mktemp -d)
    lv=$(rand_port 30000 45000); lh=$((lv+1)); [ "$lh" -gt 46000 ] && lh=$((lv-1))
    cat > "$tmp/cv.json" <<EOF
{"log":{"level":"error"},"inbounds":[{"type":"mixed","listen":"127.0.0.1","listen_port":$lv}],"outbounds":[{"type":"vless","server":"127.0.0.1","server_port":$port,"uuid":"$uuid","flow":"xtls-rprx-vision","tls":{"enabled":true,"server_name":"$domain","utls":{"enabled":true,"fingerprint":"firefox"},"reality":{"enabled":true,"public_key":"$pub","short_id":"$sid"}}}]}
EOF
    "$BIN" run -c "$tmp/cv.json" >"$tmp/cv.log" 2>&1 &
    VPID=$!
    sleep 1
    hcode=$(curl -s --max-time 12 --socks5-hostname "127.0.0.1:$lv" -o /dev/null -w '%{http_code}' https://api.ipify.org 2>/dev/null || true)
    kill "$VPID" >/dev/null 2>&1 || true
    if [ "$hcode" = 200 ]; then e2e_v=1; ok "VLESS-Reality 端到端: OK (HTTP 200)"; else err "VLESS-Reality 端到端: 失败 (http=$hcode；可能VPS出网受限或Reality握手异常)"; fi

    if [ "$udp_ok" = 1 ]; then
      cat > "$tmp/ch.json" <<EOF
{"log":{"level":"error"},"inbounds":[{"type":"mixed","listen":"127.0.0.1","listen_port":$lh}],"outbounds":[{"type":"hysteria2","server":"127.0.0.1","server_port":$port,"password":"$uuid","tls":{"enabled":true,"server_name":"$domain","insecure":true,"alpn":["h3"]}}]}
EOF
      "$BIN" run -c "$tmp/ch.json" >"$tmp/ch.log" 2>&1 &
      HPID=$!
      sleep 1
      hcode=$(curl -s --max-time 12 --socks5-hostname "127.0.0.1:$lh" -o /dev/null -w '%{http_code}' https://api.ipify.org 2>/dev/null || true)
      kill "$HPID" >/dev/null 2>&1 || true
      if [ "$hcode" = 200 ]; then e2e_h=1; ok "Hysteria2 端到端: OK (HTTP 200)"; else err "Hysteria2 端到端: 失败 (http=$hcode)"; fi
    else
      err "Hysteria2 端到端: 跳过（UDP 未监听）"
    fi
    rm -rf "$tmp"
  else
    warn "缺少 curl 或 sing-box，跳过端到端测试"
  fi

  verdict="异常"
  if systemctl is-active --quiet "$SVC" 2>/dev/null && [ "$tcp_ok" = 1 ] && [ "$udp_ok" = 1 ] && [ "$hs_ok" = 1 ] && [ "$e2e_v" = 1 ]; then
    if [ "$e2e_h" = 1 ]; then verdict="健康 (两协议端到端均通过)"; else verdict="基本健康 (VLESS通；Hysteria2端到端失败)"; fi
  fi
  echo "==> 节点 [$name] 结论: $verdict"
}

health_all(){
  ensure_bin || return 1
  local n; n=$(node_count)
  if [ "$n" = 0 ]; then err "还没有节点，请先选 1 新建节点"; return 0; fi
  local ip; ip=$(get_ip_cached)
  say "健康自检（节点数: $n）"
  local name
  while IFS='|' read -r name _rest; do
    [ -z "$name" ] && continue
    case "$name" in \#*) continue;; esac
    health_one "$name" "$ip"
  done < "$NODES"
}

# ============================================================
#  动作：新建节点 / 安装基础环境
# ============================================================
install_node_flow(){
  say "安装 sing-box 基础环境并新建节点"
  ensure_bin || return 1
  detect_arch
  ensure_qrencode

  if [ ! -f "$CONF" ] || [ "$(node_count)" = 0 ]; then
    say "首次安装：检查 443 占用 ..."
    systemctl stop "$SVC" >/dev/null 2>&1 || true
    systemctl stop argo >/dev/null 2>&1 || true
    systemctl disable argo >/dev/null 2>&1 || true
    pkill -x sing-box >/dev/null 2>&1 || true
    if [ -f /etc/nginx/conf.d/sing-box.conf ]; then
      systemctl stop nginx >/dev/null 2>&1 || true
      systemctl disable nginx >/dev/null 2>&1 || true
      ok "已停用旧 eooce 的 nginx 订阅服务"
    fi
    sleep 1
  fi

  pick_domain || return 1
  local domain=$PICKED
  say "已选分流域名: $domain"
  ask_port || return 1
  local port=$PICKED_PORT
  say "已选端口: $port"

  release_port "$port" || return 1

  local name; name=$(next_node_name)
  local uuid keys priv pub sid fp
  uuid=$("$BIN" generate uuid | tr -d '\r\n')
  keys=$("$BIN" generate reality-keypair)
  priv=$(printf '%s\n' "$keys" | awk -F': *' '/[Pp]rivate/{print $2; exit}' | tr -d ' \r')
  pub=$(printf '%s\n' "$keys" | awk -F': *' '/([Pp]ublic|[Pp]assword)/{print $2; exit}' | tr -d ' \r')
  sid=$(openssl rand -hex 4)
  [ -n "$uuid" ] && [ -n "$priv" ] && [ -n "$pub" ] || { err "生成密钥失败"; return 1; }
  gen_cert_for "$name" "$domain" || { err "生成证书失败"; return 1; }
  mkdir -p "$BASE"
  printf '%s|%s|%s|%s|%s|%s|%s|%s\n' "$name" "$domain" "$port" "$uuid" "$priv" "$pub" "$sid" "$FP" >> "$NODES"
  chmod 600 "$NODES"

  build_config
  "$BIN" check -c "$CONF" || { err "sing-box 配置检查失败"; return 1; }
  write_unit
  systemctl daemon-reload
  systemctl enable "$SVC" >/dev/null 2>&1 || true
  systemctl restart "$SVC" || true
  sleep 2
  if ! systemctl is-active --quiet "$SVC"; then
    err "sing-box 启动失败，最近日志："
    journalctl -u "$SVC" -n 30 --no-pager
    return 1
  fi
  tune_sysctl
  open_port_fw "$port"
  ok "节点 [$name] 已创建，端口 $port 已放行（TCP+UDP），BBR+MSS 已配置"
  local ip; ip=$(get_ip_cached)
  print_node "$name" "$ip"
  echo
  say "自动健康自检:"
  health_one "$name" "$ip"
}

# ============================================================
#  动作：查看、自检、编辑、删除
# ============================================================
show_nodes_flow(){
  local n; n=$(node_count)
  if [ "$n" = 0 ]; then err "还没有节点，请先选 1 新建节点"; return 0; fi
  local ip; ip=$(get_ip_cached)
  local name
  while IFS='|' read -r name _rest; do
    [ -z "$name" ] && continue
    case "$name" in \#*) continue;; esac
    print_node "$name" "$ip"
  done < "$NODES"
}

pick_node(){
  local n; n=$(node_count)
  [ "$n" = 0 ] && { err "还没有节点"; return 1; }
  echo "现有节点:" >&2
  awk -F'|' '$1!~/^#/ && NF>=8 {printf "  %d) %s  域名=%s  端口=%s\n", NR, $1, $2, $3}' "$NODES" >&2
  local num name
  read -rp "输入节点编号或名称: " num || true
  if printf '%s' "$num" | grep -Eq '^[0-9]+$'; then
    name=$(awk -F'|' -v n="$num" 'NR==n && $1!~/^#/{print $1}' "$NODES")
  else
    name=$num
  fi
  if [ -z "$name" ] || [ -z "$(node_get "$name" 1)" ]; then err "找不到节点: $num"; return 1; fi
  echo "$name"
}

edit_node_flow(){
  local n; n=$(node_count)
  if [ "$n" = 0 ]; then err "还没有节点"; return 0; fi
  local name; name=$(pick_node) || return 0
  local olddomain oldport orig_port fpnew
  olddomain=$(node_get "$name" 2); oldport=$(node_get "$name" 3); orig_port=$oldport
  say "编辑节点 [$name]  当前域名=$olddomain 端口=$oldport"
  echo "直接回车 = 保留原值"
  local d p
  read -rp "新的分流域名（回车保留 $olddomain）: " d || true
  d=$(printf '%s' "$d" | tr -d ' \r\n' | tr 'A-Z' 'a-z')
  if [ -n "$d" ]; then
    if ! valid_domain "$d"; then err "域名格式不合法"; return 1; fi
    if [ "$d" != "$olddomain" ] && node_domain_used "$d" "$name"; then err "域名 $d 已被其它节点使用"; return 1; fi
    olddomain=$d
  fi
  read -rp "新的端口（回车保留 $oldport）: " p || true
  if [ -n "$p" ]; then
    if ! printf '%s' "$p" | grep -Eq '^[0-9]+$' || [ "$p" -lt 1 ] || [ "$p" -gt 65535 ]; then err "端口不合法"; return 1; fi
    if [ "$p" != "$oldport" ] && node_port_used "$p" "$name"; then err "端口 $p 已被其它节点使用"; return 1; fi
    if [ "$p" != "$oldport" ] && { [ -n "$(port_lines t "$p")" ] || [ -n "$(port_lines u "$p")" ]; }; then err "端口 $p 已被系统占用"; return 1; fi
    oldport=$p
  fi
  gen_cert_for "$name" "$olddomain" || { err "生成证书失败"; return 1; }
  fpnew=$FP
  awk -F'|' -v n="$name" -v d="$olddomain" -v p="$oldport" -v fp="$fpnew" 'BEGIN{OFS="|"} $1==n{$2=d;$3=p;$8=fp} {print}' "$NODES" > "$NODES.tmp" && mv "$NODES.tmp" "$NODES"
  chmod 600 "$NODES"
  systemctl stop "$SVC" >/dev/null 2>&1 || true
  pkill -x sing-box >/dev/null 2>&1 || true
  sleep 1
  build_config
  "$BIN" check -c "$CONF" || { err "配置检查失败"; return 1; }
  systemctl restart "$SVC" || true
  sleep 2
  if ! systemctl is-active --quiet "$SVC"; then
    err "重启失败，日志："; journalctl -u "$SVC" -n 20 --no-pager; return 1
  fi
  if [ "$oldport" != "$orig_port" ]; then close_port_fw "$orig_port"; fi
  open_port_fw "$oldport"
  ok "节点 [$name] 已更新"
  local ip; ip=$(get_ip_cached)
  print_node "$name" "$ip"
  health_one "$name" "$ip"
}

delete_node_flow(){
  local n; n=$(node_count)
  if [ "$n" = 0 ]; then err "还没有节点"; return 0; fi
  local name; name=$(pick_node) || return 0
  local port; port=$(node_get "$name" 3)
  read -rp "确定删除节点 [$name] (端口 $port)？[y/N]: " ans || true
  case "$ans" in y|Y) ;; *) echo "已取消"; return 0;; esac
  awk -F'|' -v n="$name" '$1!=n{print}' "$NODES" > "$NODES.tmp" && mv "$NODES.tmp" "$NODES"
  rm -f "$CERTDIR/$name.pem" "$CERTDIR/$name.key"
  close_port_fw "$port"
  if [ "$(node_count)" = 0 ]; then
    systemctl stop "$SVC" >/dev/null 2>&1 || true
    ok "已删除最后一个节点 [$name]（服务已停止；可再选 1 新建）"
    return 0
  fi
  build_config
  "$BIN" check -c "$CONF" || { err "配置检查失败"; return 1; }
  systemctl restart "$SVC" || true
  sleep 2
  systemctl is-active --quiet "$SVC" && ok "已删除节点 [$name]" || { err "重启失败"; journalctl -u "$SVC" -n 20 --no-pager; }
}

status_flow(){
  echo "服务状态: $(systemctl is-active "$SVC" 2>/dev/null || echo 未安装)"
  echo "二进制  : $BIN $([ -x "$BIN" ] && "$BIN" version | head -1)"
  echo "节点数量: $(node_count)"
  if [ -f "$NODES" ]; then
    echo "节点列表:"; awk -F'|' '$1!~/^#/ && NF>=8 {printf "  %s  域名=%s  端口=%s\n",$1,$2,$3}' "$NODES"
  fi
  echo "拥塞控制: $(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)  qdisc: $(sysctl -n net.core.default_qdisc 2>/dev/null)"
  echo "TCP 监听:"; ss -lntp 2>/dev/null | grep -E 'sing-box' || echo "  (无)"
  echo "sing-box 进程:"; pgrep -a -x sing-box || echo "  (无)"
}

uninstall_all_flow(){
  read -rp "确定卸载全部（停止 sing-box、删除所有节点、配置与证书）？[y/N]: " ans || true
  case "$ans" in y|Y) ;; *) echo "已取消"; return 0;; esac
  if [ -f "$NODES" ]; then
    local x x p
    while IFS='|' read -r x x p x; do [ -n "$p" ] && close_port_fw "$p"; done < "$NODES"
  fi
  systemctl stop "$SVC" >/dev/null 2>&1 || true
  systemctl disable "$SVC" >/dev/null 2>&1 || true
  pkill -x sing-box >/dev/null 2>&1 || true
  rm -f "$UNIT"
  systemctl daemon-reload
  rm -rf "$BASE"
  ok "已卸载全部节点并删除 /etc/sing-box（端口已释放）"
}

# ============================================================
#  主菜单
# ============================================================
main_menu(){
  local st n choice
  while true; do
    clear
    st=$(systemctl is-active "$SVC" 2>/dev/null || true)
    n=$(node_count); [ -z "$n" ] && n=0
    echo "=================================================="
    echo "  Jetpac eSIM 免流节点工具箱  (sing-box)  v3.0"
    echo "  白名单: WhatsApp / Google Maps / Grab / wa.me / 自定义"
    echo "=================================================="
    echo "  服务状态: ${st:-未安装}    节点数: $n"
    echo "  节点端口 = 各节点自定义（默认 443，TCP VLESS + UDP Hysteria2）"
    echo "--------------------------------------------------"
    echo "  1) 安装 / 新建节点（可多次创建多节点）"
    echo "  2) 查看节点列表 / 二维码"
    echo "  3) 健康自检"
    echo "  4) 编辑节点（改分流域名 / 改端口）"
    echo "  5) 删除节点"
    echo "  6) 卸载全部（卸载 sing-box）"
    echo "  7) 运行状态 / 端口检测"
    echo "  0) 退出"
    echo "--------------------------------------------------"
    read -rp "请输入选择: " choice || break
    echo
    case "$choice" in
      1) install_node_flow; pause;;
      2) ensure_qrencode; show_nodes_flow; pause;;
      3) health_all; pause;;
      4) edit_node_flow; pause;;
      5) delete_node_flow; pause;;
      6) uninstall_all_flow; pause;;
      7) status_flow; pause;;
      0) exit 0;;
      *) err "无效选择: $choice"; sleep 1;;
    esac
  done
}

main_menu
