# Apple Watch 工程实施计划 v1

日期：2026-11-07。当前阶段：用户选择免费本地测试版，真实云同步暂不验收。原生 Watch-only 工程和本地源码已写入，28 项源码测试、watchOS SDK 类型检查及 Xcode 工程解析通过；完整 app 编译/运行、签名、安装及实机验证尚未完成。本文把待验证条件列为阶段检查，不把浏览器演示当作原生能力的证据。

## 目标与首版范围

- Mac 负责规划、分类、复杂编辑和与 Apple 提醒事项的现有集成。
- Watch 保存近期任务与计划，发出本地通知，支持开始、暂停、稍后、进度、完成步骤/整项以及少量时间调整。
- 已同步并登记的提醒不依赖 Mac 持续运行。通知显示仍受 watchOS 权限、专注模式和系统投递规则约束。
- 首版落实原型中的核心流程与状态；表盘小组件、语音新增、按空闲时间推荐仍是后续扩展，不计入首版验收。
- 不增加完整 iPhone 产品界面。先验证独立 Watch + CloudKit 路线；iPhone 桥接仅在实测揭示具体需要后评估。
- 用户已明确选择暂不付费，先做具有 7 天签名期限的本地测试版，真实云同步暂不验收。当前不建立 CloudKit capability 或 Mac 同步接入；保留未来产品的同步目标，不能用本地版完成替代长期安装和云同步验收。

## 最终交付标准（用户 2026-11-07 明确补充）

目标是安装在用户实际 Apple Watch SE 上即可日常使用，并完成真实同步验收。工程骨架、虚构数据、浏览器原型、模拟器运行或云端上传成功都不是最终交付。

### 必须通过的实机验收

- [ ] 签名后的 Watch app 已安装到用户的 SE；脱离 Xcode 调试器仍能启动并使用。记录安装渠道、签名/构建有效期和续期方式，不把临时测试签名当作无需维护的长期安装。
- [ ] Mac 新增/调整计划后，Watch 取得正确任务、时段、截止日期和步骤；旧通知被替换或取消。
- [ ] Watch 开始、暂停、稍后、更新进度、完成步骤和完成整项，经 Mac 的现有业务入口正确应用，并取得确认回执。界面区分本地已记录、待同步与两端已确认。
- [ ] 联网且两端应用处于可执行状态时，首轮测试以常用单项操作 10 秒内可见、恢复连接并主动同步后 30 秒内收敛作为体验目标；记录实际延迟及失败原因。未达到时优化或调整方案，不能通过改变“同步完成”的含义绕过。此目标不等于 Apple 的后台实时投递保证。
- [ ] 断网期间操作持久化；退出/重启后仍能补发；重新联网且获得执行机会后，两端最终一致，无静默丢失或重复应用。
- [ ] Mac 休眠期间，已同步登记的 Watch 通知能在系统允许时正常出现，Watch 的修改保留为待同步；Mac 唤醒运行后处理并回传结果。休眠中的 Mac 不被描述为已经应用修改。
- [ ] Watch 锁屏、回表盘、切换系统界面以及系统回收/重启不丢失计时与编辑草稿；计时恢复不重复计算投入时间。
- [ ] 同一任务同日两个计划独立；完成步骤、结束本次和完成整项不串用；修改提醒不改 deadline；冲突/删除不复活旧任务；撤销及失败重试可恢复。
- [ ] 覆盖通知权限拒绝、专注模式、旧快照、云端未登录、同步错误、恢复连接和前后台变化；错误可见且可恢复，正常健康状态不常驻占据工作界面。
- [ ] 不破坏现有 Mac 任务、分类复核、手动计划、availability 提醒及草稿行为；在实际设备上完成一轮日常使用验收，并记录未通过项。

### 需要用户参与的项目

2026-11-07 用户已确认（用户提供，尚未通过设备工具读取）：

- Apple Watch SE 第二代，watchOS 26.6（23U67）。
- Mac 与配对 iPhone 使用同一个 iCloud Apple 账号，并已开启 iCloud。
- 当前没有 Apple Developer Program 付费会员；没有据此推断用户拒绝付费或拥有其他可用团队权限。

账号路径已决定：暂不付费，先保留免费本地测试。实际签名和安装由用户通过 Xcode/Personal Team 验证；本阶段不验收真实云同步或长期部署。同一 iCloud 账号不等于应用已具备 CloudKit 开发权限。不得自动购买会员或改用其他付费服务。

