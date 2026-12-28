# 从公开源码构建

目标为 HarmonyOS 7 ARM64。验证环境为 Apple Silicon、DevEco Studio 26.0.1 和 SDK 26.0.1.130。准备 Xcode Command Line Tools、原生 SDK、Git、Python 3.11 或更高版本、rsync、curl、rustup 和 Node.js 24。首次构建需要下载上游材料与构建依赖。

在公开仓库根目录运行。准备目录必须尚不存在，脚本会在该目录生成临时工作树。该工作树仅用于构建，修改与提交请在公开仓库进行。

```bash
shasum -a 256 -c SOURCE.sha256
node --experimental-strip-types --test tools/harmony/*.test.mjs
python3 -B -m unittest discover -s tools/harmony
rustup toolchain install 1.100.0 --profile minimal --target aarch64-unknown-linux-ohos
python3 prepare.py ../flclash-build
cd ../flclash-build
bash tools/harmony/build.sh
```

构建脚本默认使用本机的 DevEco Studio。可通过 IDE 环境变量指定其 Contents 目录。构建后在 dist/harmony 查看未签名的 HAP 与摘要，使用开发者自己的证书和匹配的设备授权签名。证书不匹配时请停止升级，避免丢失已有数据。

prepare.py 按固定提交读取 FlClash 上游的许可、说明及 Concord。内置 DB-IP Lite 来自本仓库 tools/harmony/data，构建时解压并核对原始数据的 SHA-256。可用 `--source` 指定本地包含对应 Git 对象和 concord 子模块的检出目录。上游 README 保存在构建目录中。原始子模块不写入补丁，构建在缓存副本中应用改动。

本次提供稳定内核路径，双内核切换和专项实验包不在此版本的验证范围内。生成许可清单和校验安装包属于构建的一部分。

## 发行前检查

正式构建请使用上方完整命令。构建时会将 Rust、C 和 C++ 的源文件位置映射到通用目录，再逐项检查 HAP 是否含本机路径。即使剥离了调试符号，编译器仍可能把路径留在错误消息中。若遇到「Local build path」，请用全新的 FLOW_BUILD_DIR 重新构建，避免复用旧内核。构建缓存及 Cargo 目录建议使用不含空格的路径。

发布前请解压核对应用标识、版本、权限、原生库和内置声明。下载摘要以未签名原件为准。真机验证请另签本机副本，分别检查全新安装、保留数据升级和 VPN 连接。不要发布开发者个人调试签名或设备授权。

Release 构建会先清理临时工程的 Hvigor 中间文件，再生成资源索引和 ArkTS 字节码。移动原生构建缓存后请使用新的 FLOW_BUILD_DIR，避免沿用其他目录的 CMakeCache。

## 构建完成后

在 dist/harmony 中找到 arm64-unsigned.hap，按[签名与安装教程](INSTALL.md)为自己的设备签名。自行构建的文件可能因工具链和打包时间不同而产生不同的摘要。

如果下载了发布页提供的完整源码包，解压后进入 source 目录执行上面的步骤。相邻的 materials 目录包含对应的上游归档、依赖、许可和来源记录，详见其中的 README.md。构建仍需本机 SDK 和依赖下载。
