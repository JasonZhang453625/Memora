# 账号与同步 v3 接口说明

更新于 2026-12-15。保留原文件路径供既有链接使用。[原始交接要求](https://github.com/JasonZhang453625/Memora/blob/v2.9.0/docs/SERVER_AUTH_SYNC_AGENT_PROMPT.md)记录早期设计。实际用户行为见[账号规则](ACCOUNT_DATA_RULES.md)，发布范围见[版本对照](CURRENT_STATUS.md)。

## 请求与身份

同步使用 HTTPS 和经验证的账号会话。请求带 `X-Memora-Sync-Protocol: 3`。服务端从认证上下文确定账号与设备，客户端提交的标识只用于校验。日志与问题报告中请省略令牌、完整负载和私人正文。

[协议定义](../lib/data/services/sync_protocol.dart)中，实体信封格式为 `memora.sync.entity`，信封的 `schemaVersion` 为 1，包含 `accountId`、`collection`、`itemId` 和 `data`。读取时校验信封与事件是否匹配。协议 v3、信封版本、实体版本与托管对话协议 v4 分别演进。

| 接口 | 用途 | 客户端处理 |
| --- | --- | --- |
| `GET /sync/bootstrap` | 获取全量快照 | 按游标分页，在快照应用完成后更新增量起点 |
| `POST /sync/push` | 批量提交本地修改 | 每批最多 50 条，按 `clientEventId` 关联结果，分别处理 applied、duplicate、conflict |
| `GET /sync/pull` | 按 since 增量拉取 | 每页最多 500 条，处理后持久化进度，继续读取后续页 |
| `GET /sync/status` | 查询服务端状态 | 诊断时结合本机待发送队列、上次同步和冲突数量判断 |

## 本地修改如何到达另一台设备

1. 本机持久化业务数据，使用[发送队列](../lib/data/services/sync_outbox_service.dart)保留未确认的修改。首次同步核对云端快照。后续由[同步服务](../lib/data/services/sync_service.dart)分批推送和拉取。
2. 核心集合包括 `articles`、`folders`、`filter_groups` 和 `app_settings`。同步的是笔记和相关结构化数据，附件原件和向量索引另行保存在本机。[负载策略](../lib/data/services/sync_payload_policy.dart)过滤历史敏感字段。
3. [远端应用服务](../lib/data/services/sync_apply_service.dart)处理拉取结果。[基线副本](../lib/data/services/sync_shadow_service.dart)保留对比依据。并发修改按基线、本地和远端进行三方合并，无法安全合并时交给[冲突处理](../lib/data/services/sync_conflict_service.dart)。
4. 另一台设备完成拉取并应用后才能看到变化。服务器接受推送、设备收到数据和界面加载成功应分别检查。

## 开发中的兼容扩展

| 变化 | 行为与限制 |
| --- | --- |
| 本地隔离 | 每次只挂载一个资料库。切换身份后旧请求不能向新资料库写入。自动同步开关按本机账号保存，忽略远端和备份中的旧值。 |
| 处理中的记忆 | 暂缓该条上传，不阻塞其他条目。完成或失败后同步已保存的最终状态。手动和自动同步使用相同判断。 |
| 对话能力协商 | 兼容服务端在快照响应中声明 `chatHistoryVersion: 1`。没有该声明时暂缓发送对话。先升级服务端，再交付依赖该能力的客户端。 |
| 对话历史回补 | 已有 v3 游标的设备使用 `GET /sync/bootstrap?scope=chat` 补齐历史，不覆盖原增量游标。 |
| 对话内容 | `chat_threads` 存标题、预览、时间和置顶状态。`chat_messages` 存已完成的非系统消息、引用和反馈。生成中的回复、工具事件、任务恢复信息、附件原件及本地路径不进入对话历史同步。 |

同步内容可由服务端读取。关闭自动同步不会删除已上传的数据，也不会禁用托管 AI。跨设备展示对话历史不赋予另一台设备执行原任务或确认原编辑草稿的权限。

## 排查顺序

- **看不到记忆**　先核对两台设备的账号和版本，再检查来源设备的处理状态、待发送修改和冲突。最后检查接收设备的游标及本机应用结果。
- **只有对话缺失**　先确认客户端版本和服务端能力，再区分历史回补、增量事件和仍在生成的消息。
- **重新登录后资料不同**　确认当前打开的资料库、升级时的旧库归属和自动同步选择。先保留本机副本，避免通过清空本地数据排查未上传的修改。

回归入口包括[协议](../test/sync_protocol_test.dart)、[队列](../test/sync_outbox_service_test.dart)、[事件应用](../test/sync_apply_service_test.dart)、[三方合并](../test/sync_conflict_service_test.dart)与[同步流程](../test/sync_service_test.dart)。双机验收见[路线图](ROADMAP.md)。

[返回文档导航](README.md)
