# jetpac-esim 免流一键脚本（sing-box）

专为 **Jetpac eSIM** 的白名单零计费流量（WhatsApp / Google Maps / Grab / wa.me）设计的 sing-box 一键脚本：把节点端口固定在 443、把 TLS SNI 伪装成白名单域名，并加上 BBR / fq / MSS 提速。

支持协议：

- **VLESS + Reality + Vision**（TCP 443）
- **Hysteria2**（UDP 443，QUIC Brutal，漫游丢包链路上通常更快）

## 一键运行（root）

```bash
bash <(curl -Ls https://raw.githubusercontent.com/bq328/jetpac-esim/main/jp.sh)
```

备用镜像（国内访问 raw.githubusercontent 不稳时用）：

```bash
bash <(curl -Ls https://cdn.jsdelivr.net/gh/bq328/jetpac-esim@main/jp.sh)
```

也可直接指定免流域名（跳过菜单）：

```bash
bash <(curl -Ls https://raw.githubusercontent.com/bq328/jetpac-esim/main/jp.sh) 3   # 3 = grab.com
```

## 脚本做了什么

1. 没装 sing-box 时，自动调用 [eooce/sing-box](https://github.com/eooce/sing-box) 的无人值守安装（等同 ssh_tool 的 12→2→1）；已装则跳过。
2. 选择白名单域名：`1) maps.google.com` `2) api.whatsapp.com` `3) grab.com` `4) wa.me`。
3. VLESS-Reality 固定 TCP 443、Hysteria2 固定 UDP 443；SNI、Reality 握手域名、自签证书 CN 全部换成所选白名单域名。
4. 开启 BBR + fq + TCP FastOpen + 大缓冲，并做 MSS 1360 钳制（防 APN MTU 黑洞）。
5. 开防火墙 443/tcp、443/udp，重启 sing-box。
6. 直接打印两张直连二维码（不走会被 eSIM 挡掉的随机订阅端口）。

## 使用步骤

1. 以 root 登录 VPS 后运行上面的一键命令（首次约 1–3 分钟）。
2. 菜单里输入 `1`–`4` 回车选白名单域名（VPS 在中国大陆选 `3 grab.com`）。
3. 用客户端（v2rayN / Shadowrocket / NekoBox / sing-box）扫终端二维码。
4. 客户端：关 mux、开 sniffing；Hysteria2 节点在客户端把上下行带宽填成 40–50 Mbps。

## 验证

```bash
ss -lntup | grep sing-box                 # 443 tcp 与 443 udp 各一条
sysctl net.ipv4.tcp_congestion_control    # bbr
```

挂代理跑约 100 MB，再看 Jetpac App 流量计数不涨，即免流生效。

## 注意

- 需要 root、systemd 的 Linux VPS（Debian / Ubuntu 等）。
- 仅用于个人学习与自用；借用 SNI 白名单绕过计费可能违反服务条款，风险自担。
- 本项目只包含脚本，不收集任何数据；生成的密钥、配置都在你自己的 VPS 上。
