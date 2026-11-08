# TaskReminderWatch

Apple Watch 伴随端的源码目录。后续在 Xcode 中创建 watchOS App target，并将手表端源码放在这里。

目前仅建立目录，尚未创建 target 或实现正式功能。交互原型保留在 `../TaskReminder/.superdesign/watch-companion/`。

工程结构、同步协议、开发顺序与阶段验收见 [工程实施计划](IMPLEMENTATION_PLAN.md)。计划已整理，共享数据协议和持久化待同步队列已开始实现，见 `../TaskReminderShared/`；Watch app target、真实同步和安装尚未完成。
