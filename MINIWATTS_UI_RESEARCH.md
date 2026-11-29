# MiniWatts UI / 布局调研报告（为「系统信息」电池详情页重做参考）

- 调研对象：`gregsramblings/MiniWatts`（本地克隆 `/tmp/MiniWatts`，Apache 2.0，作者 gregsramblings，同一作者的 `ios-charging-monitor` / ChargeSpeed 是它的前身）
- 调研日期：2026-11-29
- 我们的现状：`~/workspace/SystemInfo/SystemInfo/BatteryDetailView.swift`——分组列表风格（`List` + `.insetGrouped`），顶部玻璃大电量卡片（120pt 圆环 + 34pt 大字电量），下面三个 Section：容量对照 / 功率流（充电器 → 电池 → 系统三节点）/ 电池详情（6 行）。数据全部来自 `DeviceInfo.collectDynamic()` 的电池组 8 项，2 秒刷新。
- 结论先说：**视觉层（卡片、圆环、字体、配色、图表）几乎全能搬；数据层（充电器输入功率、PD 档位、30 个温度传感器、热力图）搬不了，要换数据源或删掉。** MiniWatts 要求 iOS 17+、Swift 6、Xcode 26+，我们是 iOS 16.0+，有 4 处 API 不能直接用（见 §3）。

---

## 1. MiniWatts 整体布局结构

### 1.1 顶层：5 个标签（`RootView.swift`，`TabView` + 老式 `.tabItem`）

| 标签 | 图标 | 页面 | 大标题 |
|---|---|---|---|
| Power | `bolt.fill` | `DashboardView` | MiniWatts |
| Thermal | `thermometer.medium` | `ThermalView` | Thermal |
| Adapter | `powerplug.fill` | `AdapterView` | Adapter |
| Devices | `square.stack.3d.up.fill` | `DevicesView` | （本机 + 配件） |
| History | `chart.xyaxis.line` | `SessionsView` | History |

- 底栏样式：截图里底栏是**悬浮玻璃胶囊**（选中项后面有灰色 pill 底），但源码里没有任何自定义底栏代码——就是标准 `TabView` + `.tint(.mwAccent)`。这个胶囊外观是 **iOS 26 SDK 编译后的原生 TabView 新外观**，不是 MiniWatts 自己画的。iOS 16–25 上同一份代码显示的是传统底部通栏。——我们 v1.3 也验证过这一点。
- 每页外壳是统一的 `PageScaffold`（`RootView.swift` 末尾）：`NavigationStack` + 大标题（`.navigationBarTitleDisplayMode(.large)`）+ `Backdrop` 背景 + `PanelScroll` 滚动列。右上角可挂一个 toolbar 按钮（Power 页是齿轮设置，History 页是垃圾桶删除）。
- 性能细节（值得学）：`TabPage` 包装器——切走的标签页会把内容换成 `Color.clear`，只保留当前页在跑；否则 5 个页每秒各重建一次，滚动会卡。`PageScaffold` 把 `glow` / `content` 做成闭包，避免脚手架本身每秒重建。我们的电池详情页只有一个页，用不上，但 2 秒刷新时同样要注意别让整页 body 跟着重算。
- 刷新节奏：**1 秒一跳**（`PowerMonitor` 1 s tick），我们的电池页是 2 秒。MiniWatts 明确说读数是“snap，不滚动”（`mwReadout` 用 `.contentTransition(.identity)`），数字直接跳变不做滚动动画——因为滚动数字动画在滚动时每秒要花 100–180ms 主线程。

### 1.2 Power 页（`DashboardView.swift`）——从上到下

1. **Hero 面板**（无标题 Panel）：`PowerRing`（232pt）+ 下方一排 `Pill` 状态胶囊（`FlowRow` 自动换行，间距 6）。
   - Pill 内容（按条件出现）：充电状态（`bolt.fill` / `battery.50`）、MagSafe（`wave.3.right`，紫）、`reading low`（红，传感器读数偏低警告）、`may read half`（琥珀，iPhone 18 Pro Max >30W 读数减半警告）、`inferred` / `hold status unknown`（琥珀，充电暂停推断）、Low Power（琥珀）、系统热状态（绿/琥珀/红）。
2. **Throttle 横幅**（仅热节流时出现）：红边框 Panel，`thermometer.high` 18pt + “High system thermal pressure”14pt 半粗体 + 影响说明 caption + “Nominal for 9s” 等宽 10pt。
3. **Battery 面板**（标题 `BATTERY`，图标 `battery.100`）：
   - `BarRow`：Charge level，右端 `65%`（≤20% 变红），下方副标题“full in 38m”/“empty in 2h 10m”。
   - 三列 `Metric`：Cell voltage `4.06 V` / Cell current `0.63 A`（正数绿色）/ Cell temp `38.9 °C`（按温度变色）。
4. **Charge forecast 面板**（仅充电中、电量 <100%、未暂停时出现，标题 `CHARGE FORECAST`，图标 `clock`）：To 80% `38m`（22pt 绿，脚注“around 9:41 PM”）/ To 100% `1h 12m`；底部 caption2 灰色说明“按实际上升速度算，80% 后按典型曲线估算”。
5. **Power path 面板**（标题 `POWER PATH`，图标 `arrow.triangle.branch`，右端 `31% of adapter`）：2×2 `Metric`：From charger `4.77 W`（青）/ Into cell `2.56 W`（绿）/ Load + loss `2.21 W`（琥珀）/ Cell share `54 %`（红，脚注“cell watts ÷ charger watts”）；下面 `PowerFlowBar` 分流条；再下面可能是 `PartialInputNote`（输入传感器只看到一部分时的黄字说明）或 `InputShortfallNotes`（“may read half”解释）。
6. **Last 3 minutes 面板**（标题 `LAST 3 MINUTES`，图标 `waveform.path.ecg`，右端 `5 samples`）：`LivePowerChart`（高 130）+ 图例（青实线 From charger / 绿虚线 Into battery）。
7. **This charge 面板**（标题 `THIS CHARGE`，图标 `sum`，右端是本次充电时长）：2×2 `Metric`：Delivered `0.04 Wh`（青）/ Stored `0.02 Wh`（绿）/ Into cell `12 mAh` / Cell share `44 %`。未充电时显示 EmptyNote（“Plug in to start measuring…”）。
8. **Sensors 面板**（仅无传感器时出现）：说明模拟器上没有 HID 传感器。

