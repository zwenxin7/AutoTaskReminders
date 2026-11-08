# TaskReminderWatch · 免费本地测试版

用户选择先不付费：本阶段只做可用 Personal Team 尝试安装、具有 7 天签名期限的原生本地测试版，真实云同步和长期安装暂不验收。

用 Xcode 打开 **TaskReminderWatch.xcodeproj**，选择 **TaskReminderWatchLocal**。运行和手表验证步骤见 [LOCAL_TESTING.md](LOCAL_TESTING.md)。当前只完成源码/工程配置检查，尚未生成、运行或安装 App。

已写入源码的本地流程：明确载入虚构任务、独立计划、系统本地通知及动作、开始/暂停/继续/结束计时、进度与步骤、时长/提醒/截止日期草稿、表冠焦点调整、保存/取消/撤销和重启恢复。数据只存此表，不读写真实 Mac 任务，也不显示虚假的同步成功。

28 项共享源码测试、watchOS 26 SDK 类型检查、Xcode 工程配置解析已通过；实际 UI、签名和通知表现等待 Xcode/SE 验证。最终完整产品的同步目标仍保留在 [工程实施计划](IMPLEMENTATION_PLAN.md)，不因为本地版可运行而标记完成。

浏览器原型仍在 `../TaskReminder/.superdesign/watch-companion/`，共享纯模型与测试在 `../TaskReminderShared/`。
