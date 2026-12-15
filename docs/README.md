# 文档导航

2026-12-15 更新。Memora（记忆海）定位为个人 **Memory Agent / 记忆助理**。新用户先读[使用指南](OVERVIEW.md)，维护者先看[版本对照与源码入口](CURRENT_STATUS.md)。需要核对安装包时，以 [GitHub Releases](https://github.com/JasonZhang453625/Memora/releases) 中的版本和制品为准。

| 需要了解什么 | 文档 | 定位 |
|---|---|---|
| 安装与运行 | [项目 README](../README.md) | 使用者和新贡献者入口 |
| 实际使用 | [使用指南](OVERVIEW.md) | 添加资料、提问、换机和常见问题 |
| 当前实现 | [实现基线](CURRENT_STATUS.md) | 当前能力、源码及验证范围 |
| 登录与同步 | [访客、账号与同步规则](ACCOUNT_DATA_RULES.md) | 开发中的隔离规则、同步范围与验收场景 |
| 产品需求 | [PRD](PRD.md) | 需求与验收目标，不是测试报告 |
| 后续工作 | [路线图](ROADMAP.md) | 阶段计划与未完成项 |
| 组件与开发约束 | [AGENTS.md](../AGENTS.md) | Flutter、Landing、后端和发布边界 |

## 接口与交付

- [云端个人 Agent P1 与 P2](CLOUD_AGENT.md) · [个人 Agent 长期记忆设计与验收](PERSONAL_AGENT_MEMORY.md) · [架构调研与决策](PERSONAL_AGENT_MEMORY_RESEARCH.md)
- [统一笔记与对话编辑卡片](NOTE_EDITOR.md)
- [Pi 客户端工具契约](MEMORA_PI_CLIENT_TOOLS.md)
- [同步 v3 接口、版本兼容与排查](SERVER_AUTH_SYNC_AGENT_PROMPT.md)
- [APK 下载契约](APK_DISTRIBUTION_SERVER.md)
- [发布环境配置](RELEASE_AUTOMATION_SETUP.md)
- [APK 服务端交接材料](APK_DISTRIBUTION_SERVER_AGENT_PROMPT.md)

交接提示词描述要求，不代表部署已经完成。接口变化需同时核对当前客户端和生产后端。

## 设计与历史材料

以下保留原路径以免破坏已有引用；设计提案、旧勾选项和历史测试结果不自动代表当前状态。

- [Agent loop 历史审计](AGENT_LOOP_AUDIT_2026-08-09.md)
- [结构化记忆计划](superpowers/plans/2026-07-16-structured-memory-storage.md)、[RAG 质量计划](superpowers/plans/2026-07-16-rag-conversation-quality.md)、[图像理解计划](superpowers/plans/2026-08-01-sensenova-image-understanding-contract.md)
- [竞品与商业分析](竞品调研，商业分析.md)
- 根目录历史设计：[界面设计](../design.md)、[深度分析](../深度分析.md)、[高级 RAG 构想](../知识库结构advance%20RAG.md)

## 开发入口

- [产品设计约束](../PRODUCT.md)与[项目协作说明](../AGENTS.md)分别记录体验原则和仓库边界。
- [客户端配置](../lib/config/backend_config.dart)、[Flutter CI 环境](../.github/actions/flutter-ci/action.yml)和[正式发布工作流](../.github/workflows/release.yml)可用于核对运行环境。
- 官网与后端独立维护。发布前分别确认服务端能力、客户端下载和用户实际操作结果。

## 维护原则

能力变化先更新实现基线，再同步受影响的产品描述和接口文档。应用版本以 `pubspec.yaml` 为本地依据，线上版本以发布验证为依据。避免重复维护测试总数和线上版本。

分别记录代码检查、部署可达性、真实账号及设备验收；每条结论应带日期和证据范围。历史规划中的价格、权益和未来能力不是当前产品承诺。