到设备阶段，由用户在 Xcode 登录账号、选择团队，并在 iPhone/Watch 上完成配对、信任、开发者模式和通知授权等系统确认。无需向助手提供密码、验证码或私钥。账号能力未确认时仍可开发共享包、工程配置和本地测试；云端真机验收必须等待对应能力就绪。

安装方式也需可持续：Apple 当前说明免费 Personal Team 的设备安装描述文件 7 天到期，需要重新构建安装，因此不能把这种方式直接当作“装好后长期直接可用”的完成方案。付费会员/容器能力和适用的分发方式应在签名阶段确认；本次不自动购买或注册任何付费服务。

## 已核对的工程事实

- 仓库根目录是 `/Users/zhangwenxin/Desktop/AI/TaskReminders/TaskReminder`。
- 根 `Package.swift` 当前只声明 macOS 13 及以上的 executable/test target，没有 Xcode 工程、Watch target 或 CloudKit entitlement。
- 本机 `xcodebuild -version` 返回 Xcode 27.2；`-showsdks` 列出 watchOS 27.2 和 watchOS Simulator SDK。未据此声称模拟器运行时、签名或真机配对已经可用。
- `TaskReminderWatch/` 已创建。交互原型保留在 `TaskReminder/.superdesign/watch-companion/`。
- 现有 `CoreDataStack` 使用本地 `NSPersistentContainer`；Apple 提醒事项由 EventKit 同步。它们不等于已经有跨设备的 TaskReminder 数据同步。
- 当前提醒导入使用 `calendarItemIdentifier`；跨设备协议需要独立稳定身份，不能直接假定这些本地标识可在 Watch 上解析。
- 现有 `DailyPlanBlock.id` 已区分同一任务的不同工作时段，必须保留此语义。
- `FocusTimer.swift` 中的纯计时状态可作为行为参考；其后半部分还有 Mac 业务依赖，不能把整个文件直接搬进 Watch target。

## 代码放置与 Xcode 接入

当前本地阶段结构：

```text
TaskReminder/                    # 仓库根
├── Package.swift                # 原 Mac 入口不变
├── TaskReminder/                # 现有 Mac 源码，本轮未修改
├── TaskReminderWatch/
│   ├── TaskReminderWatch.xcodeproj/  # 已创建：独立 Watch-only 本地 target
│   ├── App/
│   ├── Views/
│   ├── Notifications/
│   ├── Persistence/
│   ├── LOCAL_TESTING.md
│   └── IMPLEMENTATION_PLAN.md
└── TaskReminderShared/
    ├── Sources/TaskReminderShared/
    └── Tests/TaskReminderSharedTests/
```

- 当前仅建立 TaskReminderWatchLocal target，不重建或替换电脑端 App；Mac app target 和统一云同步工程留到后续账号条件具备的阶段。
- Watch 本地 target 最低 watchOS 26.0，对应用户报告的 SE 第二代 / watchOS 26.6。共享 Foundation 包继续保留 macOS 13、watchOS 10 支持。
- 当前没有 CloudKit entitlement、开发团队凭据或远程依赖；共享包通过本地相对路径引用。
- 当前使用持久化 LocalWatchDocument 保存虚构任务、计划、计时、草稿和一次撤销；不会把这些样例写入 Mac 或 Apple 提醒事项。原待同步队列保留为后续基础，当前未当作真实传输使用。
- 后续云阶段再按 Mac 现有业务入口、UUID 映射、同一 CloudKit 容器与真实确认回执接入；以下同步协议/阶段验收在该阶段执行，不冒充当前已完成。

## 数据与操作协议

先确定小协议，再写页面。Mac 维护任务和计划的权威状态；Watch 可离线执行本地提醒/计时，并提交可追踪的修改命令。

| 数据 | 最小内容与约束 |
|---|---|
| TaskProjection | 独立 UUID、标题、截止日期/是否含时刻、进度、完成状态、当前步骤、revision |
| PlanBlockProjection | 独立 blockID、taskID、开始/结束、该时段状态、该时段 snooze、revision |
| FocusSession | sessionID、taskID、可选 blockID/stepID、开始/预计结束、暂停剩余量、状态 |
| WatchCommand | 唯一 commandID、目标 ID、动作、只包含被改字段的载荷、baseRevision、来源设备 |
| CommandResult | commandID、已应用/冲突/拒绝、原因、最新 revision；不能把“已上传”等同于“Mac 已应用” |
| Deletion marker | 表示已删除的任务/时段，防止离线设备把它们重新创建 |

