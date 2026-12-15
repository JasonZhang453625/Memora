# 兑换动效

`vendor/` 的 8 个文件取自 [Liquid Glass Action Button](https://liquidglass.onemorethink.dev/docs/action-button) 的[官方组件包](https://liquidglass.onemorethink.dev/r/action-button.json)，保留原始代码与 MIT 声明。下载时组件包的 SHA-256 为 `407f4902df8972ea46d00add181a7fd13bb4220d9050bc13531ee092b67ea3d9`。

`action.tsx` 沿用[首个示例](https://github.com/bilalgursen/liquid-glass/blob/ce60ac1563d41a28db965233eeb793e6608b7774/src/docs/demos/glass-action-button-basic.tsx)的尺寸、色值、材质与中心波纹。Flutter 控制提交、失败和成功，WebView 仅显示动效。输入框在截取背景时已遮盖。请勿向动效传入兑换码、会话信息或外部 URL。

在本目录执行 `npm ci` 和 `npm run build` 可重新生成 `assets/redeem/action.html`。该产物随应用离线分发，常规 Flutter 构建无需 Node。Android 上使用系统 WebView，WebGL 和 View Transitions 的降级由原组件处理。其他平台、系统减少动态效果或渲染器不可用时由 Flutter 显示基础按钮。

验收时分别在软键盘展开和收起时提交，确认波纹从按钮中心发出、背景遮罩无闪烁，失败后能重试。建议用模拟账号，避免录入真实兑换码。
