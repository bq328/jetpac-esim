# jetpac-esim 免流工具箱（sing-box）

专为 **Jetpac eSIM** 白名单零计费流量（WhatsApp / Google Maps / Grab / wa.me）设计的 sing-box 菜单式脚本：
**只开 443**，提供 **VLESS-Reality（TCP 443）** 与 **Hysteria2（UDP 443）**，自带 BBR/fq/MSS 提速与安装/卸载菜单。

## 一键运行（root）

```bash
bash <(curl -Ls https://raw.githubusercontent.com/bq328/jetpac-esim/main/jp.sh)
```

备用镜像（raw 访问不稳时用）：

```bash
bash <(curl -Ls https://cdn.jsdelivr.net/gh/bq328/jetpac-esim@v2.0/jp.sh)
```

## 主菜单

```
==================================================
  Jetpac eSIM 免流节点工具箱  (sing-box)  v2.0
 白名单: WhatsApp / Google Maps / Grab / wa.me
==================================================
  服务状态: active    免流域名: maps.google.com
  （节点端口只有 443：VLESS-Reality TCP / Hysteria2 UDP）
--------------------------------------------------
  1) 安装 / 重装 Jetpac 免流节点
  2) 卸载节点
  3) 查看节点链接 / 二维码
  4) 切换免流域名
  5) 运行状态 / 端口检测
  0) 退出
```

选 **1** 后先选白名单域名，再开始安装：

```
  1) maps.google.com      (默认; 海外VPS首选)
  2) api.whatsapp.com
  3) grab.com             (VPS在中国大陆选这个)
  4) wa.me
```

## v2 做了什么

- **顺序改正**：先选免流域名 → 再安装 → 最后出二维码。
- **只开 443**：VLESS-Reality 固定 TCP 443，Hysteria2 固定 UDP 443；不再安装 eooce 那一套 nginx(444)/argo/tuic 等随机端口。
- **自动处理 443 被占用**：安装前停掉旧 sing-box/argo/旧 eooce nginx；如果 443 仍被其他程序占用，会列出进程（PID/名字）并询问是否停止后继续。
- 自动下载 sing-box（先 eooce 镜像，失败走 GitHub 官方 release）。
- 生成 UUID、Reality 密钥对、随机 short_id、自签证书。
- 写入 `/etc/sing-box/config.json` 与 systemd 单元并启动。
- BBR + fq + TCP Fast Open + 大缓冲 + MSS 1360。
- 防火墙只放行 443/tcp 与 443/udp。
- 输出两条直连链接 + 终端二维码（不依赖订阅端口）。

## 使用

1. root 登录 VPS，运行上面的一键命令。
2. 按菜单选 `1` → 选域名（海外VPS选 1，大陆VPS选 3）。
3. 手机扫码：先扫 VLESS-Reality（稳，先验证免流）；再用 Hysteria2 提速。
4. 客户端：关 mux、开 sniffing；Hysteria2 把上下行带宽填成 40–50 Mbps。

## 验证

```bash
ss -lntup | grep sing-box                 # 应看到 443/tcp 与 443/udp
sysctl net.ipv4.tcp_congestion_control    # bbr
systemctl status sing-box --no-pager
```

如果报 `bind: address already in use`，说明 443 被别的程序占了：

```bash
ss -lntp | grep ':443'          # 看谁在占 443/tcp
ss -lunp | grep ':443'          # 看谁在占 443/udp
```

重新运行脚本选 `1`，它会自动列出占用者并询问是否停止。

## 卸载

运行脚本选 `2`：停止并禁用 sing-box，删除 `/etc/systemd/system/sing-box.service` 与 `/etc/sing-box`，释放 443。

## 注意

- 需要 root + systemd 的 Linux VPS（Debian/Ubuntu 等）。
- 仅用于个人学习与自用；借用 SNI 白名单绕过计费可能违反服务条款，风险自担。
