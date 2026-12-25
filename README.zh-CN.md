# Hopiris

Hopiris 是一款原生 macOS 菜单栏应用，支持 sing-box，并提供实验性的 Mihomo 支持。点开菜单栏即可查看连接走了哪个出口、切换节点，以及查看 Tailscale 对端当前走直连还是 DERP 中转。应用使用 Swift 和 AppKit，跟随系统语言和外观，支持简体中文、繁体中文和英文。

[English](README.md)

<p>
  <img src="Artwork/overview-zh-Hans.png" width="370" alt="概览页显示出口节点、实时流量和最近连接（示例数据）">
  <img src="Artwork/tailnet-zh-Hans.png" width="370" alt="Tailnet 页显示选中的子网路由器、最近测得的 DERP 中转和延迟，以及另一台在线设备（示例数据）">
</p>

## 开始使用

在安装了 Xcode 或 Command Line Tools 的 Mac 上运行以下命令。最低运行系统为 macOS 13。

使用 Xcode 构建或归档时，打开 `Hopiris.xcodeproj`，选择 `Hopiris` scheme。

```sh
git clone https://github.com/LuciusChen/hopiris.git
cd hopiris
./build.sh
open build/Hopiris.app
```

运行 `./Tests/check.sh` 可检查三种语言下的面板，并通过本机 WebSocket 验证 Taildrop 发送流程。测试无需登录 Tailnet。

在「设置 → Clash API」填写控制器地址和密钥，点「保存」。默认地址为 `127.0.0.1:9090`，升级时保留原来的本机端口和密钥。

连接其他设备时，把地址改成 Mac 可达的 Clash API 地址，例如 `192.168.1.2:9090`、`[fd00::2]:9090` 或 `https://box.example.net`。如果远端只监听 `127.0.0.1`，Mac 无法通过局域网直接连接。省略协议时使用明文 HTTP。请设置独立密钥，优先使用加密私网或支持 WebSocket 的 HTTPS 入口，避免将控制端口暴露在公网。

Hopiris 一次连接一个 Clash API 控制器。密钥按协议、主机和端口分别保存在钥匙串。更改地址会清空密钥输入框，切回已保存的地址时留空即可复用该地址的密钥。远端未报告进程时，连接列表优先显示来源 IP。查看远端时不计入 Mac 的 Tailscale 流量，关闭面板后暂停远程日志。

**Mihomo（实验性支持）** 在同一个设置页填写 Mihomo YAML 顶层的 `external-controller` 地址和 `secret`。注意区分 API 端口和代理端口（`mixed-port`）。Hopiris 从 `/configs` 识别内核，识别成功后在当前模式旁显示「Mihomo」。规则模式下，概览展示一个策略组。每条请求实际走的出口请看「连接」。

**sing-box** 如需启用接口，可将以下字段合并到正在使用的 sing-box 配置，在 SFM 中重新载入。将示例密钥替换成自己的值，再在监视器中填写相同的值。

```json
{
  "experimental": {
    "clash_api": {
      "external_controller": "127.0.0.1:9090",
      "secret": "replace-with-your-secret"
    }
  }
}
```

