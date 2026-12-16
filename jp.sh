#!/usr/bin/env bash
# jetpac-oneclick.sh —— 一键：装 sing-box(未装则自动装 eooce 版) + Jetpac eSIM 白名单免流 + 强制443 + BBR/MSS 提速
# 做的事：① VLESS-Reality 强制 TCP 443 ② Hysteria2 强制 UDP 443 ③ SNI/握手域名换成 jetpac 白名单
#         ④ BBR+fq+缓冲+FastOpen+MSS钳制 ⑤ 重发直连节点链接+二维码
# 用法： bash <(curl -Ls <本脚本地址>)          交互选择免流域名
#        或 curl -Ls <本脚本地址> -o jp.sh && bash jp.sh 3   （直接指定 grab.com）
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

W=/etc/sing-box
CONF=$W/conf/inbounds.json
URLF=$W/url.txt
CERT=$W/cert.pem
KEY=$W/private.key

[ "$(id -u)" = 0 ] || { echo "请用 root 运行"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "缺 jq：apt install -y jq"; exit 1; }

# ---------- 0. 没装 sing-box 就先自动装 eooce/sing-box（等同工具箱 12→2→1） ----------
if [ ! -f "$CONF" ]; then
  echo "[*] 没检测到 sing-box，开始自动安装 eooce/sing-box（约1-3分钟）..."
  PORT=443 bash <(curl -Ls https://raw.githubusercontent.com/eooce/sing-box/main/sing-box.sh) -i
  sleep 2
  [ -f "$CONF" ] || { echo "[!] 自动安装失败：可改用 ssh_tool → 12→2→1 手动装好再跑本脚本"; exit 1; }
fi

SEL="${1:-}"
if [ -z "$SEL" ]; then
  echo "选择免流域名："
  echo "  1) maps.google.com      （默认，海外VPS首选）"
  echo "  2) api.whatsapp.com"
  echo "  3) grab.com             （VPS在中国大陆选这个）"
  echo "  4) wa.me"
  read -rp "输入 1-4 后回车 [默认1]: " SEL || true
  SEL="${SEL:-1}"
fi
case "$SEL" in
  1|maps.google.com) DOMAIN=maps.google.com ;;
  2|api.whatsapp.com) DOMAIN=api.whatsapp.com ;;
  3|grab.com) DOMAIN=grab.com ;;
  4|wa.me) DOMAIN=wa.me ;;
  *) echo "参数: 1=maps.google.com 2=api.whatsapp.com 3=grab.com 4=wa.me"; exit 1 ;;
esac
echo "[*] 免流域名(SNI): $DOMAIN"

# ---------- 1. 该域名能不能当 Reality dest（VPS 上实测） ----------
if command -v openssl >/dev/null 2>&1; then
  out=$(echo | timeout 8 openssl s_client -connect "$DOMAIN:443" -servername "$DOMAIN" -tls1_3 -alpn h2 2>/dev/null || true)
  if grep -q 'TLSv1.3' <<<"$out" && grep -q 'ALPN protocol: h2' <<<"$out"; then
    echo "[ok] $DOMAIN: TLS1.3 + h2"
  else
    echo "[!] $DOMAIN 从本机握手失败 —— Reality 会不通。大陆VPS 选 3(grab.com)，海外VPS 都行"
  fi
fi

# ---------- 2. 读 uuid / reality 公钥 ----------
UUID=$(jq -r '.inbounds[]|select(.tag=="vless-reality")|.users[0].uuid' "$CONF")
PBK=$(grep -m1 '^vless://' "$URLF" | sed -n 's/.*[?&]pbk=\([^&#]*\).*/\1/p')
[ -n "$UUID" ] && [ -n "$PBK" ] || { echo "[!] 读不到 uuid 或 pbk"; exit 1; }
echo "[*] uuid=${UUID:0:8}…  pbk=${PBK:0:10}…"

# ---------- 3. 改端口 + 白名单 SNI ----------
cp -a "$CONF" "$CONF.bak.$(date +%s)"
jq --arg d "$DOMAIN" '
  .inbounds |= map(
    if .tag=="vless-reality" then
      .listen_port=443 | .tcp_fast_open=true
      | .tls.server_name=$d
      | .tls.reality.handshake.server=$d
      | .tls.reality.handshake.server_port=443
    elif .tag=="hysteria2" then
      .listen_port=443 | .masquerade=("https://"+$d)
    elif .tag=="tuic" and .listen_port==443 then
      .listen_port=444
    else . end)' "$CONF" > "$CONF.tmp" && mv "$CONF.tmp" "$CONF" || { echo "[!] jq 改配置失败"; exit 1; }