实现约束：

- 本地 UUID 映射到 Mac 的 EventKit ID；重导入/重建映射不得静默匹配同名任务。必要时要求重新关联，不更新错误的提醒事项。
- 命令可重试但只应用一次；重启后恢复队列和处理确认。
- 每个字段按意图更新，不能用 Watch 的旧整份任务覆盖 Mac 的新数据。修改了同一字段且版本冲突时保留两边证据，返回冲突结果，不静默按设备时钟覆盖。
- snooze/开始/结束本次操作携带 blockID，不能误改同任务的另一个时段；修改提醒、修改计划和修改截止日期分别处理。
- 进度达到 100%、结束一次专注、完成一步和完成整项是不同命令。只有完成整项才取消该任务所有后续提醒。
- 操作先持久化，再显示本地已记录；Mac 休眠时显示待同步。完成结果只能在 Mac 确认后标记为已同步。

## 开发顺序与阶段验收

### 1. 工程骨架与共享协议

当前进度（2026-11-07）：共享快照/操作协议、字段校验、持久化待同步队列及本地任务/计时/通知请求/草稿状态已实现；28 项源码测试通过。原生 Watch-only 工程已建立，Xcode 能解析其本地包和 scheme，SwiftUI/通知源码通过 watchOS 26 SDK 类型检查。尚未完整 app 编译、签名、运行或安装；Xcode/真机反馈前不把原生页面标为已验证可用。

创建共享包及源码单元测试，建立两 app 的 Xcode 工程配置。Watch 先用虚构任务启动一个最小页面。Mac 仍通过原 Swift Package 测试入口验证。

验收：共享包不依赖 Mac 专属 API；现有 Mac 检查通过；Xcode 中能选择两个 app target；向用户提供模拟器/Xcode 验证步骤。账号与签名准备不阻止先写纯模型和测试。

### 2. 优先跑通一个任务的真实链路

1. Mac 导出一个用户明确选中的测试任务/计划到 CloudKit 私有数据库。
2. Watch 获取并持久化快照，在本机登记一个近期通知。
3. 用户让 Mac 休眠，Watch 应在符合系统通知条件时提醒；不依赖后台定时轮询碰巧唤醒。
4. Watch 点完成：本地记录、取消相关通知、写入待处理命令。
5. Mac 恢复运行后通过现有业务/同步入口应用命令，发布确认。
6. Watch 收到确认，清除待同步标记；重复投递同一命令不重复写入。

验收：真机演示以上闭环，另测断网、重复提交、Mac 休眠、Watch 重启后的恢复。确认后才扩大到其余页面；此阶段不宣称云端实时性或零丢失。

### 3. 近期提醒缓存与通知生命周期

在系统容量允许时，先覆盖至少未来 48 小时的已确认计划和适用截止提醒；接近容量时保留最近的事件，并在按需连接详情中显示实际覆盖到何时。通知 ID 包含任务/时段身份，修改或删除时取消旧请求、登记新请求。

在启动、回前台和系统允许的后台更新时补充数据。CloudKit 通知作为更新信号，不能作为准点执行的唯一条件。没有收到的新计划和修改，离线 Watch 无法提前知道。

验收：已缓存通知跨 Mac 休眠继续有效；取消/改期仅影响对应请求；过期事件不堆积补发；日期、时区变化及无具体时间的 deadline 有明确定义。

### 4. 第一版原生页面与表冠操作

按日常路径实现：提醒与今日列表 → 开始/暂停/继续/结束 → 记录进度与步骤 → 少量时间编辑 → 待同步/失败/空状态/授权。

- 使用系统通知承载提醒：简短通知由系统决定，详细通知展示任务及适用动作；需要编辑或进入专注时再打开对应 App 页面。不照搬浏览器的假系统界面。
- Crown 旋转用于滚动和调整焦点字段；触屏用于选择与明确操作。系统负责 Crown 按下和侧键，不实现 App 内的模拟表盘/控制中心。
- 草稿只在明确保存时提交。回表盘、锁屏、切换系统界面、App 暂停/恢复不自动提交；在必要的持久化点保存草稿本身，防止系统回收导致丢失。
- 计时按持久化的时间状态恢复，不要求后台每秒运行；到点只结束当前阶段，不自动完成任务或启动下一段工作。