### 1.3 Thermal 页（`ThermalView.swift`）——从上到下

1. **System thermal state 面板**（标题 `SYSTEM THERMAL STATE`，图标 `cpu`，右端是状态持续时长如 `9s`）：26pt 图标 + 24pt 大字状态（Nominal / Fair / Serious / Critical，按绿/琥珀/红着色）+ 一行 caption 影响说明；下面是**严重度条**：6pt 高胶囊，底轨灰 15%，填充是绿→琥珀→红三色渐变，宽度 = 严重度 0–1；条下四个等宽小标签 Nominal / Fair / Serious / Critical（9pt，当前状态着色，其余灰）。
2. **Heat map · schematic 面板**（标题 `HEAT MAP · SCHEMATIC`，图标 `iphone.gen3`，右端 `30 sensors`）：`DeviceHeatMap`（手机高 250pt，iPad 320pt）+ `TemperatureScale` 色标条（25 / 31 / 36 / 41 / 46+ °C 五个圆点）；下面三列 `Metric`：Hottest `51.1 °C`（红，脚注“PMU tdev4”）/ Battery `39.0 °C`（琥珀，脚注“gas gauge battery”或“median of 4 battery sensors”）/ Charge IC `46.8 °C`（红，脚注“Charger TQ0j”）；最下面一段 caption2 灰色免责声明——**“温度是实测的，位置不是”**，iOS 只给传感器名和值、不给坐标，位置是按常见 iPhone 布局画的示意图。
3. **Hottest sensor, last 3 minutes 面板**（图标 `chart.line.uptrend.xyaxis`）：`LiveTemperatureChart`（高 110）。
4. **Excluded from derived temperatures 面板**（仅有被排除的传感器时出现）：等宽 11pt 灰字逐条列出被排除原因。
5. **分区面板**（每个温度分区一个 Panel，如 Battery / Charger / SoC / Storage…）：每行一个 `BarRow`（传感器名 13pt + 原始键名等宽 10pt 灰字副标题 + 右端温度值 14pt 半粗体着色 + 5pt 高温度条，fraction = (T−20)/30）。
6. **modelNote**：一行 EmptyNote，说明传感器名和量程因机型而异、本构建只在 iPhone Air 上验证过。

### 1.4 Adapter 页（`AdapterView.swift`）——从上到下

1. **Draw vs rating 面板**（标题 `DRAW VS RATING`，图标 `gauge.with.dots.needle.67percent`，右端 `USB-C`）：大字行 `4.48 W of 15 W rated`（输入功率 44pt 青色 rounded 半粗体 + `W` 18pt 灰 + `of` 14pt + 额定 26pt 黑 + `W rated` 13pt 灰）；下面 `BarRow`：Adapter utilisation `29%`（>75% 变绿，否则琥珀）；再下面一段解释文字（为什么没跑满：优先热节流 → 充电暂停 → >80% 涓流 → 无线 → 线缆压降 → 其他），这是全页最有用的文案——**直接给结论，不让用户自己从四个数字里推**。
2. **Handshake 面板**（标题 `HANDSHAKE`，图标 `person.text.rectangle`）：`DetailRow` 列表：Name / Manufacturer / Model / Serial / Source / Power tier / Negotiated max（如 `5.0 V × 3.00 A`）/ Transport（USB-C / Wireless）。行高：短值左右对齐（标签 13pt 灰左，值等宽 12pt 右），长值（>34 字符或多行）改上下结构，等宽 11pt；行间 0.5pt 分隔线，垂直间距 6。
3. **Advertised profiles 面板**（标题 `ADVERTISED PROFILES`，右端数量）：每档一行 `ProfileRow`（`5.0 V × 3.00 A` 等宽 13pt + 右端 `15 W` 14pt 半粗体）；当前协商中的那档高亮（青 12% 底 + 青字，图标 `largecircle.fill.circle`，其余 `circle` 灰）。无档位时显示 EmptyNote。
4. **Live rails 面板**（标题 `LIVE RAILS`，图标 `bolt.horizontal`）：三行原始轨：USB-C input / Wireless input / Battery rail，每行 `4.83 V × 0.93 A`（等宽 12pt）+ 右端 `4.5 W`（等宽 12pt 半粗体，着色：输入青、无线紫、电池绿，宽 54 右对齐）。无值显示 `—`。
5. **Cable and connection 面板**（标题 `CABLE AND CONNECTION`，图标 `cable.connector.horizontal`，右端 `N samples`）：2×2 `Metric`：Path resistance `187 mΩ`（<200 绿、<400 默认、≥400 琥珀）/ Voltage drop `0.42 V` / Lost in the path `0.8 W`（琥珀）/ Taking `62 %`（<60% 琥珀）；下面一段 verdict（Low / Ordinary / High 三档文案）+ 一段 provenance（拟合了多少电流摆幅、拟合度 %，或“单次采样，仅供参考”）。电压塌陷时顶部还有红底横幅（红 12% 底 + `exclamationmark.triangle.fill`）。
   - 未插充电器时：只显示 “Not connected” 面板 + Live rails 面板。

### 1.5 History 页（`SessionsView.swift`）——从上到下

1. **In progress 面板**（充电进行中，蓝边框高亮）：Delivered / Stored / Gained 三列 `Metric`（21pt）+ `SessionPowerChart`（高 110，青色面积 + 绿虚线）。
2. **All sessions 面板**（标题 `ALL SESSIONS`，图标 `sum`，右端会话数）：Delivered / Stored / Cell share 三列。
3. **会话行**（每行一个 Panel，点进详情）：左上标题（充电器名 14pt 半粗体）+ 时间戳·时长（等宽 10pt 灰）/ 右上总 Wh（16pt 着色）+ 电量区间（`65% → 65%` 等宽 10pt 灰）；下面 `Sparkline`（高 26）+ 效率 Pill（琥珀）+ 过热 Pill（红，>5% 节流时间才出现）+ MagSafe Pill（紫）。
4. **会话详情页**（点进行内页，`SessionDetailView`）：Energy（2×3 Metric + 覆盖率说明）/ Charge curve（峰值在标题右端 + 图表 + 图例，节流段有红色竖条）/ Level and temperature（双窗格图：电量紫线 + 温度橙线）/ Cable comparison（同充电器不同线缆的电阻对比行）/ Details（`DetailRow` 列表：开始/结束/充电器/额定/峰值/峰值温度/平均输入/线缆电阻/节流时长/采样数/传输方式）。
5. **Devices 页**（`DevicesView.swift`，第 4 个标签）：本机面板（机型标识、状态、电量）+ Accessories 占位面板。**注意：配件（AirPods 等外接电池）功能是死的**——`BatteryCenter` 不再回包，代码留着、界面只显示占位。不要学这一页。

