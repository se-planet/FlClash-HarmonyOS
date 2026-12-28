![FlClash 鸿蒙版 · HarmonyOS 7 原生代理客户端，仪表盘显示连接状态和实时网速](demo/cover.png)

<p align="center">
  <a href="https://github.com/se-planet/FlClash-HarmonyOS/releases/latest"><b>下载</b></a> · <a href="INSTALL.md"><b>安装教程</b></a> · <a href="CHANGELOG.md">更新日志</a> · <a href="BUILDING.md">从源码构建</a>
</p>

**FlClash 鸿蒙版**是为 HarmonyOS 7 开发的原生代理客户端。用它给不同应用设置网络走向，查看一次请求为什么走了直连，或在更新订阅前看清哪些规则变了。

由 se-planet 基于 [FlClash](https://github.com/concord-net/FlClash) 和 [Concord](https://github.com/concord-net/concord) 独立移植，版本单独维护，功能与上游不完全相同。请自备可信配置，项目不提供节点或订阅。

> **安装前请确认**　本版未上架应用市场，仅提供 HarmonyOS 7 ARM64 未签名包。需要电脑和自己的开发者签名，无法在手机上直接点开安装。[查看准备步骤](INSTALL.md)

## 功能

- **从鸿蒙桌面进入**　长按图标可快速添加配置。服务卡片显示上次确认的连接状态和时间，点开后重新核对。底栏可移到左手或右手一侧，折叠屏布局会避开折痕。
- **看清正在使用的配置**　保存后可核对当前连接的生效版本。更新订阅前，比较节点参数、策略组和规则，更新后也能退回上一版。
- **按应用和规则分流**　让指定应用进入 VPN，再按域名或 IP 选择直连或代理。支持策略组、节点测速和离线规则测试。
- **查请求和流量**　查看请求匹配的规则和策略链，按日、周、月比较直连与代理用量。应用、域名和节点的历史排行默认关闭，开启后在本机加密保留 30 天。部分连接可能无法识别来源。
- **找回一份配置或迁移整库**　可从本机整库副本中提取单份配置，另存后不带原订阅地址。换设备可把整库加密保存到本地文件或 WebDAV。恢复整库会覆盖当前库，请分开保管备份和加密短语。

![左图在策略组里选节点，中图预览订阅更新，右图选择本地或 WebDAV 加密备份。](demo/guide.png)

图中订阅更新前后都是两个节点，规则却从两条变成了三条。在「配置」点订阅旁的「… → 预览更新」，就能在保存前发现这类变化。批量更新遇到跳过证书校验的节点时，会保留原版，等你单独确认。

<details>
<summary>查看 25 秒离线演示</summary>

[下载项目源码](https://github.com/se-planet/FlClash-HarmonyOS/archive/refs/heads/main.zip)并解压，用浏览器打开 <code>demo/index.html</code>。五个画面使用模拟器示例数据，可暂停或逐页查看。

</details>

## 下载与安装

在电脑上打开 [GitHub Releases](https://github.com/se-planet/FlClash-HarmonyOS/releases/latest)，展开 **Assets**，下载以 **arm64-unsigned.hap** 结尾的文件和同版本校验文件。源码压缩包供开发者使用。

0.9.6.8 内置 DB-IP 国家和地区库，部分 GEOIP 规则的结果可能变化。本版已核对构建和自动化测试，Mate 80 的真机记录来自上一版。

[首次安装与保留数据升级](INSTALL.md) · [版本验证范围](TESTING.md) · [更新日志](CHANGELOG.md)

## 第一次连接

1. 在「配置」点 **＋**，扫码、粘贴订阅链接、选择文件或输入 YAML。预览节点和规则后保存。没有配置时，可先点「预览离线示例」熟悉界面。
2. 到「代理」展开策略组，测速并选好节点。回到仪表盘，选择「规则」模式。
3. 点「连接 VPN」并按系统提示授权。用浏览器打开网站，再到「工具 → 请求」查看它匹配了哪条规则。

**只想让浏览器走 VPN？** 在「工具 → 访问控制」选「仅接管」，勾选浏览器，保存并重连。应用名单决定哪些应用进入 VPN，规则决定每个请求的走向。若网站仍走直连，可在「工具 → 规则 → 规则测试」输入域名离线试算。

只导入可信配置。跳过证书校验会让客户端无法确认服务器身份。网络切换或 VPN 断开时，流量可能直接使用系统网络。[完整免责声明](DISCLAIMER.md)

## 开发与反馈

[ArkUI 界面与 VPN 扩展](ohos/entry/src/main/ets)负责配置管理和系统接入，[Rust 宿主](tools/harmony/host)调用 Concord 内核处理流量。欢迎参与设备适配、规则兼容性测试和文档改进。

[提交问题](https://github.com/se-planet/FlClash-HarmonyOS/issues)时请附设备型号、系统与应用版本、复现步骤。请遮住节点、域名和 IP，勿上传订阅、备份或签名文件。

[构建说明](BUILDING.md) · [开源组件与致谢](ohos/OPEN_SOURCE.md) · [GPL-3.0](LICENSE) · [IP Geolocation by DB-IP](https://db-ip.com/)