验收：小尺寸 SE 上主要提醒/计时信息可一眼看到；日期/时/分焦点明确；计时结束不会清掉正在编辑的草稿；三种完成语义与撤销正确。

### 5. 与电脑端协调、冲突和回退

Mac 保留现有计划优先、普通 availability 自动提醒、独立新任务分类复核等规则。首版 Watch 不重新实现一套实时自动选任务引擎。

同一提醒可在 Mac 确认 Watch 已登记且状态有效时由 Watch 优先承载；状态不明时保留 Mac 的必要回退。不用一个全局静音来替代逐提醒协调。网络分区时无法同时保证绝不重复和绝不漏报，应优先保留提醒并披露待同步状态。

验收：另一时段不受本次 snooze 影响；过期命令/已删除目标不会复活数据；同字段冲突可恢复；不同字段修改可合并；失败重试和 Undo 不污染现有 Mac 草稿或新任务复核。

## 仍需在设备与账号阶段确认

| 项目 | 何时确认 | 未满足时的处理 |
|---|---|---|
| Xcode 实际识别/配对的设备与系统 | 首次真机连接时 | 已知用户设备是 SE 第二代 / watchOS 26.6；如工具结果不同先核对，不重复询问已提供的信息 |
| 有效开发者团队、App IDs、CloudKit 容器权限 | 第二阶段云端闭环前 | 用户已选免费本地阶段；云端阶段延期，不要求密码或私钥 |
| 设备实际 iCloud 可用性与网络条件 | 第二阶段 | 已确认 Mac/iPhone 同账号；连接失败时区分账户/容器权限与网络原因 |
| 模拟器运行时、真机连接/签名 | 首次 Xcode 验证 | 提供对应 Xcode 操作，不默认安装组件或部署 |
| CloudKit 的实际更新延迟与后台行为 | 第二阶段及回归 | 保留本地通知与持久化队列；根据具体失败证据再评估薄 iPhone 桥接 |

## 验证、提交与交付边界

纯模型、队列去重、字段冲突、独立时段、通知请求替换、计时恢复用源码测试。SDK 编译检查不替代真机通知、CloudKit、锁屏与休眠验证。按阶段小提交，保留可用的 Mac 测试入口。

共享基础源码已开始实现；后续按阶段修改源码并跑对应检查，再交给用户用 Xcode 验证。本次用户已把最终安装到实际 Watch 并直接可用纳入交付范围；在具备签名条件、源码检查和 Xcode 验证通过后完成 Watch 安装及实机验收。不据此替换已安装的电脑端 App、购买会员、公开分发或推送 Git。

## 官方依据

- [独立 watchOS App 与 CloudKit](https://developer.apple.com/documentation/watchos-apps/creating-independent-watchos-apps)：独立 Watch app 可直接取得云端数据，不必有完整 iPhone app。
- [启用和接收通知](https://developer.apple.com/documentation/watchos-apps/enabling-and-receiving-notifications)：Watch 可登记自己的本地通知。
- [后台更新通知的限制](https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app)：后台投递不保证及时，不作为精确定时器。
- [Digital Crown](https://developer.apple.com/design/human-interface-guidelines/digital-crown)：旋转用于 App 交互；按压留给系统。

- [开发者账号与 Personal Team 有效期](https://developer.apple.com/help/account/basics/about-your-developer-account)：免费个人团队安装的描述文件有 7 天期限。
- [设备开发者模式](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)：Xcode 真机运行需要设备端确认。
- [watchOS 能力与会员类型](https://developer.apple.com/help/account/reference/supported-capabilities-watchos/)：能力配置需要结合账号及平台确认。

- [启用 CloudKit 的账号前提](https://developer.apple.com/documentation/cloudkit/enabling-cloudkit-in-your-app)：添加 iCloud 能力前需要有效 Apple Developer Program 会员及相应权限。
- [Apple Developer Program](https://developer.apple.com/programs/)：2026-11-07 核对的标价为 99 美元/年；实际结算及是否加入由用户决定。

## 本地阶段交付与下一步

本轮交付是原生 Watch-only 源码与可由 Xcode 打开的工程配置，详见 LOCAL_TESTING.md。用户下一步选择 Personal Team 和 SE，执行 Run 并验证通知、表冠、计时/草稿恢复。按 source-first 流程等待 Xcode 反馈；当前未生成、安装或更换 App，未实际接通 Mac 或云同步。
