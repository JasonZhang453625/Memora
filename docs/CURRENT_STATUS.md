# 当前实现基线

核对日期：2026-09-07。本地 `pubspec.yaml` 为 `2.2.2+20202`，Dart 约束为 `^3.11.1`，发布 CI 固定 Flutter `3.41.4`。这些是本地代码信息，不是线上版本声明。

## 开发中变更

2026-12-13 的[统一笔记与对话编辑卡片](NOTE_EDITOR.md)记录 2.8.0 的行为和升级顺序。新增的编辑能力依赖兼容后端。以下基线的核对日期和生产验收范围保持原记录。

新摘要流程按 `/ai/capabilities` 中当前模型的 `summary.article@1` 能力启用。先部署兼容后端，再更新客户端。尚未启用该能力时，单块原文直接交给 `summary.final`，多块仍由客户端按旧协议处理。已有任务按原绑定恢复。纯手写笔记继续跳过 AI，用户备注不随来源正文送入摘要。

新版客户端创建 `summary.article` 任务时，将摘要偏好 `summaryVerbosityIndex` 映射为 `style`（1 为 `detailed`，其余为 `brief`）。已发布的 2.8.2 仍走旧流程，不传递风格。后端在 Admin → Agent 管理 → Prompt 管理 → 记忆风格中分别配置整篇和分块的风格提示词与输出上限。旧配置缺少 `summaryStyles` 时自动使用默认值。

- 新任务在服务端接收正文后独立运行。每块最多 12,000 个 UTF-16 单元，整篇上限为 204,000 个单元，另受请求体限制。单块一次生成标题、结构化摘要、标签和文件夹建议。多块最多并行处理两块，分块结果加密保存，最后按原顺序合并。提交时按单块 1 次、多块按有效块数加 1 次预扣摘要额度。相同幂等请求和服务重启续跑不重复扣额。
- 来源抓取、文件提取、识图、结果落库和建索引仍需设备执行。应用回到前台后取回结果。旧流程中已生成的摘要和标签分阶段保存，后续分类失败可从对应阶段重试。文件夹建议仍需用户确认。

## 能力与源码依据

| 能力 | 当前实现与限制 | 源码入口（相对仓库根目录） |
|---|---|---|
| 来源与收集 | 9 类网页来源加 local，共 10 个枚举值；URL、Android 分享、本地文件入口 | `lib/data/models/source_platform.dart` |
| 知识化 | 提取来源后按模型能力选择整篇任务或分阶段处理，正文缓存不写入 notes | `lib/data/services/processing_pipeline.dart` |
| 队列恢复 | 前台恢复及 Hosted gateway 就绪时唤醒队列；显式重试通过 prepareRetry 处理失败绑定 | `lib/shared/widgets/processing_queue_host.dart`、`lib/data/services/processing_pipeline.dart` |
| 文件夹整理 | 托管 v4 写入 `suggestedFolderId` 待用户确认 | `lib/data/services/processing_pipeline.dart` |
| 本地检索 | Android 的 `local_search` 在设备上融合关键词和 BGE 中文向量，以记忆卡片为检索单元。无本机模型或索引时使用关键词 | `lib/data/services/retrieval_service.dart` |
| 对话 | 后端托管 durable run、SSE、恢复和设备工具；聊天记录有本地持久化 | `lib/data/services/rag_conversation_service.dart`、`lib/data/services/hosted_agent_service.dart` |
| Hosted 协议 | 聊天请求 v4、memora.chat@2；模型、工具、Skills 与文件能力依赖 /ai/capabilities 校验 | `lib/data/services/hosted_ai_capabilities.dart` |
| 本地导入 | TXT/MD/PDF 和图片入口已有；PDF 使用 pdfrx，Web 有限制，无文本 PDF 会提示失败 | `lib/features/add_passage/add_passage_screen.dart`、`lib/data/services/pdf_content_extractor.dart` |
| 聊天附件 | 支持视觉的聊天模型可接收原图。托管模式按后端工具能力读取 PDF、DOCX、XLSX，未启用托管 PDF 阅读时在设备端提取文字；文本文件在设备端提取 | `lib/data/services/chat_attachment_service.dart`、`lib/data/services/chat_attachment_pipeline.dart` |
| 托管聊天思考 | Admin 按对话模型保存固定思考设置 | 后端 Admin 的对话供应商卡片 |
| 同步 | 邮箱登录、outbox、sync v3、shadow、三方合并与冲突处理；索引仍在本地 | `lib/data/services/sync_service.dart` |
| 备份 | Hive 手写适配器、JSON 备份恢复（仅含偏好与后端模型选择，不含第三方密钥） | `lib/data/services/backup_service.dart` |
| 交付 | CI 分析、全量测试、签名 APK、GitHub Release、国内下载激活、Landing 部署 | `.github/workflows/release.yml`、`tools/verify_release.dart` |

## 数据边界

- 核心知识库在设备本地；可选同步经 HTTPS 发送实体，当前不是端到端加密，服务端能够处理同步内容。
- 客户端不再支持 BYOK。对话、摘要、识图和联网搜索经 Memora 后端提供。Android 随包附带量化 BGE-small-zh-v1.5，向量在设备上生成。首次加载、导入和同步后按模型标识与内容指纹补建 Hive 索引。索引不参与同步或备份。
- 客户端不存储或导出第三方 Provider Key；`SyncPayloadPolicy` 保留对历史遗留密钥字段的防御性清洗。
- Hosted v4 请求包含私有历史证据或本次文本、文件、图片附件时，请求构造关闭 web_search。其他工具还受能力声明和会话设置限制。
- 聊天记录持久化不等同于跨会话长期记忆；文件选择入口不等同于所有模型、格式和平台均已验收。

## 验证范围与下一步

本轮核对本地源码、测试文件和 CI 配置，未执行 Flutter 测试，也未验证生产后端、Landing 内部实现或真实设备。

相关回归入口包括 `test/processing_queue_host_test.dart`、`test/processing_pipeline_test.dart`、`test/hosted_ai_capabilities_test.dart`、`test/local_file_import_test.dart`、`test/sync_protocol_test.dart`、`test/sync_conflict_service_test.dart`。测试文件存在不表示本轮运行通过。

后续应分别补充 Hosted 登录执行/恢复/取消、进程终止后的队列恢复、双设备同步冲突、附件真机流程以及 APK 安装升级记录。公网 health 不能替代这些验收。

Flutter 是本仓库；Landing 是独立 Git 工作区，主仓库保存 gitlink 且当前没有 `.gitmodules`；后端源码真源为私有仓库 `JasonZhang453625/Memora-Backend`，生产 `/opt/memora-backend` 通过只读 Deploy Key 与 GitHub Actions CI/CD 同步部署。本地 scratchpad 副本不能替代生产事实。

[返回文档导航](README.md)