---

## 2. 核心视觉组件（长什么样、具体数值）

### 2.1 配色（`Theme.swift`，全部是浅/深两套 hex，系统自动切换）

| 名字 | 浅色 | 深色 | 用途 |
|---|---|---|---|
| `mwCanvas`（页底） | `#EEF1F6` | `#06070A` | 页面背景下半 |
| `mwCanvasTop`（页顶） | `#F7F9FC` | `#0C1018` | 页面背景上半（冷色调，读起来像仪器不是表单） |
| `mwCard` | `#FFFFFF` | `#14171F` | 卡片底 |
| `mwCardStroke` | 黑/白 8% | — | 卡片 1pt 描边 |
| `mwGrid` | `#2B3A55` / `#6C8CC7`，10% | — | 背景网格线、图表网格线 |
| `mwAccent` | `#0086B3` | `#35DFFF` | **充电器侧**：输入功率、青色 |
| `mwBattery` | `#0E9B57` | `#3FE08C` | **电池侧**：入电池功率、绿色 |
| `mwLoss` | `#B86A00` | `#FFB443` | 损耗/负载、琥珀 |
| `mwDanger` | `#C5342B` | `#FF6058` | 危险、红 |
| `mwWireless` | `#6B4EE6` | `#B49BFF` | 无线/MagSafe、紫 |
| `mwMuted` | `#60687A` | `#8C93A6` | 次要文字、灰 |

- **温度五档**（`mwTemperature`）：<28°C 蓝 `#2C7BE5/#4DA3FF`；<34°C 绿；<39°C 黄 `#B08900/#F2D14B`；<44°C 橙 `#B86A00/#FFA340`；≥44°C 红。色标条取 25 / 31 / 36 / 41 / 46+ 五个点。
- **功率着色**（`mwPower`）：≥18W 青、≥7.5W 绿、否则灰。
- **渐变**（`Theme.gradient`）：同一颜色从 55% 透明度到不透明，左上 → 右下。所有弧线、条形填充都用这个，不是纯色。

### 2.2 字体（`Theme.swift` 的三个 helper）

- `mwCaption()`：**11pt 半粗体 rounded，大写，字间距 0.9，灰色**——所有小标题、Metric 上方的说明文字都用它。这是全 App 最有辨识度的排版特征。
- `mwReadout(size:weight:)`：**rounded 半粗体 + 等宽数字（`.monospacedDigit()`）+ `.contentTransition(.identity)`**。数字每秒跳变但不抖动、不做滚动动画。尺寸：圆环中心 52pt、Adapter 大字 44pt、Metric 默认 24pt（小场景 20–22pt）、BarRow 右端 14pt、图例 9pt。
- `mwMono(size:weight:)`：**等宽字体 13pt 常规**——所有原始读数（电压、电流、传感器名、时间戳、W 数）都用等宽，9–12pt 不等。数值和单位分开排：数字大、单位小（单位 ≈ 数字尺寸 × 0.48，如 24pt 数字配 11.5pt 单位）。
- 数字格式（`Formatting.watts`）：<10W 保留两位小数（`4.77 W`），≥10W 一位小数（`21.4 W`）；电压两位小数（`4.06 V`），电流两位（`0.63 A`）；电量整数 %；温度一位小数（`38.9 °C`）。
- 无数据统一显示 `—`（em dash），以 70% 尺寸、55% 透明度的灰色画，不冒充读数。

### 2.3 Panel 卡片（`Backdrop.swift` 的 `Panel`）

- 圆角 **18pt**（continuous），内边距 **16pt**，内容间距 12pt，卡片之间间距 **14pt**，页面左右边距 16pt、顶部 4pt、底部 24pt。
- 卡片头：11pt 粗体 SF 图标（灰）+ 大写小标题（`mwCaption`）+ 右端等宽 11pt 灰字（如 `30 sensors`、`31% of adapter`、`5 samples`）。
- 卡片底：`mwCard` 纯色 + 1pt 描边（8% 透明度）。**没有阴影**——立体感靠背景光晕和渐变填充，不靠阴影。
- 单列时内容区最大宽 760pt；iPad 宽屏（≥960pt）变双列，每列 ≥470pt，左右两列按高度平衡分（`PanelColumns`，不是瀑布流——分界点带 80pt “粘性”，避免面板每秒跳列）。

### 2.4 Backdrop 背景（`Backdrop.swift`）

- 三层：① 上下渐变（`mwCanvasTop` → `mwCanvas`）；② **28pt 间距的细网格线**（0.5pt，10% 透明度，`Canvas` 画 + `.drawingGroup()` 光栅化一次，省性能）；③ 顶部中央一个**径向光晕**（页面宽度的 18% 高度处，半径 420pt，当前主题色 22% 透明度，`plusLighter` 混合，0.8 秒缓动跟随颜色变化）。光晕颜色跟着状态变：充电中青、无线紫、未充电琥珀、节流红、温度页按最热传感器温度变色。
- 我们的 App 现在是系统分组列表 + 白底；MiniWatts 这套“仪器面板”感主要就靠这个背景 + 卡片 + 等宽数字三件套。

### 2.5 PowerRing 圆环（`Design/Components/PowerRing.swift`）

