# FlClash-OpenHarmony 移植与许可声明

本应用为 se-planet 基于 FlClash 0.9.6 的独立移植，与原作者及相关商标权人无官方隶属关系。保留上游作者及各组件权利人的版权和许可声明。

2026-12-17 至 2026-12-29，移植者新增了 HarmonyOS 7 的 ArkTS / ArkUI 客户端、VPN 服务、C 桥和 Rust 宿主，调整了 Concord 的 OHOS 构建、网络接口、套接字保护、TUN 生命周期和定时器。改动记录在本项目源码和 tools/harmony/concord.patch 中。

FlClash 上游标注 GPL-3.0，Concord 标注 GPL-3.0-or-later。你可以按照 GNU GPL 第 3 版的条件修改和再分发本移植程序。适用法律允许的范围内，本程序不提供任何担保。完整条款见本包 LICENSE。各组件原有授权不变。

## 本版源码和构建方法

se-planet 独立移植版 0.9.6.8（15），含稳定内核、流量统计、加密备份和自绘图形。
https://github.com/se-planet/FlClash-HarmonyOS
同版源码、锁定依赖和构建说明请从对应版本的发布页和 BUILDING.md 获取。可使用自己的开发签名安装修改后的构建。该项目不提供个人签名证书或设备授权。
https://github.com/se-planet/FlClash-HarmonyOS/releases

IP Geolocation by DB-IP (https://db-ip.com/).
内置 DB-IP IP to Country Lite（2026 年 12 月），仅解压，数据未经修改。数据库依据 CC BY 4.0 提供，授权不代表 DB-IP 对本项目的认可。
https://db-ip.com/db/download/ip-to-country-lite
https://creativecommons.org/licenses/by/4.0/
手动在线更新会改用 MetaCubeX 的数据，适用其各自的来源和条款。

## 上游与源码

FlClash 0.9.6
https://github.com/concord-net/FlClash/tree/dc3f620159197a3bfeb99f6d70185266d314de42

Concord
https://github.com/concord-net/concord/tree/1a5fa60285bc2a864a5cd539c55a81f13b31eba0

上述链接仅标明上游版本。对外分发本安装包时，分发者应按许可提供含移植改动的同版完整对应源码及适用的安装信息。请从提供本安装包的渠道取得对应源码和构建说明。

## 本构建的第三方补充说明

保留原版 THIRD_PARTY_NOTICES.md。它同时描述其他平台，所列组件未必都包含在本包内。Rust 依赖版本和随附许可原文见 RUST_NOTICES.txt。应用标志与内置应用图标的来源及处理见 ICON_NOTICES.txt。商标与品牌权利归各权利人所有。

此版本使用 Concord 对 gotatun 0.10.2 的修改版，修正上游通知中有关未修改发行包的描述。gotatun 适用 MPL-2.0，源自 BoringTun 的相关代码适用 BSD-3-Clause，条款见 THIRD_PARTY_NOTICES.md。

Copyright (c) Mullvad VPN AB. All rights reserved.
Copyright (c) 2019 Cloudflare, Inc. All rights reserved.

修改版源码与改动记录
https://github.com/concord-net/concord/tree/1a5fa60285bc2a864a5cd539c55a81f13b31eba0/vendor/gotatun
https://github.com/concord-net/concord/blob/1a5fa60285bc2a864a5cd539c55a81f13b31eba0/vendor/PATCHES.md

同版 Concord 中适用 MPL-2.0 的公共后缀表与 Vision 代码位于 crates/group/data/public-suffix/ 和 crates/proxy/src/vless/stream.rs。

内核另嵌入经 curl 项目转换的 Mozilla CA 根证书数据，适用 MPL-2.0。以下链接提供本版数据、抽取方法、原始数据来源与许可条款。
https://curl.se/ca/cacert-2026-09-25.pem
https://curl.se/docs/caextract.html
https://www.mozilla.org/en-US/MPL/2.0/
