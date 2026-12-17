# 当前实现与发布边界

下表比较 [v2.9.0 源码](https://github.com/JasonZhang453625/Memora/tree/v2.9.0) 和 v2.9.5。安装包及更新状态以 [GitHub Releases](https://github.com/JasonZhang453625/Memora/releases) 与应用内检查更新为准。

| 场景 | v2.9.0 源码 | v2.9.5 行为 |
| --- | --- | --- |
| 换账号 | 同步请求区分账号，本机资料仍可能共用 | 访客和每个账号单独打开资料库，退出时重建页面和服务 |
| 新增记忆 | 处理期间可能产生多次同步修改 | 对单条处理中记忆暂停上传，结束后发送最新保存版本 |
| 自动同步 | 默认关闭，开关属于设置数据 | 每台设备按账号独立选择，云端及备份不覆盖 |
| AI 对话 | 本地保存历史，托管任务可恢复 | 兼容服务端支持对话与已完成消息的双向同步 |
| 文件夹 | 模型提出建议，等待确认 | 未指定时自动匹配已有文件夹，手动选择优先 |
| 处理进度 | 有处理队列与阶段状态 | 列表和详情显示同一阶段，摘要可读后在应用内提醒 |

## 个人 Agent 记忆

v2.9.5 的[云端 Agent P1 与 P2](CLOUD_AGENT.md) 支持账号级长期记忆、自动评估、历史对话检索和已同步资料库的查读与编辑。服务端协商 `agent.cloudAgentVersion = 1`，普通聊天即可使用，不显示记忆记录时间。未同步资料与旧服务端继续支持[原设备路径](PERSONAL_AGENT_MEMORY.md)。笔记自动学习需要单独授权，笔记修改需要确认。K80 独立测试包已通过合成账号、隔离服务端、真实模型联调和跨会话回读。

**开发中的[长期记忆](PERSONAL_AGENT_MEMORY.md)** 在云端按会话增量评估，经独立复核后写入。按事项区分进展、结束、意向和已确认结果，支持跨周弱偏好复盘、按问题筛选及跨设备冲突待确认。设备只保留兼容操作和同步，不再从普通聊天与笔记推断长期事实。沿用 v4 对话、v3 同步和 v1 个人记忆条目。[云端处理细节](CLOUD_AGENT.md#p1-长期记忆)列出了可用条件、成本和有效期。上面的 v2.9.5 K80 结果不覆盖本次改动。

## 账号与同步升级

完整行为见[账号规则与验收场景](ACCOUNT_DATA_RULES.md)。`AccountVault` 按身份打开 Hive 资料库。未上传的修改、附件、草稿、索引和任务保留在原资料库。升级逻辑对应 `test/account_vault_test.dart`。

升级时原有数据保留在原位置。优先沿用原同步资料库的归属，缺少绑定时检查同步游标、待发送记录和对话中的账号信息。只有一个账号时归入该账号，出现多个候选且无明确绑定时保留原库并暂不挂载。完全没有历史归属信息时沿用升级时的登录身份，未登录则作为访客资料。此机制不会拆分旧版已经混存的数据，也不会清理已上传的云端记录。

先部署支持 `chatHistoryVersion: 1` 的后端，再更新客户端。已有 v3 设备首次升级通过 `/sync/bootstrap?scope=chat` 补齐历史对话，保留原增量游标。同步包含标题、置顶、预览、用户消息、已完成的回复、引用和反馈。删除对话会同步到其他设备。聊天附件文件、提取缓存、思考过程、工具事件和任务恢复信息不会随聊天记录上传。同步使用 HTTPS，服务端可读取同步的对话正文。旧服务未声明支持时，客户端暂缓发送聊天记录。

## 摘要与本机处理

新摘要流程按 `/ai/capabilities` 中当前模型的 `summary.article@1` 能力启用。先部署兼容后端，再更新客户端。尚未启用该能力时，单块原文直接交给 `summary.final`，多块仍由客户端按旧协议处理。已有任务按原绑定恢复。纯手写笔记继续跳过 AI，用户备注不随来源正文送入摘要。

v2.9.0 客户端创建 `summary.article` 任务时，将摘要偏好 `summaryVerbosityIndex` 映射为 `style`（1 为 `detailed`，其余为 `brief`）。后端在 Admin → Agent 管理 → Prompt 管理 → 记忆风格中分别配置整篇和分块的风格提示词与输出上限。旧配置缺少 `summaryStyles` 时自动使用默认值。

- 新任务在服务端接收正文后独立运行。每块最多 12,000 个 UTF-16 单元，整篇上限为 204,000 个单元，另受请求体限制。单块一次生成标题、结构化摘要、标签和文件夹建议。多块最多并行处理两块，分块结果加密保存，最后按原顺序合并。提交时按单块 1 次、多块按有效块数加 1 次预扣摘要额度。相同幂等请求和服务重启续跑不重复扣额。
- 来源抓取、文件提取、识图、设备落库和本机索引仍需设备执行。应用回到前台后取回结果。旧流程中已生成的摘要和标签分阶段保存，后续分类失败可从对应阶段重试。

## 源码与回归入口

| 能力 | 核对实现 | 相关测试 |
| --- | --- | --- |
| Android 分享、混合笔记、附件 | [添加记忆](../lib/features/add_passage/add_passage_screen.dart) · [笔记契约](NOTE_EDITOR.md) | [导入与编辑](../test/article_lifecycle_test.dart) |
| 提取、摘要、重试、前台恢复 | [处理流水线](../lib/data/services/processing_pipeline.dart) · [队列唤醒](../lib/shared/widgets/processing_queue_host.dart) | [阶段测试](../test/processing_pipeline_test.dart) · [恢复](../test/processing_queue_host_test.dart) |
| Android 本地混合检索 | [本机向量](../lib/data/services/device_embedding_service.dart) · [分块](../lib/data/services/passage_chunks.dart) · [召回](../lib/data/services/retrieval_service.dart) | [向量与关键词](../test/embedding_retrieval_test.dart) · [子块与引用](../test/device_embedding_test.dart) |
| 对话、工具和附件 | [托管任务](../lib/data/services/hosted_agent_service.dart) · [附件处理](../lib/data/services/chat_attachment_pipeline.dart) | [恢复](../test/chat_background_recovery_test.dart) · [附件](../test/chat_attachment_pipeline_test.dart) |
| 登录、同步和冲突 | [认证](../lib/data/services/auth_service.dart) · [同步](../lib/data/services/sync_service.dart) · [冲突](../lib/data/services/sync_conflict_service.dart) | [同步](../test/sync_service_test.dart) · [冲突](../test/sync_conflict_service_test.dart) |
| 存储与备份 | [记忆模型](../lib/data/models/passage.dart) · [JSON 备份](../lib/data/services/backup_service.dart) | [存储迁移](../test/storage_migration_service_test.dart) |

## 服务与验证范围

- [开发版云端资料库](CLOUD_AGENT.md#开发版的混合检索)按账号独立生成文章和段落向量，查询时合并关键词和语义排名，按来源版本读取命中上下文。模型失效或后台正在补建时仍可查关键词。Agent 管理页分别统计资料向量、长期记忆和历史候选。需要先完成后端迁移及部署。
- Android 使用随包的量化 BGE-small-zh-v1.5 模型。开发版保留文章向量，另为概述、各条要点、结论和已保存的原文分块建立向量。长段落在 256～384 个 Unicode 码点间优先按标题、段落和句末切分，普通相邻块重叠 56 个码点。旧索引自动补建，向量不可用时仍可按关键词召回。手写备注不参与索引，向量不进入同步或 JSON 备份。普通聊天检索可将命中的有限原文片段交给托管模型。
- 聊天使用 v4 和 `memora.chat@2`，同步使用 v3。模型、工具、Skills 与文件支持取决于 `/ai/capabilities`。有任务恢复能力不代表另一台手机可接管运行中的对话。
- [Flutter 客户端](../lib/)与[发布流水线](../.github/workflows/release.yml)在本仓库。官网由独立 Astro 仓库维护。认证、同步和托管 AI 的服务端源码由私有 Memora-Backend 仓库管理。组件边界见[协作说明](../AGENTS.md)。
- K80 验收范围见[云端个人 Agent](CLOUD_AGENT.md)。正式包升级、真实账号双机同步及其他平台的表现仍需分开核对，见[路线图](ROADMAP.md)。

[返回文档导航](README.md)
