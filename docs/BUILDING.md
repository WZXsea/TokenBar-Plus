# 构建与验证

本文介绍 macOS 14 及以上系统的构建流程。Windows x64 的开发环境、安装器与 WebView2 验收见 [Windows 指南](../Windows/README.md)。请从仓库根目录执行以下命令。

## 标准构建

准备支持 Swift 6.2 或更高版本的 Xcode，以及 Rust stable / Cargo。

```bash
git clone https://github.com/WZXsea/TokenBar-Plus.git
cd TokenBar-Plus
swift build
cargo test --manifest-path Helper/Cargo.toml --locked
./Scripts/package_app.sh
```

生成的 `TokenBar.app` 位于仓库根目录，包含 Helper、SwiftPM 界面资源、WorkBuddy 页面读取脚本和第三方许可证。运行 `bash Scripts/install_app.sh` 后用 `open -a /Applications/TokenBar.app` 启动。应用沿用 TokenBar 的名称和 bundle ID。

`package_app.sh` 默认创建当前主机架构的开发构建。Intel 主机安装 `aarch64-apple-darwin` Rust 目标后，可以设置 `TOKENBAR_MACOS_ARCH=arm64` 交叉编译 Apple Silicon 应用。正式对外分发使用 `Scripts/release_app.sh`，需配置 Developer ID 和 Apple 公证。两种打包方式都通过 [资源复制脚本](../Scripts/copy_swift_resources.sh) 放入界面及核心资源包。

## 双端开发构建

[GitHub Actions](../.github/workflows/build.yml) 分别执行 Linux 共享组件检查、macOS 测试与打包、Windows 原生验证及 Windows 安装器验证。开发分支首次执行时，macOS 作业在 Intel 主机运行测试并交叉编译 arm64，在打包后检查两个可执行文件的架构、签名和脚本内容。重新运行时使用原生 Apple Silicon 主机。开发包的版本来自 `Windows/package.json`，按提交 SHA 区分各次归档。

本机验证积分跨进程计算时，先构建 Helper，再显式指定本次要验证的程序。JS 样本覆盖余额和账单分页，Swift 测试另外检查缺页、换号及同一时刻的记录。

```bash
cargo build --manifest-path Helper/Cargo.toml --bin tokenbar-helper --locked
TOKENBAR_TEST_HELPER="$PWD/Helper/target/debug/tokenbar-helper" swift test
node Tests/PortalFixtures/workbuddy-ledger.cjs
```

## 更新检查与发行标签

macOS 客户端通过本仓库的 GitHub Releases 检查更新，包含标记为预发布的 Plus 版本。弹窗从对应发布正文读取更新说明，下载按钮优先打开适配当前 Mac 的 DMG。

为尚未打 Git 标签的新版本打包时，传入即将发布的完整标签，例如 `TOKENBAR_RELEASE_TAG=v0.1.2-plus.1 ./Scripts/package_app.sh`。两个 macOS 打包脚本都会在签名前写入 `TokenBarReleaseTag`。GitHub 标签任务自动采用该次标签，本地开发构建采用当前提交最近的发行标签。无 Git 元数据的源码包使用 `Resources/Info.plist` 中的标签。

## DMG 拖拽安装界面

`Scripts/build_dmg.py` 将现有应用包封装为带中文背景的安装磁盘。打开 DMG 后，左侧为 TokenBar，右侧为指向 `/Applications` 的“应用程序”入口，用户拖动应用即可安装。打包保留输入应用的内容与签名方式；预览版使用 ad-hoc 签名，Apple 公证待完成。

先完成应用打包，再使用 Python 3.10+ 创建独立工具环境并生成 DMG：

```bash
python3 -m venv .build/dmg-tools
.build/dmg-tools/bin/python -m pip install -r Scripts/requirements-dmg.txt
mkdir -p dist
.build/dmg-tools/bin/python Scripts/build_dmg.py \
  --app TokenBar.app \
  --background Resources/Installer/background.png \
  --output dist/TokenBar-Plus-v0.1.2-plus.1-macos-arm64.dmg
```

`--app` 也可指向其他已打包的应用路径。上述输出文件名对应本次 Apple Silicon 预览版，其他构建应按实际版本与架构命名。`Scripts/requirements-dmg.txt` 锁定 DMG 工具依赖；背景图片随源码保存，窗口布局由脚本生成。

背景使用 AppKit 绘制，可通过 `swift Scripts/render_installer_background.swift Resources/Installer/background.png` 重新生成。窗口保留额外高度，以容纳 Finder 的标签栏与路径栏。打包脚本验证输入及复制后的应用签名，再校验生成的 DMG。

分发前挂载 DMG，核对安装窗口、应用签名与架构，并为实际上传文件生成校验值：

```bash
hdiutil verify dist/TokenBar-Plus-v0.1.2-plus.1-macos-arm64.dmg
shasum -a 256 dist/TokenBar-Plus-v0.1.2-plus.1-macos-arm64.dmg
```

本次预览版的标签为 `v0.1.2-plus.1`，应用内版本为 `0.1.2`、构建号 `3`。DMG 与 ZIP 使用各自的版本化文件名，共同列入 `SHA256SUMS.txt`；历史标签与资产保留。发行内容与适用范围见[本版说明](releases/v0.1.2-plus.1.md)。

## 常驻 helper 与开发覆盖

默认捆绑 helper 通过 `serve` 命令接收逐行 JSON 参数数组，复用当前进程中的文件解析缓存。常规快照与历史查询使用独立通道；后者继续执行一次性 CLI，查询较长历史时也能保留常规刷新响应。

