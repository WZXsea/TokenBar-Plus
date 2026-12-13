## 在 TokenBar 切换皮肤
在设置的「外观」页点选卡片，换肤会保留面板板块、顺序、统计口径和数据来源。新安装默认使用哑光石墨。首次运行新版时，macOS 检测旧的 TokenBar 偏好，Windows 检测已有的本机配置或运行记录。有旧记录的用户沿用经典外观。已经指定皮肤后，重启会读取上次保存的选择。

开启「跟随系统明暗模式」后，浅色与深色模式各有独立选择。点选卡片只更改当前模式。macOS 的设置窗口跟随系统外观，仪表盘有自己的配色。Windows 在面板中显示设置并同步换肤。

| 皮肤 | ID | 视觉特征 |
| --- | --- | --- |
| 经典毛玻璃 | `glass` | 沿用各端原来的材质和强调色 |
| 哑光石墨 | `graphite` | 石墨底、薄荷色读数、淡紫折线 |
| 午夜蓝 | `midnight` | 深蓝分区、冰蓝曲线 |
| 暖白纸面 | `paper` | 纸纹、衬线数字、墨绿下划线 |
| 黑金仪表 | `amber` | 琥珀色刻度、方形图例、等宽数字 |
| 昭和荧光屏 | `vfd` | 扫描线、青色读数 |
| 瑞士海报 | `swiss` | 白底、黑色分隔、红蓝强调 |
| 全息甲板 | `cyber` | 斜切角、青色与品红色描边 |
| 汝窑水墨 | `celadon` | 天青色、纸纹、朱砂点缀 |
| 波普手账 | `pop` | 奶油色、贴纸分区、硬阴影 |
| 深海声呐 | `abyss` | 靛蓝底、蓝绿色曲线 |

### 渲染与偏好
- [主题目录](../Sources/TokenBarCore/Themes/TokenBarSkins.json)提供颜色、系列色、字体、纹理、分区、曲线和控件样式。两端使用同一份数据。应用继续使用原有的额度表盘、日期明细、模型图例和 WorkBuddy 物理沙漏。
- macOS 通过 [TokenBarAppearance](../Sources/TokenBarCore/TokenBarAppearance.swift) 校验定义，使用 [TokenBarSkinStyle](../Sources/TokenBar/TokenBarSkinStyle.swift) 解析语义样式。[SwiftUI 背景](../Sources/TokenBar/TokenBarSkinBackdrop.swift)与 [AppKit 菜单行](../Sources/TokenBar/MenuSkin.swift)共同绘制内容。纹理在进程内缓存。原生菜单的外缘、阴影和滚动箭头由系统管理。经典皮肤可调玻璃不透明度，降低透明度设置优先。
- macOS 的外观保存在 `TokenBar.settings.appearance`。经典强调色仍使用旧的颜色设置。[筛选器](../Sources/TokenBar/DashboardFilters.swift)按平台在内存里保存本次运行的速度范围、模型选择、历史范围、固定日期和隐藏图例。重新打开菜单不会保存或恢复鼠标悬停。
- Windows 通过 [appearance.ts](../Windows/src/appearance.ts) 和 [skins.css](../Windows/src/skins.css) 为 Tauri 面板设置样式。[appearance.rs](../Windows/src-tauri/src/appearance.rs) 将外观单独保存到本机应用数据目录的 `appearance.json`。Windows 经典皮肤使用原有 WebView2 背景，不提供 macOS 玻璃滑块。

### 从状态栏位置展开面板
macOS 通过 [MenuPopPlacement](../Sources/TokenBar/MenuPopPlacement.swift) 将面板限制在当前屏幕的可见区域内，保留所点位置在顶边的相对坐标。[MenuPopPresenter](../Sources/TokenBar/MenuPopPresenter.swift) 根据当前仪表盘内容，在内存中生成一张临时图层，用 200 毫秒从 22% 放大到原尺寸。结束时交给原生菜单处理键盘、悬停和子菜单。动画层只使用 TokenBar 自己的内容，既不采集桌面，也不写入磁盘。键盘打开和系统减弱动态效果会跳过缩放。

Windows 根据任务栏触发列与窗口位置计算动画原点。已展开时切换平台、更新数据或更换皮肤都保留当前窗口。启用系统减弱动态效果后会跳过入场和收起动画。

### 增加一款内置皮肤
1. 在主题目录添加版本为 1 的定义，使用唯一的稳定 ID。选用现有的样式和纹理枚举，按 `#RRGGBB` 填写语义颜色，并准备 4 至 16 个系列色。新实色皮肤显式指定 `dark`。
2. 在 Swift 的 `TokenBarSkinID` 与 Windows 的 `skinIDs` 注册同一 ID，保持目录顺序一致。预览卡片和选择器会读取注册表。新增绘制方式时同步更新校验和两端渲染器。
3. 更新 [Swift 偏好与对比度测试](../Tests/TokenBarCoreTests/AppearancePreferencesTests.swift)、[菜单测试](../Tests/TokenBarTests/MenuSkinTests.swift)、[Windows 单测](../Windows/src/appearance.test.ts)及 [WebView2 测试](../Windows/tests/dashboard.native.mjs)中的预期和覆盖范围。检查新旧安装、重开菜单、浅深模式、紧凑布局和减少动态效果。
4. 在 macOS 运行 `swift test`。准备好 Windows 前端依赖后运行 `npm --prefix Windows test` 与 `npm --prefix Windows run build`。原生菜单与 Windows 窗口另外进行交互验证。

当前目录随应用构建，用户自定义主题包的导入和执行仍未开放。