- 尺寸 **232pt** 方形；**280° 圆弧**，从 130° 起（底部开口 80°）。
- **双弧**：外弧 14pt 粗 = 充电器输入功率（青色渐变 + 阴影：颜色 55% 透明度、半径 10）；内弧 8pt 粗、内缩 26pt = 入电池功率（绿色）。两弧之间的缺口一眼就能看出“有多少功率没进电池”。
- 底轨：同宽圆弧，灰色 14% 透明度，圆头。
- 刻度：`Canvas` 画 **57 根刻度线**（大刻度每 7 根：长 9pt、宽 1.5、透明度 45%；小刻度长 5pt、宽 1、透明度 20%）。
- 圆心：输入功率 **52pt** 半粗体 rounded 青色 + `W` 20pt 灰；下面 caption 12pt 灰（如 `from charger` / `at phone port` / `into battery`）；再下面 `2.56 W to cell` 等宽 11pt 绿色。无读数时圆心写 `no reading` 22pt 灰 60% 透明度。
- 满刻度 = **充电器额定功率**（有标称时），这样表盘显示的是“用了充电器几成”，不是任意刻度；无线无输入读数时满刻度 = max(额定, 10)，未插电时固定 15。
- **不做动画**：每秒跳变的两个弧度如果加动画，滚动时每秒要花 100–180ms 主线程（实测数据，注释里写了）。弧度直接跳变。
- 对比我们现在的顶部圆环：120pt、整圆、10pt 线宽、34pt 大字电量、充电绿/平时蓝。MiniWatts 的是 232pt、280° 开口、双弧、52pt 大字功率。

### 2.6 功率流（`PowerFlowBar`，在 `DashboardView.swift` 末尾）

- 一条 **8pt 高**的分流条：左段绿色胶囊 = 存入电池的比例，右段琥珀胶囊 = 系统负载+损耗，中间 2pt 间隔；下面两行 caption2 小字左绿“stored in cell”、右琥珀“system load + losses”。
- 配合上面 2×2 Metric（From charger / Into cell / Load + loss / Cell share %），分流条只是把同一组数字画成一条。
- 我们现在的功率流是三节点图标流（充电器 → 电池 → 系统，BattGUI 式）。MiniWatts 的是数字 + 分流条，没有画充电器/电池/系统的图标节点。两种可以结合：上面保留我们的三节点流向，下面加 MiniWatts 的分流条（但分流需要“输入功率”，我们没有——见 §5）。

### 2.7 温度热力图（`DeviceHeatMap.swift`）

- 一张**手机剪影**：高 250pt（手机）、宽 = 高 × 0.49；圆角 = 宽 × 0.16；iPad 版高 320pt、宽 × 0.71、圆角 × 0.075。
- 剪影底：灰 8% 填充 + 1pt 描边；顶部一条灵动岛胶囊（宽 30%、高 3.5%）。
- **热斑**：每个温度分区一个径向渐变圆（直径 = 宽 × 0.85，温度色 85% → 透明），位置按分区固定点（逻辑板在上、电池在中、充电 IC 在端口旁），整体模糊 14pt + `plusLighter` 混合 + 裁剪进剪影。
- **传感器针**：每个分区一个胶囊（分区图标 9pt 粗体 + 温度等宽 9pt 半粗体，温度色文字，卡片色 82% 底，温度色 50% 描边 0.5pt），贴在对应位置。
- 下面是 `TemperatureScale` 色标（25 / 31 / 36 / 41 / 46+ °C）+ 三列 Metric（最热 / 电池 / 充电 IC，各带传感器来源脚注）+ 一段免责声明。
- **关键**：MiniWatts 自己在注释和界面上都强调——位置是示意，iOS 不给坐标。这张图本质是“带图的图例”，不是测绘图。

### 2.8 图表（`Charts.swift`，全部用 Swift Charts）

- `LivePowerChart`（高 130）：输入功率 = **面积图**（青色渐变 45% → 2%）+ 2pt 实线；入电池功率 = 1.5pt **虚线**（`[4, 3]`）；单调插值；Y 轴 0…峰值×1.25（最低 5），右侧 3 个刻度等宽 9pt 灰（`6W` / `4W` / `2W`）；X 轴隐藏；图例在图外（青实线 From charger / 绿虚线 Into battery）。
- `SessionPowerChart`（高 150）：同上 + 节流时段用红色竖条（红 12% 透明度、宽 2pt）标出；X 轴显示经过时间（`0s` / `10s` / `20s`）。
- `SessionClimateChart`（高 150）：**上下两个窗格**共用时间轴——上窗格电量（0–100%，紫线 1.8pt），下窗格温度（橙线 1.4pt，Y 轴自动范围 + 20% 边距）。注释特意说：以前共用一个 Y 轴是错的，38°C 会被画在“38%”的格线上。
- `LiveTemperatureChart`（高 110）：最热传感器，面积 + 实线，琥珀色。
- `Sparkline`（高 26，列表行内）：不用 Charts，自己用 `Path` 画；**64 点峰值保留抽稀**（每桶取最大值，不会把尖峰抽没），1.5pt 圆头圆角描边。
- 缺失值处理：缺读数的采样点不画 0，而是断开——每段连续读数是一条独立的线，单点画成圆点。

### 2.9 其他小组件（都在 `Backdrop.swift`）

- `Metric`：caption（11pt 大写灰）+ 数字（默认 24pt，可 20–22pt）+ 单位（≈数字一半尺寸）+ 可选脚注（caption2 灰，最多 2 行）。三列并排时 `HStack(spacing: 10)`，每列 `maxWidth: .infinity` 左对齐。
- `Pill`：11pt 半粗体 rounded + 10pt 粗体图标，横向内边距 9、纵向 5，胶囊底 tint 14%、描边 tint 28%（0.5pt）。
- `BarRow`：标题 13pt 中等 + 副标题等宽 10pt 灰，右端数字 14pt 半粗体着色；条高 **5pt** 胶囊，底轨灰 15%，填充用 `Theme.gradient(tint)`。
- `DetailRow`：标签 13pt 灰左、值等宽 12pt 右；长值改上下结构（等宽 11pt）；无值整行隐藏；行间 0.5pt 分隔线，垂直内边距 6。
- `ProfileRow`：档位行，当前档青 12% 底 + 青字，其余灰 6% 底。
- `EmptyNote`：12pt 粗体图标 + footnote 灰字，左对齐，用于“没数据时说什么”——MiniWatts 到处用它代替空白，值得学（我们的 App 现在无数据时多显示“未获得数据”，可以学它加一句原因）。
- `FlowRow`：自定义 `Layout`，Pill 自动换行（`LazyVGrid` 在 iOS 17 上做不了变宽项，所以手写）。

---

## 3. 哪些能直接用，哪些不能直接搬