缓存估算预算为 64 MiB、最多 4,096 项、30 分钟过期，近期访问条目受保护。日期、价格和子会话归属每次请求重新计算。停止服务会回收空闲或活动 worker，后续请求可重建；取消、超时、EOF 及崩溃恢复均有回归覆盖。

通过显式 `helperURL` 或 `TOKENBAR_HELPER_PATH` 指定自定义 helper 时，默认使用原有一次性 CLI；开发者可显式注入 `PersistentActivityHelperRunner` 测试 `serve` 协议。常驻 worker 默认设置 `RAYON_NUM_THREADS=2`，显式传入的同名环境变量继续优先。统计时区变化会通过环境变更重建 worker。

## Command Line Tools 的兼容构建

本机验证环境为 Apple Swift 6.4、Command Line Tools，并同时安装了 macOS 26.5 和 27.0 SDK。默认 27.0 SDK 的 SwiftUI 宏组件在该环境中缺失，以下命令显式选择已安装的 26.5 SDK 与 native 构建引擎。

先核对本机路径：

```bash
swift --version
ls /Library/Developer/CommandLineTools/SDKs
```

在具备相同 SDK 的机器上，可用：

```bash
swift build --build-system native \
  --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
```

打包脚本内部也会调用 Swift。以下包装函数仅在当前 Bash 会话中添加相同参数：

```bash
bash <<'SH'
set -euo pipefail
swift() {
  command swift "$@" --build-system native \
    --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
}
export -f swift
./Scripts/package_app.sh
SH
```

这些路径对应本机验证环境；使用完整 Xcode 的环境优先采用标准构建命令。native 构建引擎在 Swift 6.4 中已标记为 deprecated，此处用于兼容上述 CLT 环境。

## 本机安装与应用副本

打包完成后运行 `bash Scripts/install_app.sh`。安装脚本保留 `/Applications/TokenBar.app` 的外层目录，替换完整 `Contents`，验证代码签名与可执行文件后，将构建副本和上一版本保存为 `.build/install/TokenBar-current.zip` 与 `TokenBar-previous.zip`。安装验证失败时恢复上一份应用内容，用户设置保留在原位置。

完成安装后启动 `/Applications/TokenBar.app`。源码目录中的 `.app` 构建副本会移除，压缩归档可用于恢复和分发前检查。

## 测试

完整 Xcode 环境可以使用 `swift test`。上述 CLT 环境通过以下参数加载其自带的 Swift Testing：

```bash
swift test --build-system native \
  --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
  --disable-xctest --enable-swift-testing \
  -Xswiftc -F -Xswiftc /Library/Developer/CommandLineTools/Library/Developer/Frameworks \
  -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays \
  -Xswiftc -Xfrontend -Xswiftc -plugin-path \
  -Xswiftc -Xfrontend -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing \
  -Xlinker -F -Xlinker /Library/Developer/CommandLineTools/Library/Developer/Frameworks \
  -Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/Library/Developer/Frameworks

cargo test --manifest-path Helper/Cargo.toml --locked
```

2026-11-02 性能优化测试集为 Swift 43 项、Rust 25 项，包含文件缓存失效、部分 UTF-8 末行、读取失败后重试、日期与定价重算、子会话归属、额度重排、常驻进程复用、取消／超时／EOF 恢复、停止回收、旧 helper 兼容和历史查询隔离。既有额度与套餐解析、每日用量、速率、自定义计费、历史聚合及菜单栏显示回归继续保留；完整历史测试集可从提交 `05db64c` 恢复。资源采样和统计一致性结果见[性能报告](PERFORMANCE-2026-11-02.md)。Windows 客户端与自托管同步服务保留上游实现，本次改进验收范围为 macOS。

## 文档配图

首页图片由应用的 DEBUG 演示数据渲染。构建 debug 可执行文件后，例如：

```bash
TOKENBAR_DEMO_MODE=1 \
TOKENBAR_DEMO_MULTI_MODEL=1 \
TOKENBAR_DEMO_QUOTA_DAYS=1 \
TOKENBAR_DEMO_DASHBOARD_SECTIONS=speed,quota,today,activity \
TOKENBAR_RENDER_PREVIEW=/tmp/tokenbar-dashboard.png \
.build/debug/TokenBar
```

ZCode 配图额外设置 `TOKENBAR_DEMO_SCOPE=zcode TOKENBAR_DEMO_MULTI_MODEL=1`，在内存中转换合成数据来展示两类第三方模型。

生成的数据与账户、真实提示词和真实会话分离。演示值用于说明布局与交互，具体费率以设置中的规则及实际价格来源为准。

## 第三方许可证目录

`Resources/ThirdPartyLicenses.html` 收录 Helper 锁定依赖的原始许可、NOTICE 与版权文本，包含条件目标与开发依赖，作为 macOS helper 许可范围的保守超集。生成器要求 Python 3.11+，会核对 Cargo.lock、包 checksum 和每份许可源文件的 SHA-256；缺少源文件或许可时会中止。

```bash
cargo vendor --manifest-path Helper/Cargo.toml --locked /tmp/tokenbar-vendor
python3.11 Scripts/generate_locked_licenses.py --vendor /tmp/tokenbar-vendor
```

`Scripts/generate_licenses.sh` 保留上游的 cargo-about 流程。当前目录可通过上述锁定依赖生成器复现；多许可依赖会明确列出所选择的宽松许可，同时保留随包提供的原文与署名。
