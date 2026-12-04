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

Untranslated keys fall back to English through dsh’s official fallback chain.