### 3.1 能直接用（iOS 16+ 都有）

| 东西 | 说明 |
|---|---|
| `Panel` / `Metric` / `Pill` / `BarRow` / `DetailRow` / `ProfileRow` / `EmptyNote` | 纯 SwiftUI 组合，无版本依赖。照抄结构，改中文文案即可。 |
| `PowerRing` | `Circle().trim` + `Canvas` 刻度 + 渐变描边，全是 iOS 15+ API。注意去掉注释里说的动画（本来就没有）。 |
| `PowerFlowBar` | `GeometryReader` + 胶囊，无版本依赖。 |
| `DeviceHeatMap` | 纯 SwiftUI（径向渐变 + 模糊 + `plusLighter` + 胶囊针），iOS 15+ 都能跑。**但数据没有**（见 §5），只能画个空壳或简化版。 |
| `Backdrop` | `LinearGradient` + `Canvas` 网格 + 径向光晕，iOS 15+ 都能跑。`drawingGroup()` iOS 13+ 就有。 |
| Swift Charts（`LivePowerChart` 等） | **Charts 框架是 iOS 16+**，我们的最低版本正好是 16.0，可以用。`AreaMark` / `LineMark` / `PointMark` / `RectangleMark` / `.chartYScale` / `.chartXAxis(.hidden)` 都没问题。 |
| `Layout` 协议（`FlowRow`、`PanelColumns`） | iOS 16+，能用。 |
| `.contentTransition(.identity)`、`.monospacedDigit()`、`.drawingGroup()`、`blendMode(.plusLighter)` | iOS 16+（`.contentTransition` 是 iOS 16 新增，正好卡线）。 |
| 配色、字体尺寸、间距数值 | 直接照搬 hex 和 pt 数（见 §2）。深浅两套色用 `UIColor { traits in … }` 动态色写法，iOS 13+ 都支持。 |
| TabView 老式 `.tabItem` | iOS 16 能用；但我们的电池页是详情页不是标签页，用不上。 |

### 3.2 不能直接搬（iOS 17+ / Swift 6 才有）

| 东西 | 在 MiniWatts 里的位置 | 替代做法 |
|---|---|---|
| **`@Observable` + `@Environment(Type.self)`** | `PowerMonitor`、`ThermalMonitor`、`FloatingMeterController`；所有页面都用 `@Environment(PowerMonitor.self)` 取数据 | 我们本来就用 `@StateObject` + `ObservableObject`（`BatteryDetailViewModel`），**保持现状**，不要改观察机制。只是把 MiniWatts 的视图结构抄过来时，数据源改成我们的 ViewModel。 |
| **`.onChange(of:initial:)`**（带 `initial:` 参数） | `RootView.swift` 两处（scenePhase、shouldStayAwake） | 用 iOS 14 就有的两参数版 `.onChange(of:) { newValue in }`，或在 `.task` 里先读一次。我们的 `BatteryDetailView` 已经是这么写的。 |
| **`.containerRelativeFrame`** | `SettingsView` / `DebugView`（宽屏限宽 760pt） | 电池页用不上；真要限宽用 `GeometryReader` + `.frame(maxWidth:)`（MiniWatts 自己的 `PanelScroll` 就是这么做的）。 |
| **Swift 6.2 的 `nonisolated` 写在 extension / 类型声明上** | `Theme.swift` 的 `nonisolated extension Color`、`nonisolated enum Theme`，注释明确说这是 Swift 6.2 才有的写法 | 我们的工程是 Swift 5 模式：**删掉 `nonisolated`**，颜色直接写 `static let`。动态色闭包本身（`UIColor { traits in … }`）在 Swift 5 下没问题，不用改。 |
| **Swift 6 语言模式 / 严格并发** | 整个工程 `SWIFT_VERSION = 6.0`，`@Observable` 类、`Sendable` 检查 | 我们不用升 Swift 6。抄视图代码时注意：MiniWatts 里 `nonisolated struct`、`@MainActor` 隔离等标记按需删减；`Task.detached` 之类的我们本来就在用。 |
| **部署目标 iOS 17.0** | `project.pbxproj` 四处 `IPHONEOS_DEPLOYMENT_TARGET = 17.0`，README 明确要求 Xcode 26+ | 我们保持 iOS 16.0。上面 §3.1 的东西都不依赖 17，**不需要升最低版本**。 |
| **1 秒刷新 + 后台继续读传感器** | `PowerMonitor` 1s tick，后台靠 PiP 浮窗保活 | 我们的电池页是 2 秒 + 进后台暂停（H2），**保持 2 秒**，不要为了抄 MiniWatts 改成 1 秒——我们的 `collectDynamic()` 一次读全组 IOKit，1 秒太密。 |

### 3.3 许可证

MiniWatts 是 **Apache 2.0**。抄 UI 结构、配色数值、组件写法没问题（Apache 2.0 允许商用和改编），但要保留一份 NOTICE/版权说明（仓库根目录有 `NOTICE` 文件）。建议在我们 README 的致谢段加一行“电池详情页布局参考 MiniWatts（Apache 2.0）”。不要整文件复制——按我们的中文文案和 iOS 16 兼容性重写一遍。

---

## 4. 具体建议：电池详情页按 MiniWatts 风格重做，分段清单

前提：**页面结构从 `List` + 分组改成 MiniWatts 式“`ScrollView` + 一列 Panel 卡片 + `Backdrop` 背景”**（`PanelScroll` 单列，上限 760pt）。导航标题保持“电池详情”，inline 样式。2 秒刷新、显示文案规则（“未获得数据”/“没有权限”）、液态玻璃只加在控件层，这些现有规矩不变。

从上到下：

### ① Hero 面板（无标题 Panel，替代现有顶部玻璃大电量卡片）
- `PowerRing` 232pt，280° 开口圆弧 + 57 根刻度（照搬 §2.5 的数值）。
- **圆弧含义要改**：MiniWatts 的双弧是“输入功率 / 入电池功率”，我们没有输入功率，所以改成**单弧 = 电量百分比**（0–100%），颜色按充电状态：充电中绿色、平时蓝色（沿用现有配色逻辑）。
- 圆心大字：**电量 52pt**（现在是 34pt）+ `%` 20pt 灰；下面 caption 12pt = 充电状态（充电中 / 已充满 / 未充电）；再下面等宽 11pt 绿色 = 当前功率行（`充电功率 5.2 W` / `放电功率 1.1 W`，复用现有 `powerLineText`）。
- 圆环下方一排 `Pill`（`FlowRow` 自动换行）：充电状态（`bolt.fill`，充电中青、未充电灰）、低电量模式（如果系统开了，琥珀）、电池温度状态（按 §2.1 五档着色，如 `38.9 °C` 琥珀）。
- 保留液态玻璃：玻璃只包在 Hero 面板外层（现有做法是 `GlassEffectContainerIfAvailable` 包顶部卡片），不要包在 Panel 内部。

