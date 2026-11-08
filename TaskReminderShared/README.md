# TaskReminderShared

Mac / Apple Watch 共用的 Foundation-only Swift 包。正式源码基础，当前原生 Watch target 只使用虚构本地任务，尚未接入真实 Mac 任务或 CloudKit。

## 已实现

- 带独立任务/时段身份和版本号的快照、字段级操作意图与电脑确认结果。
- 进度、日期和时长的协议边界校验；进度 100%、结束本次、完成步骤和完成任务保持独立。
- actor 串行管理的本地持久化待同步队列，成功落盘后才更新可见内存状态。
- 待上传、等待电脑确认、需要处理冲突三种状态。上传成功不等于两端同步完成。
- 未确认操作跨重建恢复；相同待处理命令不重复入队；未知或重复回执不影响其他命令。
- 冲突、删除拒绝、写入失败和损坏/未知版本队列不会被静默当作成功或清空。

## 验证

2026-11-07：28 项源码测试全部通过（13 项队列 + 15 项本地状态/计时/通知请求/持久化）；共享源码和原生 Watch SwiftUI/通知源码通过 watchOS 26 Simulator 目标的 SDK 类型检查。Xcode 能读取新 Watch 工程和 scheme。没有生成、安装或启动 App。

从本目录运行 `xcrun swift test`，或用 Xcode 打开本目录的 `Package.swift` 运行共享包测试。测试仅使用临时文件。

## 原生本地阶段

LocalWatchState.swift 提供本地任务、独立计划、时间锚点计时、通知请求、进度/步骤/整项语义及可恢复的草稿/Undo 文档。Watch-only Xcode target 和原生页面/通知控制器已写入 TaskReminderWatch/，尚待 Xcode 实际运行验证。

Mac 接入、跨端 UUID 映射、CloudKit 传输、Mac 端去重/应用事务、签名安装和真实同步仍未完成。本地文档和待同步队列都不单独构成双向同步系统。
