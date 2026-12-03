# Stats · Trio 风格重制版

把 [Status Trio](https://github.com/lingyired/status-trio) 的合并状态图标与弹层界面，移植到 [Stats](https://github.com/exelban/stats) 的模块引擎上。

Stats 原本是「一个模块一个菜单栏图标」的工具集；这个分支把它改成 Trio 那种**一个图标承载全部状态、点开是完整仪表盘**的形态，同时保留 Stats 的采样能力（SMC / IOKit / CoreAudio / IOBluetooth / CoreWLAN）。

![macOS](https://img.shields.io/badge/macOS-14%2B-black) ![Swift](https://img.shields.io/badge/Swift-5-orange) ![License](https://img.shields.io/badge/license-MIT-blue)

---

## 两个上游项目

| 项目 | 在本项目中的角色 | 许可 |
| --- | --- | --- |
| **[exelban/stats](https://github.com/exelban/stats)** | **基线**。提供模块框架（reader / popup / settings / widget）、CPU/GPU/RAM/Disk/Net/Sensors/Battery/Bluetooth/Clock/Remote 各模块的采样逻辑、SMC 与辅助进程、设置窗口骨架。 | MIT |
| **[lingyired/status-trio](https://github.com/lingyired/status-trio)** | **界面来源**。提供「Wi‑Fi + 电池 + 音量合一」的状态图标语言、菜单栏/程序坞图标的绘制规则，以及 Trio 弹层的信息架构与排版。 | Apache-2.0 |

本项目不是 Trio 的分支，而是**在 Stats 的骨架上重做了表现层**：数据仍由 Stats 的模块与 reader 提供，图标与面板按 Trio 的规则重新绘制和排布。

---

## 一、移植了什么

### 1. Trio 图标渲染器

`Kit/Widgets/TrioIconRenderer.swift`（约 5 千行）把 Trio 的场景化图标描述移植为 AppKit + Core Graphics 的绘制代码，支持：

- 中心内容：网络速率、蓝牙设备图标、电池电量、功耗、输入法；
- 顶部标记（百分比 / 数值 / 图标）与底部数值；
- 单弧 / 双弧进度环，可指定弧段对应的指标；
- 三段式电池、充电动画、低电量与省电模式配色；
- 按位图缓存 + 尺寸自适应，在高分屏下保持清晰。

同一套渲染器同时供菜单栏合并条、弹层头部图标与设备徽章使用，避免三处各画一套。

### 2. 合并状态图标（菜单栏）

- 结构：中心场景 + 两侧「未合并组件」+ 合并组件区 + 合并图标区，按 Trio 的间距规则排布（合并组件与合并图标间距 12pt）；
- 组件宽度按**实测文本宽度**计算，用等宽数字并保持宽度只增不减，数值在 `9% ↔ 100%` 之间变化时图标不会左右跳动；
- Wi‑Fi 信号字形、音量、蓝牙环、电池等小组件按 Trio 的视觉规范重绘。

### 3. Trio 风格详情面板

- 两列卡片流：模块头部（图标 + 标题 + 电源/刷新/设置按钮）+ 内容区；
- 点击分流：开「合并详情」时整条命中区都打开面板；关闭时只有合并图标命中，其余组件各自打开所属模块的详情；
- 面板使用系统 `NSPopover` 材质，关闭动画结束后释放整棵视图树，下次打开重建。

---

## 二、新增与改进的功能

### 合并语义（四个独立开关）

| 开关 | 作用 |
| --- | --- |
| 合并模块 | 总开关，决定是否用合并图标替代原来的多个菜单栏图标 |
| 合并组件 | 把**文字 / 数字类**组件（含 Sensor 功耗）收进合并条，并同样并入详情 |
| 合并图标 | 把**非文字类**图标（Wi‑Fi、蓝牙、音量等）收进合并条最右侧 |
| 合并详情 | 把面板里所有组件与图标收敛成一个整体命中区，单击即开详情；非「小组件」菜单栏模式下自动开启并置灰 |

每个模块另有独立的「合并详情时显示」开关（默认开），可以只留想要的板块。

### 图标与外观

- 中心图标来源：网络 / 蓝牙设备 / 电池 / 功耗 / 输入法；
- 底部显示内容：音量 / Wi‑Fi / 电池 / CPU / GPU / RAM / SSD / 隐藏；
- 充电图标：自动（插电型 Mac 用插头、电池型用内置闪电）/ 内置 / 闪电 / 插头，内置闪电的黄色与省电模式的电池黄色刻意区分；
- 程序坞图标状态：可把电池徽章画到 Dock 图标上（`DockIconStatus`）。

### 详情面板

- 板块按主菜单顺序两列递补排布；传感器、音频、时钟、远程单独成组；
- **Wi‑Fi**：当前网络、信号、附近网络列表，附「合并详情显示 Wi‑Fi」开关（不受总开关限制）；
- **蓝牙**：已连接设备列表，含设备家族图标、电量、断开按钮；蓝牙开关与设备列表受系统权限控制；
- **音频**（新增模块）：输出设备列表，图标与名称左对齐、右侧「正在使用」/ 切换按钮，点击会**真正切换系统默认输出**（CoreAudio `kAudioHardwarePropertyDefaultOutputDevice`），并轮询确认生效；
- **传感器**：单行卡片，风扇与电源紧随其后；
- 弹层打开期间跟随数值刷新，宽度变化时重新计算布局而不是缩放。

### 稳定性与权限

- 蓝牙：`BluetoothBatteryMonitor` 汇总 IOBluetooth 已配对设备、CoreBluetooth BLE 电量、`pmset -g accps` 与 `system_profiler` 的设备类型；名称判定优先于设备类型（例如 `BTS06 … Speaker` 显示音响而不是耳机）；
- 权限三态：未询问 / 已拒绝 / 已允许，面板与模块设置页分别给出「请求权限」「打开蓝牙设置」入口；授权后无需重启即可读设备；
- 所有 IOBluetooth 同步调用移出主线程并缓存结果，避免打开面板时等待蓝牙守护进程。

---

## 三、优化了什么

以 `proc_pid_rusage` / `PROC_PIDTASKINFO` 采样，Release 构建，同一台机器对比优化前后：

| 指标 | 优化前 | 现在 |
| --- | --- | --- |
| 启动 20s CPU（均 / 峰） | 0.20% / 0.77% | **0.18% / 0.23%** |
| 空闲 CPU | 0.19% | 0.19%（120s 长稳 0.17%） |
| 空闲内存（phys_footprint） | 48.1 MB | **45.7 MB** |
| 打开过一次详情后的常驻内存 | 115.1 MB | **51.8 MB** |
| 面板打开峰值 | 132.5 MB | **90.5 MB** |
| 连续开关 3 次 | 累积到 134.5 MB | 63.7 → 63.3 → 63.0 MB，无增长 |
| 线程 / 每秒唤醒 | 14 / 16.9 | 13 / 16.2 |

主要手段：

1. **面板关闭即释放**：关闭动画结束后放掉整个详情视图树（图表、Wi‑Fi 面板、设备行），并停掉风扇定时器、Wi‑Fi 扫描任务、音量与蓝牙观察者——这是 115 MB → 52 MB 的主要来源。
2. **布局按内容测量**：合并条不再为组件预留固定宽度，改为实测文本宽度 + 单调宽度，减少重复重算。
3. **后台 IO**：IOBluetooth 主机名、设备扫描、`system_profiler` 全部在后台队列执行，主线程只做赋值。
4. **删除死代码**：清理 Trio 移植过程中遗留的零引用函数、未使用常量与重复开关（约 260 行）。

---

## 四、构建与运行

```bash
git clone https://github.com/<you>/stats.git
cd stats

xcodebuild -project Stats.xcodeproj -scheme Stats -configuration Release \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO ENABLE_USER_SCRIPT_SANDBOXING=NO build

# 本地个人使用：ad-hoc 签名即可
cp -R build/Build/Products/Release/Stats.app /Applications/
codesign --force --deep --sign - /Applications/Stats.app
open /Applications/Stats.app
```

> 用 Xcode 直接 ⌘R 也可以；首次运行需要在「系统设置 › 隐私与安全性 › 菜单栏」里允许 Stats 显示菜单栏项。

### 权限说明

| 权限 | 用途 | 不给会怎样 |
| --- | --- | --- |
| 蓝牙 | 读取已配对设备与 BLE 电量 | 设备列表为空、面板显示「未授权」提示（不会卡住） |
| 定位 | 读取当前 Wi‑Fi 名称 / BSSID | 网络名显示为「已隐藏」，面板给出授权入口 |

ad-hoc 签名每次重新构建都会改变 CDHash，系统可能把它当成另一个应用，使既有授权不再匹配。遇到「设置里明明是开的却读不到」时，把 Stats 从对应权限列表里删除后重启应用再允许一次即可；或在终端执行：

```bash
tccutil reset Bluetooth eu.exelban.Stats
```

---

## 五、内置自测

`Stats/SelfTest.swift` 是一套进程内端到端测试，通过 `defaults write eu.exelban.Stats debug_selfTest -string "..."` 触发，结果与截图写入 `/tmp/stats_selftest/`：

```bash
defaults write eu.exelban.Stats debug_selfTest -string "combined,settings,popups,icons"
```

| 用例 | 覆盖内容 |
| --- | --- |
| `combined` | 合并条宽度、面板卡片、音量滑杆、蓝牙设备与电量 |
| `settings` / `widgetSettings` | 设置页各行控件与开关 |
| `popups` / `widgets` | 各模块独立弹层与菜单栏组件 |
| `icons` | 图标渲染器各状态总览图 |
| `popupCycle` | 连续开关面板，逐次打印 `phys_footprint` |
| `btProbe` | 蓝牙授权状态 20 秒观测 |
| `l10n` | 本地化键缺失检查 |

---

## 六、致谢与许可

- 数据与模块框架来自 [Serhiy Mytrovtsiy](https://github.com/exelban) 的 **Stats**（MIT）。
- 图标与面板设计来自 [lingyired](https://github.com/lingyired) 的 **Status Trio**（Apache-2.0）。
- 本项目沿用 Stats 的 MIT 许可；移植自 Status Trio 的视觉与渲染部分遵循其 Apache-2.0 条款。

如果这个分支对你有用，请同时给两个上游项目点个 Star。