### ② Battery 面板（标题 `BATTERY` / 电池，图标 `battery.100`）
- `BarRow`：电量，右端 `95%`，下方副标题 = **充满还需 / 用完还需**（新功能，见 ④ 的预测算法；算不出时不显示副标题，不写假数）。
- 三列 `Metric`（20pt，照搬 Dashboard 的 Battery 面板）：
  - 电池电压 `4.06 V`（**新增显示**：`dx1PowerItem` 内部已经读了 `Voltage`，只需加一行取出来单独显示）；
  - 电池电流 `0.63 A`（**新增显示**：`InstantAmperage`，充电为正绿色、放电为负琥珀色）；
  - 电池温度 `28.5 °C`（现有值，按 §2.1 五档着色：<28 蓝、<34 绿、<39 黄、<44 橙、≥44 红）。
- 注意：MiniWatts 这三列是 HID 实测的轨电压/电流，我们的是 AppleSmartBattery 注册表值——数值来源不同，但显示形式一样。

### ③ Power path 面板（标题 `POWER PATH` / 功率流，图标 `arrow.triangle.branch`）
- 2×2 `Metric`（22pt）：
  - 左上“充电器输入”：**我们拿不到，显示 `—`**（MiniWatts 的 EmptyNote 做法：不要编数；可以加一行小字说明“需要 PMU 传感器，见 §5”——但按我们的文案规则，写“未获得数据”即可）；
  - 右上“入电池”：充电功率实测值（绿）；
  - 左下“放电功率”：放电时显示实测值（琥珀），充电时显示 `—`；
  - 右下“效率”：**算不出**（需要输入功率），显示 `—`，不要用假公式凑。
- `PowerFlowBar` 分流条：充电时只画“入电池”一段（输入未知，无法分流，条只显示绿色一段 + 标注“输入功率未知，无法拆分损耗”）；放电时整条琥珀（全部功率都去了系统负载）。
- 保留我们现有的三节点流向图（充电器 → 电池 → 系统）放在这个面板顶部——它是 BattGUI 风格，MiniWatts 没有，但和我们的三节点是一回事；节点样式改成 MiniWatts 的 Metric/Pill 配色（激活青/绿、闲置灰）。

### ④ Charge forecast 面板（新增，标题 `CHARGE FORECAST` / 充满预测，图标 `clock`）
- **不用新传感器**：只用我们已有的 2 秒电量采样，算电量上升斜率。
- 两列 `Metric`（22pt 绿）：到 80% `38m`（脚注“约 21:30”）/ 到 100% `1h 12m`。
- 出现条件（照搬 MiniWatts）：仅充电中、电量 <100%、未暂停时显示；否则整面板隐藏。
- 算法（照搬 MiniWatts `ChargeForecast` 的思路）：等电量动过两次才出预测（刚插上时显示 EmptyNote“等电量变化两次后再预测”）；80% 之后按典型充电曲线估算并注明“约略”；有充电上限/优化充电时注明“可能不到 100%”。
- 实现代价：ViewModel 里存最近 N 次电量采样（带时间戳），每 2 秒算一次斜率；不需要改数据层。

### ⑤ Capacity 面板（标题 `CAPACITY` / 容量对照，图标 `battery.100` 或 `archivebox`）
- 现有的 coconutBattery 式“当前 vs 设计”改成 MiniWatts `BarRow` 形式：
  - `BarRow`：当前容量，右端 `3200 mAh`，条 = 当前/设计；
  - `BarRow`：设计容量，右端 `3200 mAh`，条满格（参照）；
  - 一行 `Metric` 或 `DetailRow`：电池健康度 `98%`（绿/琥珀/红按 ≥90 / ≥80 / <80 分档）。
- 保留现有数值来源（`MaxCapacity` / `DesignCapacity`），只改排版。

### ⑥ Temperature 面板（新增，标题 `THERMAL STATE` / 温度状态，图标 `thermometer.medium`）
- **不要抄热力图**（只有一个电池温度传感器，画不出图——见 §5）。
- 改成 MiniWatts Thermal 页的“系统热状态”面板简化版：
  - 一行：26pt 热状态图标 + 24pt 大字状态（Nominal / Fair / Serious / Critical，`ProcessInfo.thermalState`，**公开 API**，不用新权限）+ caption 影响说明；
  - 下面 6pt 严重度条（绿→琥珀→红渐变）+ 四个 9pt 小标签（Nominal / Fair / Serious / Critical）；
  - 再下面三列 `Metric`：电池温度（现有值）/ 最热传感器（没有，`—`）/ 充电 IC 温度（没有，`—`）。——这两列 `—` 不好看，**建议只保留电池温度一列**，不要为了凑三列摆两个 `—`。
- 电池温度着色用 §2.1 五档。

### ⑦ This charge 面板（新增，可选，标题 `THIS CHARGE` / 本次充电，图标 `sum`）
- **不用新传感器**：在 ViewModel 里对已有功率采样做积分（每 2 秒一次）。
- 2×2 `Metric`（20pt）：充入电量 `0.42 Wh`（绿，电池侧积分）/ 充入 `128 mAh` / 峰值功率 `9.8 W` / 本次充电时长 `24m`。
- “充电器送出 Wh”算不出（无输入功率），不要放这一项。
- 出现条件：本次 App 打开后充过电才显示；否则显示 EmptyNote“插上充电器开始记录”。
- 实现代价：ViewModel 加累计器（App 在前台时积分，后台暂停——和现有 H2 定时器同一节奏）；不做持久化，关 App 清零（MiniWatts 是保存到 History 的，我们先不做历史记录）。