# ---------- 4. 重新生成自签证书（hy2/tuic/anytls 用，CN=白名单域名） ----------
openssl ecparam -genkey -name prime256v1 -out "$KEY" 2>/dev/null
openssl req -new -x509 -days 3650 -key "$KEY" -out "$CERT" -subj "/CN=${DOMAIN}" 2>/dev/null
FP=$(openssl x509 -noout -fingerprint -sha256 -in "$CERT" | cut -d'=' -f2 | sed 's/:/%3A/g')

# ---------- 5. 重启 sing-box ----------
if command -v systemctl >/dev/null 2>&1; then
  systemctl restart sing-box || true
  sleep 2
  if ! systemctl is-active --quiet sing-box; then
    echo "[!] sing-box 启动失败，看日志："
    journalctl -u sing-box -n 30 --no-pager
    echo "（配置备份在 $CONF.bak.*）"
    exit 1
  fi
else
  rc-service sing-box restart 2>/dev/null || true
  sleep 2
fi

# ---------- 6. 防火墙放行 443/tcp + 443/udp ----------
open_port(){
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'Status: active'; then
    ufw allow in "$1/$2" >/dev/null 2>&1 || true
  fi
  if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    firewall-cmd --permanent --add-port="$1/$2" >/dev/null 2>&1 || true
  fi
  if command -v iptables >/dev/null 2>&1; then
    iptables -C INPUT -p "$2" --dport "$1" -j ACCEPT 2>/dev/null || iptables -I INPUT 4 -p "$2" --dport "$1" -j ACCEPT 2>/dev/null || true
  fi
}
open_port 443 tcp
open_port 443 udp
if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
  firewall-cmd --reload >/dev/null 2>&1 || true
fi

# ---------- 7. BBR + 缓冲 + MSS ----------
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
iptables -t mangle -C OUTPUT -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1360 2>/dev/null || \
  iptables -t mangle -A OUTPUT -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1360 2>/dev/null || true

# ---------- 8. 重写节点链接里的端口/SNI/指纹 ----------
TMP=$(mktemp)
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    vless://*)
      line=$(printf '%s' "$line" | sed -E \
        -e 's|:[0-9]+(\?encryption=)|:443\1|' \
        -e "s|([?&]sni=)[^&#]*|\1${DOMAIN}|") ;;
    hysteria2://*)
      line=$(printf '%s' "$line" | sed -E \
        -e 's|:[0-9]+(/+\?sni=)|:443\1|' \
        -e "s|([?&]sni=)[^&#]*|\1${DOMAIN}|" \
        -e "s|([?&]pinSHA256=)[^&#]*|\1${FP}|") ;;
    tuic://*)
      line=$(printf '%s' "$line" | sed -E "s|([?&]sni=)[^&#]*|\1${DOMAIN}|") ;;
    anytls://*)
      line=$(printf '%s' "$line" | sed -E "s|([?&]sni=)[^&#]*|\1${DOMAIN}|") ;;
  esac
  printf '%s\n' "$line" >> "$TMP"
done < "$URLF"
mv "$TMP" "$URLF"
base64 -w0 "$URLF" > "$W/sub.txt" 2>/dev/null || true
chmod 644 "$W/sub.txt" 2>/dev/null || true

# ---------- 9. 出结果 ----------
echo
echo "================ 节点（直连二维码，不用订阅端口） ================"
while IFS= read -r line; do
  case "$line" in
    vless://*|hysteria2://*)
      echo "$line"; echo
      if [ -x "$W/qrencode" ]; then "$W/qrencode" -t ANSIUTF8 "$line"
      elif command -v qrencode >/dev/null 2>&1; then qrencode -t ANSIUTF8 "$line"; fi
      echo ;;
  esac
done < "$URLF"
echo "================================================================"
echo "拥塞控制: $(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)   qdisc: $(sysctl -n net.core.default_qdisc 2>/dev/null)"
echo "监听端口:"; ss -lntup 2>/dev/null | grep -i sing-box | awk '{print "  "$1" "$5}' || true
echo "客户端: 关 mux / 开 sniffing；hy2 节点要填上下行带宽(如 50 Mbps) 走 Brutal；UDP443 不通就只用 vless-reality"
