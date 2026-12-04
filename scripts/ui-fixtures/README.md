# Overlay positioning fixture

Headless Chromium (390×844) check for iOS WebView chrome, with a
simulated iPhone 15 Pro Dynamic Island (59px top) and home indicator
(34px bottom). Desktop Chrome reports `env(safe-area-inset-*)` as 0,
so the "after" injection sets `--dsh-ios-safe-top/bottom` to those
values. The fixture uses the same CSS as dsh: `ModelSelect` (card
above the trigger, `top` from `--dsh-frame-overlay-top`) and the
portaled `Menu` primitive (`anchor()`, `data-anchor-align="end"`).

| File | Mode |
| --- | --- |
| `before.png` | Chrome from build 3543fe7, anchors invalid (WebKit-like used values). Both cards overlap the island and status bar. |
| `after.png` | Current chrome, anchors still invalid. `--dsh-frame-overlay-top` and the fallback clamp keep both cards below the island. |
| `after-ok.png` | Current chrome, anchors working. Model card sits above its trigger; permissions card is end-aligned to its trigger. Neither enters the safe area. |

`?mode=before|after` and `?anchors=broken|ok`.