### ⑧ Live chart 面板（新增，可选，标题 `LAST 3 MINUTES` / 近 3 分钟，图标 `waveform.path.ecg`）
- `LivePowerChart` 照搬（高 130）：充电/放电功率曲线（单线，我们的功率只有一条线，不用双线；充电绿、放电琥珀，按正负分色或只画当前方向）。
- **Charts 是 iOS 16+，能用**。需要 ViewModel 存最近 90 次采样（2 秒 × 90 = 3 分钟）的环形缓冲。
- 图例一行：实线“功率”+ 右端采样数（如 `42 samples`，照搬 MiniWatts 的标题右端写法）。
- 这是可选的：如果觉得页面太长，可以先不做，①–⑥ 是必做，⑦⑧ 是加分项。

### ⑨ Details 面板（标题 `DETAILS` / 电池详情，图标 `list.bullet`）
- 现有的 6 行改成 MiniWatts `DetailRow` 样式：标签 13pt 灰左、值等宽 12pt 右、行间 0.5pt 分隔线、长值上下结构。
- 行内容不变（电池容量 / 设计容量 / 循环次数 / 电池温度 / 充电或放电功率 / 电池健康度），顺序不变。
- 电压、电流如果已在 ② 里显示，这里就不再重复（MiniWatts 的原则：同一数字不在两处重复出现）。

### 不建议搬的部分
- **5 标签结构**：我们的 App 是主列表 + 点进详情页，不是标签页 App。不要为了抄 MiniWatts 把电池详情页改成标签。
- **Adapter 页**（充电器名、PD 档位、线缆电阻）：数据全无，整页搬不了。
- **History 页**（充电会话记录、Wh 统计、线缆对比）：需要持久化 + 后台积分，现在不做；⑦ 的“本次充电”是轻量版，已够用。
- **Devices 页**：MiniWatts 自己都承认配件功能是死的（`BatteryCenter` 不回包），不要学。
- **浮动底栏胶囊**：那是 iOS 26 原生 TabView 外观，我们的电池页没有底栏，用不上。

---

## 5. 数据来源注意：MiniWatts 的数据，我们哪些拿不到、哪些要换数据源

### 5.1 数据对照表

| MiniWatts 的数据 | 它的来源 | 我们现在有没有 | 结论 |
|---|---|---|---|
| **充电器输入功率**（VQ0u × IQ0u） | HID PMU 传感器（`IOHIDEventSystemClient`，usage page 0xFF00，SMC 键 `VQ0u` / `IQ0u`） | ❌ 没有 | **最大缺口**。要加一整套 HID 传感器读取（枚举服务、按 SMC 键找、去重合并、过滤 NaN/哨兵值）。无线充电时本来就没有电流传感器（只有 `VQ1u` 电压），所以无线输入功率连 MiniWatts 也测不到。 |
| **入电池功率**（cellWatts） | **AppleSmartBattery 注册表 `Voltage` × `InstantAmperage`**（优先），HID 轨 `IQ0B` × `VQ0l` 备用 | ✅ 已有 | 就是我们的充电/放电功率（`dx1PowerItem`）。**MiniWatts 的“入电池”数和我们的是同一个数据源**，可以直接对标。 |
| **电池电压 / 电流** | 注册表 `Voltage` / `InstantAmperage`（mV / mA，除以 1000） | ✅ 已有（内部读，未单独显示） | 在 ② 里加两行 `Metric` 就能显示，不用改数据层。 |
| **电量 / 充电状态** | 注册表 `CurrentCapacity` / `Current Capacity`（powerd），`IsCharging` | ✅ 已有 | 一样。 |
| **电池温度** | HID **4 个 gas gauge 传感器取中位数**（TG0B / TG0C / TG0H / TG0V；TG0B 充电时偏高 1–13°C） | ⚠️ 只有 1 个 | 我们的 `Temperature` 键（注册表，/100 得 °C）是单点值，**中位数做法搬不了**。TG0B 偏高的坑值得记：如果以后接 HID，记得取中位数、不要取最大值。 |
| **循环次数 / 当前容量 / 设计容量 / 健康度** | 注册表 `CycleCount` / `MaxCapacity` / `DesignCapacity` | ✅ 已有 | 一样。注意 MiniWatts 的 CLAUDE.md 说 iOS 26/27 沙盒下 IOKit 注册表只剩两个键——但那是 **App Store 沙盒**的情况；我们的 App 是越狱/TrollStore 安装，注册表能读全（v1.2 已验证能读到）。 |
| **系统热状态** | `ProcessInfo.thermalState`（nominal / fair / serious / critical） | ✅ 公开 API | 直接加，不用新权限。MiniWatts 的 ThermalMonitor 就是包了一层这个。 |
| **充电器名 / 额定功率 / PD 档位** | IOKit 电源（`AppleRawAdapterDetails`、`UsbHvcMenu`） | ❌ 没有 | 要新增 IOKit 读取。注意：MagSafe 的电压×电流是**协商上限不是实测**（两个样本相隔几分钟都报 6800mV × 661mA，而入电池电流从 0.76A 掉到 0.51A）；USB-C 的同一对值等于 PD 档位最大值。只能当额定值用，不能当实时功率。 |
| **线缆电阻 / 压降 / 路径损耗** | 输入轨电压拟合（`PathResistance`）或“协商电压 − 端口电压”÷ 电流 | ❌ 没有 | 依赖输入功率，没有输入轨就全算不出。 |
| **放电功率** | **% 速率估算**：电量下降速度 × 电池总能量（用户在设置里填，或机型表：18 Pro Max 21.75Wh、17 Pro Max 19.7Wh、其他默认 15Wh） | ✅ 我们是**实测** | **我们的比 MiniWatts 准**。`InstantAmperage` 不充电时是负数（放电电流），`\|I\| × V` 就是实测放电功率。MiniWatts 明确写了“No discharge-current sensor exists”（CLAUDE.md）——它说的 HID 传感器里没有放电电流；但它自己的 cellWatts 用的注册表 `InstantAmperage`，理论上也能算放电，只是它选择了 % 估算路线（可能因为注册表电流在放电时更新慢/步进 5mA？未验证）。**结论：放电功率保持我们现在的实测做法，不要改成 % 估算。** |
| **峰值功率 / 会话 Wh / 充满预测** | 对已有采样做积分、取峰值、算斜率 | ✅ 可算 | 不用新传感器，ViewModel 里加累计和斜率计算即可（见 §4 的 ④⑦）。 |
| **30 个温度传感器 / 热力图** | HID 温度传感器（iPhone 17 上 75 个服务，温度分区 10 个：battery / charger / wirelessCoil / soc / storage / radio / display / camera / surface / other） | ❌ 没有 | 要 HID。且位置是示意不是实测（iOS 不给坐标）。只有一个电池温度时**不要硬画热力图**，用 §4⑥ 的严重度条代替。 |
| **充电暂停推断**（优化充电/充电上限） | 行为推断（充着电但功率≈0）+ powerd 状态 | ⚠️ 部分 | 我们的充电状态只有“充电中/已充满/未充电”，没有“暂停”态；可以按 MiniWatts 的办法推断（插着电、功率接近 0、电量 <100% → 暂停），但属于新逻辑，先不做。 |

