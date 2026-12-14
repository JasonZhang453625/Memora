<div align="center">
  <img src="assets/branding/memora_icon.png" width="92" alt="记忆海图标">
  <h1>记忆海 · Memora</h1>
  <p>把读过的文章、手边的文件和自己的想法放在一起。下次想起一个细节，就能沿着引用找到原文。</p>
  <p><a href="https://memora.wang">官网与下载</a> · <a href="https://github.com/JasonZhang453625/Memora/releases/latest">GitHub Releases</a> · <a href="docs/OVERVIEW.md">使用指南</a> · <a href="docs/README.md">开发文档</a> · <a href="#english">English</a></p>
</div>

## 从收藏到找回

记忆海是一款以本地存储为主的 Android 个人知识库，使用 Flutter 开发。可以只在手机上做笔记、整理资料，也可以登录后使用托管 AI 和账号同步。

| 想做什么 | 怎样使用 |
| --- | --- |
| 收下资料 | 从 Android 分享菜单发送链接，粘贴一批网址，或导入 TXT、Markdown、带文本层的 PDF 和图片。 |
| 写下想法 | 给资料补充自己的笔记，也可以直接写一条纯文字记忆。手写内容与 AI 摘要分开保存。 |
| 整理长文 | 登录后让 AI 提炼要点、生成标签、建议文件夹。网页提取受登录限制、验证码和页面结构影响。 |
| 找回出处 | 按关键词、来源、标签和文件夹查找。向知识库提问时，Android 可在本机结合关键词和向量检索，再通过引用回到记忆卡片。 |
| 继续对话 | 可以分会话追问，或把图片、PDF、Word 和 Excel 文件带入对话。可用格式和工具取决于所选模型与服务能力。AI 提议修改笔记时，先核对差异再确认。 |

例如，保存几篇租房攻略，在其中一篇记下实地看房的感受。之后可以问「我收藏的攻略里，签约前要检查哪些费用？」打开回答里的引用，逐条核对原文。

## 安装与数据选择

从[官网](https://memora.wang)或[最新发布页](https://github.com/JasonZhang453625/Memora/releases/latest)下载 Android 安装包。不确定手机架构时选 `app-release.apk`，确定为 ARM64 时也可选 `app-arm64-v8a-release.apk`。发布页提供对应的 SHA-256 校验文件。

- **不登录**也可以保存、阅读、搜索、整理和导出本机资料。
- **使用 AI** 需要登录和网络。在「设置 → AI 模型」选择可用模型。任务所需的正文、问题、检索片段或附件可能发送到托管服务，关闭自动同步仍可使用 AI。
- **换手机**时先在旧手机进入「设置 → 账户」完成同步，再在新手机登录同一账号并点「立即同步」。同步通过 HTTPS 传输，服务端可以读取同步内容。请另行保管附件原件和导出的备份。

> [v2.9.0](https://github.com/JasonZhang453625/Memora/releases/tag/v2.9.0) 的对话历史保存在本机。访客与账号分库、等待摘要处理结束再上传、AI 对话跨设备同步仍在开发中。使用该版本时，请勿依赖退出登录来隐藏共用设备上的资料。详见[版本与能力对照](docs/CURRENT_STATUS.md)。

## 本地开发

准备 Flutter、Android SDK 和 JDK 17。CI 使用的 Flutter 版本见 [Flutter CI 配置](.github/actions/flutter-ci/action.yml)。运行前连接 Android 手机或启动模拟器。

```sh
git clone https://github.com/JasonZhang453625/Memora.git
cd Memora
flutter doctor
flutter pub get
flutter run
```

默认连接记忆海线上 API。使用测试环境时，执行 `flutter run --dart-define=MEMORA_API_BASE_URL=https://api.example.com` 并替换为实际测试地址。运行本地资料库无需部署后端。托管 AI 和同步依赖兼容服务。

```sh
flutter analyze
flutter test test/processing_queue_test.dart
flutter test test/sync_service_test.dart
```

[源码与测试入口](docs/CURRENT_STATUS.md) · [需求](docs/PRD.md) · [路线图](docs/ROADMAP.md) · [协作说明](AGENTS.md) · [报告问题](https://github.com/JasonZhang453625/Memora/issues)

## English

**Memora is a local-first personal knowledge library for Android, built with Flutter.** Save links from the share menu, import documents and images, or write notes offline. Search by keyword, tag or folder. Sign in for hosted summaries and chat, follow citations back to saved sources, and review suggested edits before applying them.

[Download the Android APK](https://github.com/JasonZhang453625/Memora/releases/latest) · [Website](https://memora.wang) · [Report an issue](https://github.com/JasonZhang453625/Memora/issues)

Cloud sync is optional. Hosted AI can receive relevant content even when auto-sync is off. Sync uses HTTPS and the server can read synced data. Keep separate copies of original attachments. In v2.9.0, chat history stays on the device and signing out does not guarantee local data isolation. Separate guest and account libraries, deferred uploads during processing and chat history sync are in development.

For development, install Flutter, the Android SDK and JDK 17, then run `flutter pub get` and `flutter run`. This repository contains the client. The website and hosted backend are maintained separately.
