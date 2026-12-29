<p align="center"><strong>简体中文</strong> · <a href="README_en.md">English</a></p>

![FlClash 鸿蒙版，仪表盘显示连接状态与实时网速](demo/cover.png)

<p align="center">
  <a href="https://github.com/se-planet/FlClash-HarmonyOS/releases/latest"><b>下载 HAP</b></a> · <a href="INSTALL.md"><b>安装与升级</b></a> · <a href="CHANGELOG.md">更新日志</a> · <a href="TESTING.md">测试记录</a> · <a href="BUILDING.md">从源码构建</a>
</p>

# FlClash 鸿蒙版

为 HarmonyOS 7 开发的开源代理客户端。你可以选择哪些应用进入 VPN，查看每次请求命中的规则，还能在更新订阅前逐项比较变化，必要时退回上一版。

由 se-planet 基于 [FlClash](https://github.com/concord-net/FlClash) 和 [Concord](https://github.com/concord-net/concord) 独立移植和维护，版本及功能与上游有所不同。项目不提供节点或订阅。

> **安装前请确认**　适用于 HarmonyOS 7 ARM64。下载的是未签名 HAP，需要电脑和自己的开发者签名，无法在手机上直接点开安装。[查看准备步骤](INSTALL.md)

## 功能

**节点数量没变，规则也没变吗？** 下图中，订阅更新前后都是两个节点，规则却从两条变成了三条。在「配置」里点订阅旁的「… → 预览更新」，就能在保存前看清变化。

![从左到右依次为选择节点、预览订阅差异、选择本地或 WebDAV 加密备份](demo/guide.png)

| 你想做什么 | 在 FlClash 里怎么做 |
| --- | --- |
| 只让部分应用进入 VPN | 在「工具 → 访问控制」选择应用，再按域名或 IP 决定直连或代理。可以在策略组里测速、选节点。 |
| 弄清一次请求为什么直连 | 在「工具 → 请求」查看命中的规则和策略链。在「规则测试」输入域名，还可以离线试算。 |
| 确认更新是否生效 | 对比已保存和正在使用的配置版本。更新前检查节点参数、策略组和规则，更新后可回退。 |
| 找出流量用在哪里 | 按日、周、月比较直连与代理用量。按应用、域名和节点的历史排行默认关闭，开启后在本机加密保留 30 天。部分连接可能无法识别来源。 |
| 找回一份配置或迁移整库 | 从本机副本提取单份配置，另存时不带原订阅地址。换设备时可将整库加密备份到本地或 WebDAV。**恢复整库会覆盖当前库**，请单独保管加密短语。 |

**鸿蒙桌面与折叠屏**　长按应用图标可快速添加配置。桌面服务卡片显示上次确认的连接状态和时间，点开后重新核对。底栏可移到左侧或右侧，折叠屏布局会避开折痕。

<details>
<summary>查看 25 秒离线演示</summary>

[下载项目源码](https://github.com/se-planet/FlClash-HarmonyOS/archive/refs/heads/main.zip)并解压，用浏览器打开 <code>demo/index.html</code>。五个画面使用模拟器示例数据，可暂停或逐页查看。

</details>

## 安装与首次使用

1. 在电脑上打开 [GitHub Releases](https://github.com/se-planet/FlClash-HarmonyOS/releases/latest)，下载以 `arm64-unsigned.hap` 结尾的文件和对应的校验文件。按[安装教程](INSTALL.md)先核对摘要再签名。升级前先备份，沿用原签名覆盖安装。
2. 打开「配置 → ＋」，扫码、粘贴订阅链接、选择文件或输入 YAML。预览节点和规则后保存。没有配置时可先选「预览离线示例」。
3. 在「代理」展开策略组，测速并选好节点。回到仪表盘选择「规则」，点「连接 VPN」并按系统提示授权。
4. 用目标应用发起请求，再到「工具 → 请求」核对实际走向。修改应用名单后，请保存并重新连接。

**使用提醒**　只导入可信配置。跳过证书校验时，客户端无法确认服务器身份。批量更新遇到这类节点会保留原版，等你单独确认。网络切换或 VPN 断开时，流量可能直接使用系统网络。[完整免责声明](DISCLAIMER.md)

## 验证与反馈

[0.9.6.8](https://github.com/se-planet/FlClash-HarmonyOS/releases/tag/v0.9.6.8) 已通过构建比对和自动化测试，内置 DB-IP 国家和地区库，部分 GEOIP 规则的匹配结果可能变化。Mate 80 真机记录来自 0.9.6.7，0.9.6.8 尚未完成真机签装和联网复测。[查看验证范围](TESTING.md)

欢迎参与设备适配、规则兼容性测试和文档改进。[提交问题](https://github.com/se-planet/FlClash-HarmonyOS/issues)时请附设备型号、系统与应用版本、复现步骤。请遮住设备标识、节点、域名和 IP，勿上传真实配置、订阅、备份或签名文件。

[ArkUI 界面与 VPN 扩展](ohos/entry/src/main/ets) · [Rust 宿主](tools/harmony/host) · [开源组件与致谢](ohos/OPEN_SOURCE.md) · [GPL-3.0](LICENSE) · [IP Geolocation by DB-IP](https://db-ip.com/)