### 5.2 几个容易踩的坑（MiniWatts 注释里明确写了的）

1. **输入功率可能是“半读”**：iPhone 18 Pro Max 在 >30W 时，输入电流传感器读数只有实际一半（第二条充电路径传感器覆盖不到）。MiniWatts 的做法是不修正数字，只在界面挂 `may read half` 警告 Pill。我们的机型是 iPhone 17 Pro Max（Suzuki 的主力机），README 说 17 Pro Max 没做过对照表验证——**如果以后接了 HID 输入功率，记得加这个警告逻辑，不要直接修正数字**。
2. **TG0B 偏高**：4 个电池温度传感器里 TG0B 充电时偏高 1–13°C；取最大值会虚高，MiniWatts 改取中位数。`PMU tcal` 恒定 51.8°C 是校准常数，不是真实温度，排最热时必须排除。
3. **iOS 27 同一个传感器出现两次**：每个 SMC 键通过两个服务发布，读数要取平均、不能相加。
4. **无线充电没有输入电流**：线圈只有电压 `VQ1u`，没有 `IQ1u`，所以无线输入功率测不到；MiniWatts 的表盘这时退回显示电池侧功率并标注“into battery”。
5. **充电器上报的电压电流是上限**：不要拿它当实时功率（见 §5.1 的 PD 档位行）。
6. **沙盒限制**：MiniWatts 的 CLAUDE.md 说 iOS 26/27 沙盒下电池健康、循环、容量读不到（IOKit 注册表被过滤）。我们的 App 走越狱/TrollStore 安装，不受这个限制——但如果以后有人用普通侧载装，`MaxCapacity` / `CycleCount` / `DesignCapacity` 会读不到，要按“未获得数据”处理（现在已经是这个逻辑）。

### 5.3 如果以后想补“充电器输入功率”（唯一的硬缺口）

- 要加的代码：`HIDSensors`（`IOHIDEventSystemClient`，usage page 0xFF00，枚举全部服务）+ `SensorProbe`（按 SMC 键 `VQ0u`/`IQ0u`/`VQ1u`/`IQ1u` 取值）+ `PowerSnapshot` 的合并逻辑（去重、NaN 过滤、双份服务取平均）。
- 工作量：这是 MiniWatts 核心代码量的大头（`Core/Sensors/` 7 个文件 + `Core/Model/PowerSnapshot.swift` 约 700 行），不是抄几个视图能解决的。**建议先做 §4 的 ①–⑥（纯视觉重做，不用新数据源），输入功率以后单独立项。**
- 替代方案（不接 HID）：充电器输入功率也可以用“电量上升速度 × 电池总能量”估算（就是 App Store 那些充电测速 App 的做法），但 MiniWatts 的 README 明确说这种估算“分钟级滞后，节流或暂停时全错”——**不要用估算冒充实测**，没有就显示 `—`。

---

## 附：文件索引（MiniWatts 仓库内，本次读过的文件）

- `MiniWatts/Features/RootView.swift`——5 标签 + `PageScaffold` + `TabPage` + `EmptyNote`
- `MiniWatts/Features/Dashboard/DashboardView.swift`——Power 页 + `PowerFlowBar` + `LegendDot` + `FlowRow`
- `MiniWatts/Features/Thermal/ThermalView.swift`——Thermal 页（状态面板、严重度条、分区 BarRow）
- `MiniWatts/Features/Adapter/AdapterView.swift`——Adapter 页 + `DetailRow` + `ProfileRow` + `RailRow`
- `MiniWatts/Features/Sessions/SessionsView.swift`——History 页 + `SessionRow` + `SessionDetailView`
- `MiniWatts/Features/Devices/DevicesView.swift`——Devices 页（配件功能已死，仅作结构参考）
- `MiniWatts/Design/Theme.swift`——全部配色、字体 helper、`mwTemperature` 五档、`mwPower`
- `MiniWatts/Design/Components/PowerRing.swift`——232pt 双弧圆环 + 57 刻度
- `MiniWatts/Design/Components/PanelLayout.swift`——`PanelScroll` / `PanelColumns`（960pt 双列断点）
- `MiniWatts/Design/Components/Charts.swift`——LivePowerChart / SessionPowerChart / SessionClimateChart / Sparkline / LiveTemperatureChart
- `MiniWatts/Design/Components/DeviceHeatMap.swift`——热力图 + `TemperatureScale`
- `MiniWatts/Design/Components/Backdrop.swift`——`Backdrop` + `Panel` + `Metric` + `Pill` + `BarRow`
- `MiniWatts/Core/Model/PowerSnapshot.swift`——传感器到功率的换算（`VQ0u`/`IQ0u`/`IQ0B`/`VQ0l`、注册表 `InstantAmperage`）
- `MiniWatts/CLAUDE.md`——数据源说明、传感器坑（半读、TG0B、tcal、双份服务、无线无电流、放电 % 估算）
- `docs/screenshots/power.jpg` / `thermal.jpg` / `adapter.jpg` / `history.jpg`——四张实机截图（已看过，与源码一致）
- 我们这边对照：`~/workspace/SystemInfo/SystemInfo/BatteryDetailView.swift`（现有电池详情页）、`SystemInfo/DeviceInfo+DeviceExtras.swift`（`dx1PowerItem`、`MaxCapacity` / `DesignCapacity` / `CycleCount` / `Temperature` / `InstantAmperage` / `Voltage` 的读取位置）
