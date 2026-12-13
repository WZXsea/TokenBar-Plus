<p align="center">
  <img src="Resources/AppIcon-1024.png" width="96" height="96" alt="TokenBar 图标">
</p>

<h1 align="center">TokenBar Plus</h1>

<p align="center">在 macOS 菜单栏和 Windows 任务栏查看用量、额度与生成速度</p>

<p align="center">
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-2ea44f"></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111111?logo=apple">
  <img alt="Apple Silicon 已验证" src="https://img.shields.io/badge/Apple_Silicon-已验证-007AFF">
  <img alt="Windows x64 开发版" src="https://img.shields.io/badge/Windows_x64-开发版-2167AC">
</p>

TokenBar Plus 是 [WZXsea](https://github.com/WZXsea) 基于 [wuruoye / TokenBar](https://github.com/wuruoye/TokenBar) 制作的独立改进版本。原作者 wuruoye 提供了原生菜单栏应用、任务栏集成、多平台额度查询、本地日志解析与用量统计等基础能力。本仓库在此基础上增加中文界面、速度可视化、布局定制及统计交互改进。

衍生基点为上游提交 [`e1b7434`](https://github.com/wuruoye/TokenBar/commit/e1b743466705a497a19149c9af5a7f465e47e902)。项目沿用 [MIT 许可证](LICENSE)，保留原作者版权声明。来源与改进范围见 [上游说明](docs/UPSTREAM.md)，原版完整文档见 [README.upstream.md](README.upstream.md)。

## 试用 Windows x64 开发版

在 [桌面端构建记录](https://github.com/WZXsea/TokenBar-Plus/actions/workflows/build.yml) 选择 `codex/windows-parity` 分支中检查通过的提交，登录 GitHub 后下载对应的 `TokenBar-Windows-x64-…`。解压后用 PowerShell 的 `Get-FileHash` 对照随包的 `SHA256SUMS.txt`，再运行以 `_x64-setup.exe` 结尾的安装器。测试包保留七天，正式版本另见 [Releases](https://github.com/WZXsea/TokenBar-Plus/releases)。

在任务栏点击平台可打开详情，再点同一平台即可收起。空间不足时可从托盘打开。首次启用 ZCode 或 WorkBuddy 时，若未自动发现本机记录，请在设置里勾选对应平台并检查数据目录。有关目录、安装、旧设置迁移和验收范围，见 [Windows 指南](Windows/README.md)。

## 界面预览

以下图片使用程序生成的示例数据，展示布局与交互状态。图中的账户额度、模型速度、会话与金额均为演示内容。

<p align="center">
  <img src="docs/images/plus-dashboard.png" width="440" alt="TokenBar Plus 中文面板：模型生成速度、分日额度和今日用量">
</p>

## 改进内容

| 范围 | 本版本的改进 |
| --- | --- |
| 中文界面 | 常用面板、设置、额度及请求详情使用中文，压缩重复说明与区块空隙。 |
| 生成速度 | 独立的大字号速度区块；默认展示主智能体，可切换主、子或全部样本；按模型筛选；带坐标轴、平滑曲线和模型配色的历史采样图。 |
| 菜单栏 | 自选两项摘要指标；多模型速率数字缓慢轮播，沿用模型配色；小型速度曲线通过颜色呈现活跃和低速状态。 |
| 套餐识别 | 根据服务返回的套餐标识显示徽标；PRO 使用金色皇冠文字标识，PLUS 使用普通标签。 |
| 面板布局 | 自选显示区块及上下顺序，记忆统计可按需展示。 |
| 环形额度表盘 | 外环按日期展示本周期已用周额度，内环显示 5 小时窗口用量（如有）；指针标出周额度匀速基准，可按工作日计算。 |
| 重置统计 | 在额度区块汇总重置以来的 Token、估算费用、会话数和轮数；额外重置可展开查看记录。 |
| 使用记录 | 周、月、年切换；按模型堆叠 Token 用量，配色与速率图一致；图例显示 Token 占比，悬停或点击柱体查看日期明细。 |
| 最近会话 | 默认最多显示 3 条，可选 3／5／10 条；每条一行，超出部分进入“更多会话”子菜单。 |
| 模型价格 | 按平台、模型和服务档位编辑单价，用于本地费用估算。 |
| 刷新频率 | 提供秒级与分钟级选项；静止 60 秒后，刷新间隔延长至至少 5 分钟，新会话记录通过文件事件唤醒。 |
| 请求详情 | 补充响应消息解析、内容加载状态与重试入口，改善提示词及输出的展示。 |
| ZCode 接入 | 独立平台面板，按实际模型统计用量、速率和历史；支持为第三方模型设置自定义单价。 |
| WorkBuddy 接入 | 按模型统计桌面端本地用量和速率，连接官网后查看账户积分。 |
| 软件更新 | 默认自动检查 GitHub 上的新版本，发现更新时显示说明和下载入口。 |

### WorkBuddy 桌面端

安装并使用 WorkBuddy 后，打开 TokenBar 的 WorkBuddy 标签即可查看本机模型调用。TokenBar 在调用结束后更新曲线，按输出 token（含推理）除以扣除首 token 等待后的时长计算生成速率，并按模型统计。适配已在 macOS 的 WorkBuddy 5.13.0 上核对。

首次查看账户积分时，在积分栏点击「连接 WorkBuddy 官网」，登录后关闭账户窗口。TokenBar 使用官网会话刷新总余额、积分分组及页面提供的刷新或到期时间。Windows 将官网会话保存在专用的 WebView2 用户目录中，账户积分及账单留在本机。

开发版的上仓表示剩余积分，下仓表示按统计时区归日的今日官网扣费。颜色按可核实的来源分配。点击余额可原位切换来源和占比，轻点沙漏可让沙面抖动。只有同一账户、同一天的完整账单新增扣费与余额降幅吻合时才会落沙。七日记录用「部分」或星号标明覆盖不全的日期，用「—」表示缺少账单。

### ZCode 与第三方模型

ZCode 显示为独立平台，可在“设置 → 显示 ZCode”中切换。统计读取本机 ZCode 会话数据库与历史日志，涵盖在 ZCode 中接入的各类模型；速率区块沿用模型筛选，今日用量与周、月、年记录按 ZCode 来源汇总。模型价格设置中选择 ZCode 和实际模型 ID，即可为自建网关或第三方服务设置单价。

| 项目 | 数据口径 |
| --- | --- |
| Token | 按实际模型与提供方读取请求用量，缓存输入与推理输出归入独立分项。 |
| 响应速率 | 输出（含推理）Token ÷ 单次模型请求总耗时，包含首 Token 等待；工具执行时间独立。各模型采用同一口径。 |
| 历史记录 | 数据库记录优先，旧版日志补齐较早历史，同一请求按时间与用量匹配去重。 |
| 费用 | 按可用模型费率或自定义单价估算，价格缺失时显示待定。 |
| 额度 | 当前 ZCode 接入覆盖本地用量；第三方服务的剩余额度需对应提供方接口。 |
| 会话打开 | 点击最近会话打开 ZCode 应用，悬停可查看本地请求详情。 |

<p align="center">
  <img src="docs/images/plus-zcode.png" width="440" alt="ZCode 第三方模型示例：按 Gemini 与 GPT 模型区分响应速率，展示今日用量和历史记录">
</p>

默认数据位于 `~/.zcode/cli`；同时识别 `ZCODE_DATA_BASE_DIR` 与 `~/.zcode/v2/setting.json` 的 `dataBaseDir` 配置，它们表示包含 `.zcode` 的基目录。首次读取历史日志的耗时随日志体积变化，后续刷新复用本机元数据缓存。ZCode 数据格式的依据为已安装的 3.15.3 版本；模型用量与远端套餐的区别参见 [ZCode 官方使用统计说明](https://zcode.z.ai/cn/docs/usage-stats)。

### 最新迭代：2026-11-02

常规刷新改用常驻 helper，在内存中复用未变化文件的解析结果。文件事件和计时器共用自动刷新任务，扫描期间的连续写入会合并到后续刷新，慢扫描后保留等待；手动刷新与真正空闲后的唤醒继续立即执行。历史与指定日期查询使用独立进程，额度查询在计时器重排期间也可继续完成。1 秒选项与静止 60 秒后的 5 分钟后台节流继续保留。

在 Apple M4、16 GiB 开发机的固定输入测试中，热刷新中位耗时从 2.58 秒降到 0.278 秒；35 秒实际应用采样的合计 CPU 均值从约 153% 降到 35%。平均 RSS 从约 404 MiB 增至 422 MiB，峰值 RSS 从约 632 MiB 降至 563 MiB；首轮建立缓存约需 4.05 秒。数据范围、追加负载、统计一致性及进程恢复验证见[性能报告](docs/PERFORMANCE-2026-11-02.md)。

菜单栏“最近生成速率”采用主智能体各模型最近的独立贡献样本；主、子智能体分别取样，同轮同智能体的多次调用可能已被来源合并。面板可切换“主 / 子 / 全部”，悬停显示样本角色；“今日全体均速”沿用包含主、子的按耗时加权统计。多个主会话按模型展示各自最近值和采样时间。多模型时，数字稳定停留 3 秒，再以约 1.5 秒横向滑动切换；数字颜色与对应模型的面板曲线一致；模型名称保留在悬停提示中。鼠标悬停暂停轮播，在速率行左右滚动可手动切换。其他指标和小曲线保持固定，空闲时保留最近采样值。悬停分别显示各模型最后一次速率与采样时间。[数字轮播演示](docs/images/plus-speed-carousel.gif)使用合成数据展示切换效果。大图和菜单栏小图依据各模型的常见采样范围选择纵轴，超过显示范围的值用顶部箭头标记，悬停或菜单栏提示保留真实值；模型差异与少量样本也有独立处理。[合成异常高值示例](docs/images/plus-speed-outlier.png)展示了原始峰值 40,000 tok/s 下的常规速率曲线。

本机安装可使用 `bash Scripts/install_app.sh`，应用安装于 `/Applications/TokenBar.app`，构建副本与回退版本以 ZIP 存放于 `.build/install/`。安装后源码目录中的 `.app` 副本会移除，系统保留单一应用入口。

### 后台刷新与缓存

常驻解析默认使用两个 Rayon 线程。文件解析缓存仅驻留进程内存，估算预算为 64 MiB、最多 4,096 项，30 分钟过期；文件变化时重新解析对应文件，近期访问条目受保护。标题、预览和源路径随解析进程退出释放，快照继续按原有规则脱敏落盘。

最近会话按行比较更新，历史会话查询缓存最多保留 16 组，并依据访问顺序淘汰较早条目。价格目录共用下载、缓存和重试逻辑，同时保留各提供方的数据校验；未读任务监测根据文件变更信息复用解析结果。停止应用会回收常驻 worker，取消、超时、EOF 和 worker 崩溃后均可重新建立进程；开发用旧 helper 路径覆盖继续沿用一次性 CLI。

### 环形额度表盘

表盘有周额度时，外环按日期分色展示本周期已用量，记录开始前的累计用量归入「未分日」。指针标示截至本次采样的预期用量，旁边显示实际用量相对匀速基准超前或节余多少个百分点。服务同时提供 5 小时额度时，可从内环查看该窗口的已用比例。

在「设置 → 额度」可以按工作日计算每周匀速基准，并调整指针样式、位置和线条。

<p align="center">
  <img src="docs/images/quota-pace-swallow.png" width="440" alt="环形额度表示例：分日周额度、5 小时窗口和折纸燕指针">
</p>

### 套餐与速率状态

额度标题旁展示服务端返回的套餐类型。PRO 使用金色渐变皇冠徽标，保留清晰的 `PRO` 字样；PLUS 使用简洁的中性色标签。额度行跟随实际返回的窗口：Pro 只返回周额度时显示周额度，Plus 返回 5 小时窗口时同时展示。

| PRO 示例 | PLUS 示例 |
| --- | --- |
| ![PRO 金色徽标与每周额度](docs/images/plus-plan-pro.png) | ![PLUS 普通标签与五小时额度](docs/images/plus-plan-plus.png) |

菜单栏根据最近 60 秒内该平台的有效主智能体速率样本判断活跃状态，子智能体更新保留主速率原有的活动截止时间。小折线在活跃且速度达到 20 tok/s 时显示绿色，低于 20 tok/s 时显示红色，空闲时恢复系统普通颜色。速率数字沿用对应模型的配色，空闲时保留最近采样值；历史曲线与今日平均值保留统计值。有效速率缺失时使用普通颜色。

### 使用记录

<p align="center">
  <img src="docs/images/plus-history.png" width="640" alt="使用记录示例：周、月、年切换，带用量坐标轴与稀疏日期标注">
</p>

周视图按日展示近 7 天，月视图按日展示近 30 天，年视图按月汇总近 12 个月。每根柱体按模型堆叠，图例展示所选时段的 Token 占比；悬停显示日期总用量、费用、轮数与模型明细，点击柱体可固定日期，再次点击恢复。点击模型图例可隐藏或恢复对应模型，柱体以约 0.4 秒平滑重堆叠，纵轴、可见 Token 总量和占比同步调整；启用系统“减弱动态效果”后即时切换。隐藏模型仍保留在图例中，图例支持左右滚动查看更多模型。较早缺少模型归属的用量标为“未分类”。首次打开年视图会按需扫描本机历史日志；在开发机的实际验证中约需 12 秒，耗时随日志量、磁盘与缓存状态变化。年视图在当前进程内复用约 5 分钟缓存，后续更新合并近期数据；这一扩展历史来自本机。

### 布局与显示设置

在 macOS 按 `⌘,` 打开双栏设置，用 `⌘F` 搜索板块、控件或皮肤名称。左侧选择「外观」后，点击预览卡片即可换肤。「外观偏好」可设置浅色与深色模式各自的皮肤、背景纹理和紧凑布局。选择经典毛玻璃后还可调整玻璃背景不透明度和经典主题颜色。

点击菜单栏时，整块面板从所点位置放大展开。切换平台、刷新和点击沙漏都不会重播这段动画。开启系统「减弱动态效果」后直接显示。菜单布局仍可独立设置。详见[皮肤列表、升级规则与扩展方式](docs/THEMES.md)。

### 模型价格

<p align="center">
  <img src="docs/images/plus-pricing.png" width="640" alt="模型价格设置示例：按模型和服务档位编辑每百万 Token 的美元单价">
</p>

价格单位为 **美元／百万 Token**。自定义单价用于对应模型的本地估算，便于适配自建网关或实际计费方案。界面中的估算金额与服务商账单具有不同的数据来源，应结合实际账单核对。

## 在 macOS 上安装

GitHub 预览版 [v0.1.2-plus.1](https://github.com/WZXsea/TokenBar-Plus/releases/tag/v0.1.2-plus.1)适用于 macOS 14+、Apple Silicon（M 系列芯片）。首选 [DMG 安装器](https://github.com/WZXsea/TokenBar-Plus/releases/download/v0.1.2-plus.1/TokenBar-Plus-v0.1.2-plus.1-macos-arm64.dmg)，也可下载 [ZIP 压缩包](https://github.com/WZXsea/TokenBar-Plus/releases/download/v0.1.2-plus.1/TokenBar-Plus-v0.1.2-plus.1-macos-arm64.zip)和 [SHA256SUMS.txt 校验文件](https://github.com/WZXsea/TokenBar-Plus/releases/download/v0.1.2-plus.1/SHA256SUMS.txt)。更早版本见 [GitHub Releases](https://github.com/WZXsea/TokenBar-Plus/releases)。

打开 DMG，在安装窗口中将左侧 `TokenBar` 拖到右侧“应用程序”入口，再从“应用程序”启动 TokenBar，最后推出安装磁盘。已有用户先退出 TokenBar，再替换原应用，原有设置继续沿用。选择 ZIP 时，解压后将 `TokenBar.app` 拖入“应用程序”文件夹。

<p align="center">
  <img src="docs/images/plus-installer.png" width="680" alt="TokenBar Plus DMG 安装窗口：将左侧应用拖到右侧应用程序入口">
</p>

DMG 与应用采用 ad-hoc 签名，Apple 公证状态为待完成；首次打开遇到系统拦截时，可在“系统设置 → 隐私与安全性”中核对应用来源后选择“仍要打开”。版本内容、校验方法及安装细节见[发布说明](docs/releases/v0.1.2-plus.1.md)。

从此前公开的 Plus 版本升级时，先下载本版并手动替换。安装本版后，TokenBar 默认在运行时自动检查后续版本，发现更新时弹出发行说明和下载入口，下载后按上述步骤替换应用。可在「设置 → 软件更新」关闭自动检查，或点击「检查更新」立即查询。

也可以[下载源码 ZIP](https://github.com/WZXsea/TokenBar-Plus/archive/refs/heads/main.zip)，或按下方命令克隆构建。当前本机构建验证覆盖 Apple Silicon。

```bash
git clone https://github.com/WZXsea/TokenBar-Plus.git
cd TokenBar-Plus
./Scripts/package_app.sh
bash Scripts/install_app.sh
```

1. 安装脚本完成后启动“应用程序”中的 TokenBar，在菜单栏打开面板。
2. 在“设置”中调整显示区块、顺序、摘要指标、刷新频率和模型价格。
3. 保持所用客户端已登录并产生本地会话记录，以便读取额度和用量。

常用快捷键：`⌘R` 刷新、`⌘,` 设置、`⌘Q` 退出。

两端都支持 Codex、Claude Code、Grok Build、Antigravity、ZCode 与 WorkBuddy。macOS 保留 SwiftUI 和 AppKit，Windows 使用 Tauri、WebView2 与 Win32。两端共用 Rust 用量解析、积分计算、官网页面读取脚本和 Box2D 沙漏物理引擎。生成速度使用同一组[固定样本](Tests/ParityFixtures)进行对照。本项目独立维护，属于第三方工具。

## 统计口径

- **速度**：依据本地日志中的输出、推理 Token 和活跃模型请求时长计算。它体现可取得时间数据的请求吞吐量；工具调用、日志写入节奏及不同模型的记录方式会影响采样。
- **额度**：来自客户端或服务端返回的额度快照。今日与昨日分色依据持续记录的额度增量；启动前的使用可能归入更早或未归属部分，观测覆盖较短时以部分统计标识。Token 数量与额度百分比各按自身来源统计。
- **费用**：为 Token 用量结合可用价格表得到的估算；自定义价格可以调整估算口径。模型、服务档位、缓存和长上下文条件可能影响价格。
- **刷新**：会话活跃时采用所选间隔，实际更新速度受扫描耗时和合并调度影响；会话静止 60 秒后，后台刷新间隔至少为 5 分钟。系统文件事件与计时器共用自动刷新任务，常规扫描按顺序执行；手动刷新与空闲唤醒继续立即执行，额度查询并行处理并保留独立节流。
- **隐私**：会话与请求详情从本机日志读取。上游提供可选的自托管同步能力；扩展年视图使用本机历史。价格目录、额度查询及已启用的同步各自涉及相应网络请求，详见[上游隐私说明](README.upstream.md#privacy)。

## 构建与验证

需要 Swift 6.2 或更高版本，以及带 Cargo 的稳定版 Rust 工具链。`Scripts/package_app.sh` 构建 Swift 应用与 Rust helper，并生成当前机器架构的 `TokenBar.app`。

默认生成的应用采用 ad-hoc 签名，GitHub 提供相同签名方式的预览构建。Developer ID 签名与 Apple 公证的正式分发流程由 `Scripts/release_app.sh` 提供。较新 Command Line Tools 与 SDK 的适配方法、验证命令及发布流程见 [构建说明](docs/BUILDING.md)。原项目的完整统计、同步与架构说明保留在 [上游 README](README.upstream.md)。

## 来源与许可

- 原项目：[wuruoye / TokenBar](https://github.com/wuruoye/TokenBar)，原作者 **wuruoye**。
- 改进维护：[WZXsea / TokenBar-Plus](https://github.com/WZXsea/TokenBar-Plus)。
- 项目许可证：[MIT](LICENSE)，衍生来源与归属见 [UPSTREAM.md](docs/UPSTREAM.md)。
- 依赖与第三方许可：[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)、[Rust 依赖许可明细](Resources/ThirdPartyLicenses.html)。

感谢原作者开放源码。欢迎通过 Issue 提交复现步骤、版本及示例截图；涉及请求内容或账户信息时，请先替换为示例数据。
