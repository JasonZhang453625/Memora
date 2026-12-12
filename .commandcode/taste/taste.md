# Taste (Continuously Learned by [CommandCode][cmd])

[cmd]: https://commandcode.ai/


# planning

- When user shows uncertainty about the value/use of a feature, default to the simplest minimal version (e.g., just collect feedback data) rather than proposing a comprehensive multi-feature plan. Confidence: 0.70

# retrieval

- Use hybrid retrieval (parallel vector + keyword with fusion ranking like RRF) instead of sequential fallback from vector to keyword. Confidence: 0.65

# workflow
See [workflow/taste.md](workflow/taste.md)
# ui-style
See [ui-style/taste.md](ui-style/taste.md)
# compatibility

- For iOS, do not worry about supporting low/older versions — always use the latest runtime and SDK versions available. Confidence: 0.75

# code-style
- When multiple widgets need the same rendering logic (e.g., platform icon dark-mode coloring), centralize it in one place (e.g., a shared method or extension) instead of duplicating across files. Confidence: 0.60

# communication
See [communication/taste.md](communication/taste.md)
# product-terminology
- The app's core concept is "记忆" (memory/memories), not "文章" (article) — use 记忆/记忆 in all UI labels, hints, empty states, and user-facing strings. Confidence: 0.65
- Refer to app pages/features by their official UI copy names (e.g., the AI chat tab is 「回忆」/ "Recall", its sidebar is 「对话历史」) rather than generic descriptions like "AI对话页面" — the user self-corrects terminology ("不对，现在应该叫'回忆'页面，对吧?") and expects the assistant to verify and align with the actual localization strings. Confidence: 0.6
- Built-in AI services must be consistently attributed to "记忆海 (Memora)" in UI copy across all AI-related settings sections — when one section states the service is "由记忆海提供" (e.g., hosted AI mode), sibling sections (e.g., vectorization) should carry the same attribution, and the user will ask for it explicitly ("向量化模型那里，应该也是显示向量化由记忆海提供"). Confidence: 0.7

# architecture
See [architecture/taste.md](architecture/taste.md)
# prompt-design
- For article summary prompts, do not fix the number of key points (e.g., "5-8条") — let the count be driven by the article's actual information density, with wording like "原文有多少重要信息就列多少条". Confidence: 0.70
- For article summary prompts, express the word-count constraint as a percentage of source length (e.g., "原文60%以下") rather than a fixed character range (e.g., "200-300字"). Confidence: 0.70
- For article summary prompts, structure output as 总分总: a separate title generation step followed by three labeled sections — 摘要 (abstract), 要点 (key points), 总结 (conclusion). Confidence: 0.50
- When designing chunk/section-level prompts (e.g., chunk_instruction), derive them from the full-summary prompt — same atomic evidence extraction approach, same quality rules — rather than designing independently. Confidence: 0.65

# storage-format
- Use JSON as the internal storage format for AI memories, converting to markdown only at the display layer — not markdown for both storage and display. Confidence: 0.75

# processing
- AI memory generation and summary regeneration must be durable background operations: continue running after user leaves the settings/trigger page, and resume from the stopped point after app restart. Confidence: 0.70
- Regenerated content must replace the previous version rather than merge/accumulate with it — e.g., regenerating an AI summary's tags should overwrite the old tags, not stack on top of them ("新生成的标签没有覆盖掉原来的标签，导致标签叠加得越来越多"). Confidence: 0.75
- AI chat answers should keep running while the app is in the background — switching to another app must not abort generation; if the app is killed, the in-flight answer should be recoverable and marked interrupted on relaunch. Confidence: 0.7

# harmonyos
- Use "vp" (virtual pixels / 虚拟像素) for HarmonyOS logical pixel units, not "lpx" or plain "px". Confidence: 0.70
- Reference device dimensions for HarmonyOS tablet layout: MatePad Mini 8.8" = 1077×673 vp (landscape), generic MatePad reference = 1280×800 vp. Confidence: 0.65
- Use 600vp as the tablet breakpoint (for switching to rail navigation + grid layout) to accommodate MatePad Mini portrait mode (673vp wide), rather than the original 720px. Confidence: 0.70
- Tablet article list should use ListView, not GridView — cards are too wide for a grid to fit meaningfully on tablet screens (even in landscape). Confidence: 0.75

# performance
- Expects static assets (e.g., web fonts) to be loaded once and cached, not re-downloaded on every page visit; when assets appear to reload each time, wants a root-cause explanation plus concrete optimization options (e.g., self-hosting fonts, preconnect), and accepts the self-hosting fix for small assets while keeping large/multi-piece assets (e.g., CJK fonts) on demand-loaded CDN. Confidence: 0.7

# security
See [security/taste.md](security/taste.md)

# defaults
- Automatic/background features (e.g., auto cloud sync) must default to OFF (opt-in), not ON — when a newly shipped toggle defaults to on, the user corrects it explicitly ("默认设为关闭"). Confidence: 0.8
