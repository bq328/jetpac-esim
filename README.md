# jetpac-esim 免流工具箱（sing-box）v3.0

专为 **Jetpac eSIM** 白名单零计费流量（WhatsApp / Google Maps / Grab / wa.me，也可自定义域名）设计的 sing-box 菜单式脚本。
每节点 = 一个 **VLESS-Reality+Vision（TCP）** + 一个 **Hysteria2（UDP）**，共用该节点自定义端口，默认 443。
自带 BBR/fq/MSS 提速、安装/卸载、多节点、健康自检、二维码。

## 一键运行（root）

~~~bash
bash <(curl -Ls https://raw.githubusercontent.com/bq328/jetpac-esim/main/jp.sh)
~~~

备用镜像（v3.0 标签，和上面内容一致）：

~~~bash
bash <(curl -Ls https://cdn.jsdelivr.net/gh/bq328/jetpac-esim@v3.0/jp.sh)
~~~

## 主菜单

~~~
==================================================
  Jetpac eSIM 免流节点工具箱  (sing-box)  v3.0
  白名单: WhatsApp / Google Maps / Grab / wa.me / 自定义
==================================================
  服务状态: active    节点数: 2
  节点端口 = 各节点自定义（默认 443，TCP VLESS + UDP Hysteria2）
--------------------------------------------------
  1) 安装 / 新建节点（可多次创建多节点）
  2) 查看节点列表 / 二维码
  3) 健康自检
  4) 编辑节点（改分流域名 / 改端口）
  5) 删除节点
  6) 卸载全部（卸载 sing-box）
  7) 运行状态 / 端口检测
  0) 退出
--------------------------------------------------
~~~

## v3.0 新功能

### 1. 自定义分流域名
新建/编辑节点时可选：
~~~
  1) maps.google.com
  2) api.whatsapp.com
  3) grab.com
  4) wa.me
  5) 自定义域名（如 custom.example.com）
~~~
自定义域名会同时写入 Reality 的 SNI / handshake.server / hysteria2 masquerade / 自签证书 CN。
Reality 要求该域名支持 TLS1.3 + h2，脚本会自动从 VPS 实测并提示；不支持也可继续但可能握手失败。

### 2. 自定义端口
新建节点时提示输入监听端口，直接回车用默认值：首个节点默认 443；之后默认自动找下一个空闲端口（8443/9443/2053/2083…）。
同一节点：VLESS-Reality 监听 TCP 端口，Hysteria2 监听同号 UDP 端口；两协议互不冲突。
菜单 4 可以给已有节点改端口或改域名。
注意：eSIM 免流通常只有 443 能通，所以用来免流请让目标节点用 443，其它端口供 Wi-Fi/普通网络用。

### 3. 多节点
菜单 1 可反复执行，每次生成 node1、node2… 各自拥有独立 UUID、Reality 密钥、证书、域名、端口，全部并入同一个 sing-box 配置并热重启生效。
由于 sing-box 一个端口只能挂一个 Reality 入站，**多节点必须使用不同端口**（脚本会强制检查端口不重复）。
因此一台 VPS 同一时刻只有占用 443 的那个节点能用于 eSIM 免流；想多条 443 免流节点请多开 VPS。其余节点可用于 Wi-Fi 或普通网络。

### 4. 健康自检
- 每次新建/编辑节点后**自动**自检；
- 菜单 3 可对所有节点一键自检，逐节点报告：
  - 配置语法（sing-box check）
  - sing-box 服务 active
  - TCP / UDP 端口监听
  - Reality 本地握手（openssl TLS1.3）
  - VLESS-Reality 端到端（脚本临时起本地 sing-box 客户端，通过本机 socks5 访问 api.ipify.org，HTTP 200 为通过）
  - Hysteria2 端到端（同上，UDP 未监听则跳过）
  - 结论：健康 / 基本健康 / 异常

### 5. 节点二维码
每次新建/编辑完成后直接打印该节点的两张二维码（VLESS-Reality 与 Hysteria2）；菜单 2 可随时再次查看所有节点链接与二维码。
二维码用 qrencode（优先 eooce 镜像/系统包）。

## 其他菜单
- 4) 编辑节点：改域名/改端口，UUID 和密钥保留；改端口会自动关旧端口防火墙规则、开新端口规则；重新出二维码并自检。
- 5) 删除节点：选编号或名称，删除该节点证书/配置/防火墙，自动重建配置并重启。
- 6) 卸载全部：停 sing-box、禁用服务、删除 /etc/systemd/system/sing-box.service 与 /etc/sing-box，释放所有节点端口。
- 7) 运行状态：服务状态、节点列表、拥塞控制、sing-box 监听。

## 配置文件位置
- /etc/sing-box/config.json   sing-box 配置（自动生成，勿手改）
- /etc/sing-box/jetpac.nodes  节点列表（NAME|DOMAIN|PORT|UUID|PRIV|PUB|SID|FP）
- /etc/sing-box/certs/        每节点自签证书
- /etc/systemd/system/sing-box.service

## 使用建议
1. root 登录 VPS，运行上面的命令。
2. 选 1 → 选域名(1-5) → 输入端口(回车=默认，可输自定义) → 自动出二维码+自检。
3. 手机扫 VLESS-Reality（首选验证免流）和 Hysteria2（提速）。
4. 客户端：关 mux、开 sniffing；Hysteria2 填上下行带宽 40–50 Mbps。
5. 从 v2 升级：v3 采用新的多节点存储，旧的单节点配置会被替换；升级后请选 1 新建节点。

## 故障排查
- 报 bind: address already in use：说明端口被其它进程占用。新建节点时脚本会列出占用进程并询问是否停止；也可手动查看：
~~~bash
ss -lntp | grep ':443'
ss -lunp | grep ':443'
~~~
- 健康自检端到端失败但端口都在监听：多半是 VPS 出网到 api.ipify.org 受限，或所选自定义域名不支持 TLS1.3+h2 导致 Reality 握手失败，换 maps.google.com 再试。
- 仅用于个人学习与自用；借用 SNI 白名单绕过计费可能违反服务条款，风险自担。
