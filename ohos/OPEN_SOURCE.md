# 移植与依赖

se-planet 自 2026 年 12 月起独立维护鸿蒙原生界面、VPN 扩展、系统桥接与 Rust 宿主。本项目与上游作者和图标权利人没有官方隶属关系。保留原有许可和著作权声明。

| 组件 | 来源与处理 |
| --- | --- |
| FlClash | [上游源码与说明](https://github.com/concord-net/FlClash/tree/dc3f620159197a3bfeb99f6d70185266d314de42)。保留原始说明与许可，应用标志及启动图为本项目自绘，保留 [GPL v3 全文](../LICENSE)。 |
| Concord | [固定源码](https://github.com/concord-net/concord/tree/1a5fa60285bc2a864a5cd539c55a81f13b31eba0)，GPL-3.0-or-later。通过[补丁](../tools/harmony/concord.patch)适配虚拟网卡、网络保护、计时器、应用归属和退出流程。 |
| 图标与依赖 | [图标来源与许可](entry/src/main/resources/rawfile/ICON_NOTICES.txt)和[移植声明](entry/src/main/resources/rawfile/HARMONY_NOTICES.md)。构建使用上游修改过的 gotatun，保留其 MPL-2.0 和其他组件声明。 |
| 打包 | 构建时校验上游许可、生成依赖清单并保留[补充声明](../tools/harmony/license_supplement.txt)。应用内可在「关于 → 开源许可与致谢」离线查阅。 |

稳定版补丁 SHA-256 为 `7118598a5b3ecec792c5cac7236615cc2c9df282f2ae323cb72a091d09dfddba`。第三方名称用于辨识对应产品，应用列表只使用本机提供的图标或通用图形。源码无担保，正式安装包需另行完成分发审查。

## 对应源码与补充说明

- 发行构建的依赖图含正常依赖和构建依赖。根据 Cargo.lock 逐包校验了 410 个 registry 归档，另外 38 项为工程和 vendor 包。构建依赖计入可重建材料，不能据此认定每项都链接进了程序。
- 19 个发布包缺少顶层独立许可文件，按[补充清单](../tools/harmony/license_supplement.txt)核对了 19 个发布归档和 21 个固定来源的许可文件，去重后共 15 份原文。原始名称、版权行、替代依据与不确定项保留。对修改过的 gotatun 要同时查看固定 Concord 中的 vendor/PATCHES.md、vendor/gotatun 及本项目的补丁。
- [公共后缀数据](https://github.com/publicsuffix/list/tree/3955e3ec29b94c3cca7bd4509c5f14a7c0959e26)及 Vision 源文件在固定 Concord 的 crates/group/data/public-suffix 和 crates/proxy/src/vless/stream.rs。Mozilla [原始证书数据](https://github.com/mozilla-firefox/firefox/blob/f6dd0159931e536991eaaa02d839bdffb92c3f22/security/nss/lib/ckfw/builtins/certdata.txt)的 SHA-256 与 [curl 证书包](https://curl.se/ca/cacert-2026-09-25.pem)文件头一致。另附[相同版本号的转换脚本](https://github.com/curl/curl/blob/0ada20387c31c638cfd7f6b4ae7e5cab5b318caf/scripts/mk-ca-bundle.pl)。保留 [MPL 2.0](https://www.mozilla.org/en-US/MPL/2.0/) 对应源码及原声明。
- 最终链接依据包括 flcore 的 build.rs、Rust 标准库逐文件声明和 SDK 所附 LLVM NOTICE。内置 [DB-IP IP to Country Lite](https://db-ip.com/db/download/ip-to-country-lite)（2026 年 12 月，MMDB），由 [DB-IP](https://db-ip.com/) 依据 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) 提供，原始数据仅解压，未经修改。用户手动更新时改用 [MetaCubeX 在线数据](https://github.com/MetaCubeX/meta-rules-dat)，本包不分发该数据库。软件许可不替代第三方数据及名称的授权。
- 对应源码附件应与 HAP 同版。包含公开客户端、构建脚本、补丁、上游快照、依赖归档和声明。构建还需要工具链与外部下载，详见[构建和安装](../BUILDING.md)。
