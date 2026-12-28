# 在鸿蒙手机上安装 FlClash

适用版本为 **0.9.6.8**，目标设备为 **HarmonyOS 7 ARM64**。请在电脑上操作。GitHub 提供未签名的 HAP，手机无法直接安装。签名是用你自己的开发者授权，允许这台设备运行应用。调试授权到期后，应用可能无法打开，请使用原签名身份更新授权并重新签装。

需要一根能传数据的 USB 线、华为开发者账号、有效的调试证书，以及包含目标设备的调试授权文件（Profile）。没有这些条件时，可以先看 [README 的界面演示](README.md#功能)。项目不提供代签服务。

## 已装过旧版？先备份

首次安装可跳到第 1 步。升级请保留原应用和原签名身份。

1. 在旧版打开「工具 → 备份与恢复 → 加密备份与 WebDAV」。在「跨设备加密整库」选「导出整库 → 本地文件」，设置加密短语，点「导出文件」。
2. 确认导出成功，把 `.fclib` 文件另存到应用以外的位置，单独保管短语。用量和更新计划不会随整库恢复。
3. 断开 VPN。升级时沿用原签名并选择覆盖安装。如果工具要求先卸载，立即取消，避免丢失配置。

## 1. 在电脑下载两个文件

打开 [0.9.6.8 发布页](https://github.com/se-planet/FlClash-HarmonyOS/releases/tag/v0.9.6.8)，展开 **Assets**，把以下两项放入同一个文件夹，保留原文件名。

- [FlClash-HarmonyOS-0.9.6.8-arm64-unsigned.hap](https://github.com/se-planet/FlClash-HarmonyOS/releases/download/v0.9.6.8/FlClash-HarmonyOS-0.9.6.8-arm64-unsigned.hap) 是需要签名的鸿蒙应用包。
- [FlClash-HarmonyOS-0.9.6.8-SHA256SUMS](https://github.com/se-planet/FlClash-HarmonyOS/releases/download/v0.9.6.8/FlClash-HarmonyOS-0.9.6.8-SHA256SUMS) 用于核对下载内容。

只安装应用时，请选文件名带版本号的校验文件。另一个 `SHA256SUMS` 还会校验完整源码包。无需解压 HAP 或下载源码。请在**签名前**校验，签名后文件的摘要会改变。

<details>
<summary>如何校验？</summary>

在下载文件夹中打开终端。在 macOS 上运行以下命令，看到 `OK` 再继续。

```sh
shasum -a 256 -c FlClash-HarmonyOS-0.9.6.8-SHA256SUMS
```

在 Windows PowerShell 中运行以下命令，将 Hash 与校验文件中的 64 位字符串逐位对照，忽略大小写。

```powershell
Get-FileHash -Algorithm SHA256 .\FlClash-HarmonyOS-0.9.6.8-arm64-unsigned.hap
Get-Content .\FlClash-HarmonyOS-0.9.6.8-SHA256SUMS
```

若不一致，请停止安装，确认下载的是同一版本的两个原文件。

</details>

## 2. 连接手机并准备签名

1. 在手机设置中进入开发者选项并开启 USB 调试。若看不到该入口，请按设备的开发者调试指引操作。用数据线连接电脑，解锁手机，仅允许自己信任的电脑调试。
2. 在电脑下载适合系统的 [HoKit](https://github.com/yabi-zzh/HoKit/releases)。这是第三方开发工具，请先查看[工具说明](https://github.com/yabi-zzh/HoKit#应用重签名)，自行确认账号授权范围。也可以自行使用 DevEco Studio。
3. 使用自己的华为开发者账号，在 HoKit 的「应用重签名」中查看「已注册设备」。若设备未注册，选中自己的手机并按「快速注册」提示完成。检查调试证书有效，Profile 包含本机并匹配应用。注册设备后如仍使用旧 Profile，请更新授权。

## 3. 签名并安装

将刚下载的 .hap 拖入「应用重签名」，核对应用标识 `cn.seplanet.flclash` 和版本 `0.9.6.8`，选中目标设备。

- **有「一键签装」**　确认设备和签名身份后执行，在手机上按系统提示确认。
- **只有「批量签名」**　点「开始重签名」，成功后打开「输出目录」。回到设备页，用「安装应用」选择刚生成的**已签名副本**。升级时请保留原数据。

<details>
<summary>使用 DevEco Studio 和 HDC 安装</summary>

使用自己的调试证书和设备 Profile 给 HAP 签名，也可[从源码构建](BUILDING.md)。将 SDK 的 HDC 加入命令行路径，先列出设备，再把下面两个引号内的内容替换成对应目标和已签名副本的实际路径。

```sh
hdc list targets
hdc -t "设备目标" install -r "已签名副本路径.hap"
```

若有多个设备，请先核对目标。出现签名、授权或版本冲突时请停止，不要卸载重试。

</details>

安装后打开 FlClash，核对「关于」中的版本。升级用户再核对原配置和节点。完成调试后，可关闭 USB 调试。

## 4. 第一次连接

1. 打开「配置 → ＋」，导入自己信任的订阅或配置文件，预览并保存。项目不提供节点。「预览离线示例」仅用于体验界面。
2. 到「代理」选择节点，回到仪表盘选「规则」，点「连接 VPN」并确认系统授权。
3. 在需要使用代理的应用中访问网站，到「工具 → 请求」查看匹配的规则和策略链。仅凭仪表盘显示运行中，无法判断其他应用的实际出口。使用完可在仪表盘点「断开 VPN」。

如果依赖地区分流，请复核 GEOIP 规则。内置 DB-IP 库仅提供国家和地区数据，旧缓存可能继续生效，手动更新会改用 MetaCubeX 数据。

## 常见问题

| 遇到的情况 | 先检查什么 |
| --- | --- |
| 电脑找不到手机 | 手机是否解锁、线缆能否传数据、USB 调试和本机授权是否开启。 |
| 提示未签名或设备未授权 | 是否选择了签名后的副本，证书是否过期，Profile 是否包含当前设备。 |
| 覆盖安装失败 | 检查包名、版本和原签名身份。保留旧版和备份，勿清除数据。 |
| 提示服务器身份无法验证 | 检查设备时间、节点域名和服务端证书，向配置提供方核实。请勿为消除提示而关闭证书校验。 |
| 连上后仍然直连 | 先检查「工具 → 访问控制」，再用「工具 → 规则 → 规则测试」核对目标。依赖地区的规则请留意[数据来源变化](CHANGELOG.md)。 |

[反馈问题](https://github.com/se-planet/FlClash-HarmonyOS/issues)时请遮住设备标识、域名和 IP。不要发送账号、证书、私钥、授权文件、订阅或备份。

[返回首页](README.md) · [验证范围](TESTING.md) · [免责声明](DISCLAIMER.md)