如果连接列表只有目标域名，没有应用名，可检查 sing-box 是否启用了进程查找。macOS 上即使没有进程匹配规则，也可以在现有的 `route` 对象里设置 `"find_process": true`。详见 [sing-box 路由配置](https://sing-box.sagernet.org/zh/configuration/route/#find_process)。

### 通过 Taildrop 收发文件

在 **Tailnet** 页，点在线设备旁的「发送」，也可以把文件从访达拖到菜单栏的 Hopiris 图标上，待 **Tailnet** 展开后，放到设备卡片上并确认发送。设备卡片上会显示进度和发送结果。收起面板不会中断传输，重新打开时可以在概览页查看最近一次的进度或结果。点「取消」停止传输，传输结束后点 × 清除回执。多文件发送中断后，重试会跳过已确认发送的文件。

使用**独立 Tailscale** 时，本机旁的「接收文件…」显示待收数量。收件箱为空时入口隐藏，无法读取数量时保留手动入口。选择文件夹并确认「接收全部」后，Tailscale 会将所有已收完的文件移出收件箱，重名时自动改名。点回执中的「访达」会选中这次保存的文件并收起回执。

### 使用 sing-box 内置的 Tailnet

如果 sing-box 1.14 或更高版本已通过 `tailscale` 端点接入 Tailnet，可以省去独立的 Tailscale 客户端和本机命令行工具。保留 Clash API，在同一实例的 `services` 数组中添加 [sing-box API](https://sing-box.sagernet.org/zh/configuration/service/api/) 服务。以下示例仅供本机访问，请换用独立密钥。

```json
{
  "type": "api",
  "listen": "127.0.0.1",
  "listen_port": 9095,
  "secret": "replace-with-a-separate-secret"
}
```

在「设置 → Tailnet 数据源」选择 **sing-box**，填写 `127.0.0.1:9095`、上面服务的 `secret`（切勿填 Tailscale 的 `auth_key`）并保存。单个端点可留空标签，有多个时填写目标端点的 `tag`。API 密钥单独保存在钥匙串。Hopiris 只在面板打开时订阅状态，从该端点发起探测，不会重复累加流量。此接口不提供子网路由列表。

端点支持 **Taildrop** 时，文件经该端点发出。点端点旁的「收件箱」，顶部可更改默认保存位置（初始为「下载」）。「保存到 Mac」直接存入该位置。「全部保存」跳过未收完和本次运行中已保存的文件。两种操作遇到重名都会保留两份。要改名或换目录，点「另存为」。悬停在「已保存」上可看完整路径，点「访达」可定位最近保存的副本。文件行已显示保存结果，离开收件箱后，概览页不再重复提醒。原件留在收件箱，删除需另行确认。

## 控制台

菜单栏左侧使用 sing-box 官方 MenuIcon 的 Regular-M 字形，右侧上排显示上传、下排显示下载。每个方向单独计算：3 秒均值为零时显示 `0 K`，有流量但低于 1 KB/s 时显示 `<1 K`。悬停可查看具体速率，点击可展开面板。设置中可选择空闲时只显示图标。界面跟随系统语言与外观。

- **模式与出口**　sing-box 的可选模式以 `mode-list` 为准。识别到 Mihomo 后可切换规则、全局和直连。点出口进入同一弹窗的二级页，Selector 可手动选节点，URLTest 显示自动选择的结果。节点切换经控制器回读确认后返回。首页按实际出口数量排布，直连与全局模式下收起次要出口。按 Esc 可逐级返回，首页按 Esc 收起面板。
- **测速**　首页测主要出口，节点页测本组选项对应的实际节点。每个节点经自己的出站访问 gstatic 的 `generate_204`，同一节点只测一次，最多 4 个并发请求。测试时可查看进度，切换节点或模式会取消本轮测速。该结果是访问这个 URL 的耗时，控制器没有报告本次使用的 IP 版本。
- **最近连接**　打开面板时订阅 `/connections`，列表展示应用、域名与出口，展开后可查看协议和命中规则。已观察到的连接结束后保留 45 秒。速率来自 `/traffic` 的 3 秒加权平均。
- **异常**　后台订阅 `/logs?level=warn`，保留最近最多 100 条告警和错误。计数包含重复日志，每条都标明级别。已知格式的连接错误直接显示目标和原因，详情保留核心日志原文。日志流断开时显示连接状态。
- **Tailscale**　默认自动检测本机独立客户端。选择「关闭」并保存后，隐藏 Tailnet 并停止采样和探测。独立客户端的对端单独统计。打开面板时探测所选对端，默认优先子网路由器。默认每 5 分钟自动探测，可在设置中改为 15 分钟或仅手动。点对端可看最近探测时间、传输路径、子网并切换对端。本机单列，离线设备默认收起。同名对端显示各自的 MagicDNS 名称。使用独立客户端时，可将对端速率计入菜单栏，以 ≈ 标记合并估算值。
- **终端代理**　复制可识别的本机 HTTP、mixed 或 SOCKS 代理命令。优先使用设置中填写的 HTTP/mixed 入站端口，其次使用控制器报告的端口与系统启用的回环代理。未发现端口时会打开设置。连接远程控制器时停用此功能。
- **刷新与退出**　刷新重新读取控制器数据并刷新对端探测。电源图标退出 Hopiris，代理继续运行。

<img src="Artwork/adaptive-outbounds-zh-Hans.png" width="760" alt="原生首页浅色和深色截图，从上至下为单出口、单出口与 Tailscale、双出口、双出口与 Tailscale（示例数据）">

## 打包

运行 `./package-dmg.sh` 会在 build 目录生成当前架构的安装映像。

默认构建使用本地 ad-hoc 签名。对外分发时，在本机登录钥匙串中准备好带私钥的 Developer ID Application 证书。首次使用公证服务时，在终端运行 `xcrun notarytool store-credentials Hopiris`，按提示在本机完成认证。

```sh
NOTARY_PROFILE=Hopiris ./package-dmg.sh --release build/release
```

正式打包会启用 Hardened Runtime，为 App 和 DMG 签名，提交 DMG 公证，并装订、验证公证票据。钥匙串有多个分发身份时，用环境变量 `DEVELOPER_ID_APPLICATION` 指定目标证书的完整名称或 SHA-1 指纹。已有公证凭据可直接用其名称替换 `NOTARY_PROFILE`。

## 许可

Hopiris 采用 GPL-3.0-or-later。菜单栏图形取自 SagerNet 的 sing-box for Apple。详见 [LICENSE](LICENSE) 和 [NOTICE](NOTICE)。
