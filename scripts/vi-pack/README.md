# dsh web UI Vietnamese pack

Source dictionaries are extracted from upstream `packages/**/*locale*.ts`
(`scripts/extract-dsh-en-locales.mjs` plus the post-process in this folder’s
`en-catalog.json`). Translations live in `maps/*.json` (English string →
Vietnamese). Rebuild the ship file with:

```
python3 scripts/build-vi-pack.py
```

That writes `App/Resources/locale/vi.json`, which the iOS app injects at
document start. `install-vi.js` wraps `window.__ModuleLoader__` so that when
`@deepseek-ai/dsh-client-locale` applies, the pack is registered with
`addLanguage({ id: 'vi', label: 'Tiếng Việt', fallback: 'en' })` and
`locale.register(ns, 'vi', dict)`.

Placeholders (`{name}`, `{count}`, …) must match the English string exactly.
Untranslated keys fall back to English through dsh’s official fallback chain.

Brand names (DeepSeek, DSH, DingTalk, Feishu, WeCom, GitHub, …), protocol
names, file paths, example URLs, and many technical identifiers (API key,
plugin, workspace, session, agent, model, token, tool, sandbox, terminal)
are kept in English on purpose, including inside otherwise translated strings.

Priority user-visible UI is complete: chat, composer, conversation, model and
permission menus, settings, workspace, sandbox/terminal, sign-in, errors,
onboarding, connectors (including LocalizedText), voice input, and read-aloud.

Still English (to be translated in a follow-up): remaining keys mainly in
forgePanel, pluginManager, liveshare, timeline, schedule.manager, stats,
trajectory, pluginMarket, session-inspector, cordis, and a few session-log /
catalog strings.
