## 在 Windows x64 上试用 TokenBar Plus

Windows 客户端使用 Win32 任务栏和托盘、Tauri 2、TypeScript 与 WebView2。目标系统为 Windows 10 和 Windows 11 x64。开发版在 GitHub 托管的 Windows 环境构建，个人桌面的缩放、任务栏布局和第三方工具组合仍需单独验证。

1. 打开[桌面端构建](https://github.com/WZXsea/TokenBar-Plus/actions/workflows/build.yml)，选择检查通过的开发提交。核对 Windows、macOS 和原生测试报告名称中的提交号。
2. 登录 GitHub，下载并解压 `TokenBar-Windows-x64-<提交号>`。在解压目录执行以下命令，逐字核对安装器的 SHA-256。

   ~~~powershell
   Get-FileHash -Algorithm SHA256 -Path .\*_x64-setup.exe
   Get-Content .\SHA256SUMS.txt
   ~~~

3. 运行安装器，为当前用户安装。首次安装需有 Microsoft Edge WebView2 Runtime。缺少运行时，安装器可能需要联网获取。开发构建未进行 Windows 代码签名，测试归档保留七天。
4. 从托盘右键菜单打开设置，选择平台、任务栏上下两行读数、统计时区、刷新间隔和面板区块。勾选开机启动后，登录系统时应用会在后台启动。

### 任务栏、托盘与快捷键

- 点击任务栏的一列可在对应位置打开面板。再点同一列收起，点其他列切换平台。关闭窗口或在外部点击会隐藏面板，固定后可保留。托盘提供打开、刷新、设置和退出。按 `Ctrl+R` 刷新，按 `Ctrl+,` 打开设置，按 `Esc` 返回上一层或隐藏面板。
- 默认显示今日 Token 与本周剩余，WorkBuddy 默认显示积分与速率。可改为时段额度、今日费用或其他可用指标，也可隐藏一行。多模型速率每三秒切换，悬停暂停，滚轮切换。活跃判断依据主智能体最近的有效速率，空闲后恢复中性色。未能核实当前账户的未读数时隐藏角标。
- 程序在主任务栏寻找空位。空间变小时先收起小曲线，再优先保留最近活跃的平台。没有可用位置时仍可从托盘打开，设置页会显示任务栏状态。程序综合辅助功能边界和原生子窗口位置避让邻近窗口，不主动移动或缩小其他应用的窗口。

### 设置与外观

点击齿轮、使用托盘菜单或按 `Ctrl+,` 打开设置。工作区允许时窗口展开为左侧搜索和分类、右侧编辑。返回、隐藏或从任务栏切换平台时恢复面板尺寸和位置。窄屏仍可搜索并展开各组。

「外观」展示 [11 款内置皮肤](../docs/THEMES.md)。选中后立即应用并单独保存。其他表单内容在点击「保存设置」后生效。Windows 经典皮肤沿用原来的窗口材质。面板入场动画遵循系统的减弱动态效果偏好。

### 对照六个平台的用量

| 平台 | 数据目录和打开方式 |
| --- | --- |
| Codex | `CODEX_HOME`，默认 `%USERPROFILE%\.codex`。会话链接打开对应桌面任务。实时额度需要 Windows 版 `codex.exe`，可在设置中指定。 |
| Claude Code | `CLAUDE_CONFIG_DIR`，默认 `%USERPROFILE%\.claude`。从会话进入客户端本地会话列表。 |
| Grok Build | `GROK_HOME`，默认 `%USERPROFILE%\.grok`。复制会话 ID 后可供 CLI 恢复。 |
| Antigravity | `ANTIGRAVITY_HOME`，默认 `%USERPROFILE%\.gemini\antigravity`。支持从带有工作区记录的会话打开目录。 |
| ZCode | `ZCODE_DATA_BASE_DIR` 应指向包含 `.zcode` 的上级目录。统计合并本机 SQLite 和历史日志。会话按钮打开 ZCode。 |
| WorkBuddy | `WORKBUDDY_CONFIG_DIR`，默认 `%USERPROFILE%\.workbuddy`。会话按钮打开 WorkBuddy。官网积分需单独连接。 |

自定义目录优先。WSL 数据须放在 Windows 可访问的路径。默认按 UTC 归日，也可改用本机时区。日统计、历史、记忆和账单使用同一选择。近 7 天、30 天和近 12 个月的图表可筛选模型，年度查询单独读取本机 366 天的数据。最近会话默认显示三条，可选 3、5 或 10 条。旧设置中的自定义数量会保留。本机请求可展开查看模型、推理强度和内容，远端会话只读。

常驻 Rust Helper 通过 `serve` 复用解析缓存。活跃刷新可设为 1、2、5、10 或 30 秒及分钟档。主智能体空闲满一分钟后，定时扫描间隔延长到至少五分钟。受支持目录中的会话写入可唤醒扫描。额度、官网账单、价格目录和远端同步各自调度，单次查询失败时保留上一份可用读数。

### WorkBuddy 账户和积分

在积分栏点击「连接 WorkBuddy 官网」，完成登录后关闭官网窗口。官网使用独立的 WebView2 用户目录。余额、来源、刷新或到期时间及七日扣费记录由两端共用的[页面读取脚本](../Sources/TokenBarCore/Portal)提取。登录过期时按提示重新连接。断开会清除本机积分缓存并回收专用浏览器目录。

上仓表示余额，下仓表示今日核实的扣费。点击总额在余额与来源占比之间切换，点击沙漏可逐次轻摇。白色引线仅在进入时依次绘制。同一账户、同一天的完整账单新增扣费与余额下降相符时才落沙。缺页、充值、跨日或旧账户回包不会触发新扣费动画。减少动态效果时保留静态显示。两端复用 [C++ 物理桥](../Sources/CWorkBuddySand)和锁定的 Box2D 版本。

### 价格、同步及本机数据

- 价格目录来自 OpenRouter 和内置报价。支持按平台、模型、服务档位覆盖单价。面板显示价格来源和更新时间，估算费用可能与实际结算有差异。缺失价格和确认免费的请求分别显示为「—」与零。
- 同步需要 HTTPS 服务地址、设备名称和访问令牌。客户端先尝试协议 v2 的增量上传、下载和删除处理，必要时兼容 v1。遇到旧修订会重试完整上传，下载失败保留旧记录。每台设备取最新快照，统计日、时区及周重置范围匹配后再合并。任务栏与面板共用「本机／全部设备」选择。切换到桌面版同步前，请停用同设备旧版 TokenBarSync 计划任务，避免重复统计。
- 同步令牌、远端缓存与 WorkBuddy 账单缓存使用当前用户的 Windows DPAPI 保护。上传内容限脱敏的本机活动。提示词、回答正文、本机路径、WorkBuddy 账户、余额及明细不进入同步数据。
- 可选的 Codex Memory 接收器只监听 `127.0.0.1:4318` 上的 OTLP/HTTP JSON。需另行配置 Codex 指标导出。启用接收器不会改动 Codex 配置。统计显示已收到的本机 Phase 1 和 Phase 2 用量。
- 设置、额度缓存、记忆数据库及日志位于 `%LOCALAPPDATA%\com.wuruoye.tokenbar.windows`。首次迁移旧版设置时保留 `settings.pre-parity.json`。回退前退出应用，另存当前设置，将旧版备份复制为 `settings.json` 后再启动对应旧版。保留同一用户的设备身份和受保护的凭据文件。诊断日志 `logs\runtime.log` 记录启动、退出和刷新状态，达到 1 MiB 后轮换并保留一份备份。

## 从源码构建

准备 Git、Node.js 24、Rust 的 `x86_64-pc-windows-msvc` 工具链、Visual C++ Build Tools、Windows SDK 和 WebView2。首次构建需要联网获取锁定依赖和 [Package.resolved](../Package.resolved) 中的 Box2D 提交。从仓库根目录运行以下命令。

~~~powershell
.\Windows\scripts\Build-TokenBar.ps1
.\Windows\scripts\Start-TokenBar.ps1
~~~

构建脚本运行前端和 Rust 后端测试，生成第三方许可清单、应用及当前用户的 NSIS 安装器。默认输出分别在 `Windows/src-tauri/target/release/tokenbar-windows.exe` 和同目录的 `bundle/nsis`，也可通过 Cargo 的目标目录配置调整。日志写入仓库的 `.logs/`。用 `-NoInstaller` 仅构建应用，`-SkipTests` 跳过测试。脚本准备好依赖后可在 `Windows/` 运行 `npm run desktop` 进入开发模式。已启动的进程会接收第二次启动请求，体验新构建前请从托盘退出旧进程。

## Verification

[桌面工作流](../.github/workflows/build.yml) 的 Linux 作业验证共享 Rust、同步服务与前端。Windows 作业还运行 MSVC 后端测试，构建并静默安装 x64 安装器，核对随包的 Helper 和许可文件。macOS 作业对照同一组[共享样本](../Tests/ParityFixtures)，核对架构、代码签名和应用资源。

Windows 的[原生验证脚本](scripts/Test-TokenBarNative.ps1)仅在临时 GitHub Actions 环境中使用独立应用标识、独立用户目录和合成记录，并通过父子进程管道调用 WebView2 接口。它在单独编译的 `ui-test` 程序中回放旧设置、中文路径、六个平台、窗口重建、登录页面合成响应及沙漏操作。安装器不含这些测试命令。请核对 `TokenBar-native-checks-…` 中每项检查的实际状态。没有交互式 Explorer 桌面时，报告会标明跳过物理鼠标操作。

真实 WorkBuddy 登录、个人桌面的多屏混合缩放、自动隐藏、Explorer 重启、TrafficMonitor 共存和长期资源占用需在相应环境下验证。可在准备好依赖后用以下命令只读检查任务栏几何位置。

~~~powershell
cargo run --manifest-path Windows/src-tauri/Cargo.toml --example taskbar_layout --locked --quiet
~~~

### 在云端对比升级前后的资源占用

可在已有两份安装包后手动运行同一个工作流。以下命令的两个编号分别对应主分支 0.1.0 旧包和当前应用代码的候选包。在 Actions 的构建产物下载链接中，`artifacts/` 后的数字就是产物编号。两个构建都须成功，归档仍在保留期内。

~~~sh
gh workflow run build.yml --ref codex/windows-parity \
  -f baseline_windows_artifact="$BASELINE_ID" \
  -f candidate_windows_artifact="$CANDIDATE_ID" \
  -f sample_seconds=600
~~~

填写编号会单独启动 Windows 验收，用 15 秒可快速验证安装流程。选择 600 秒时，旧版和候选版各进行 10 分钟空闲、10 分钟持续写入测试。两版都从后台启动，关闭任务栏读数与同步，设置每 60 秒刷新一次。测试使用 120 份合成 Codex 会话，写入阶段每 10 秒追加一次。完成后静默卸载候选版，重装旧版，核对核心文件、设置与合成设备标识，再次启动并卸载。

报告中的 CPU 百分比以一个逻辑核心为 100%，累计应用进程组和已退出子进程的 CPU 用时。每秒采样一次各进程的工作集总和，可能重复计算共享页面，也可能漏掉短命进程的瞬时峰值。旧版的刷新计时包含额度查询，新版独立调度额度。两版数据反映后台使用体验，沙漏动画和任务栏绘制另由原生交互测试覆盖。
