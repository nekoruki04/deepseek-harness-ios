# Overlay positioning fixture

Headless Chromium (390x844) check for the iOS WebView chrome that
used to pin `html { position: fixed }` and resize `body`. dsh menus
use CSS `anchor()` plus `position: fixed`; dialogs use a body-portaled
`position: fixed; inset: 0` flex center.

- `overlay-position.html?mode=before` — chrome from build 3543fe7
- `?mode=after` — current chrome (html/body stay static; safe-area and
  keyboard padding live on `#root`)
- `offset` / `height` simulate a shifted/shrunk visual viewport

Screenshots were captured with Google Chrome 156, `--window-size=390,844`.

At rest, Blink still resolves `anchor()` under the old shim, so menus
do not stick to the corners here. That matches a WebKit-specific failure
(dsh even notes that WebKit client coordinates are visual-origin while
`position: fixed` uses the layout origin).

With a simulated `offsetTop=300` (`before-kb.png`), the old shim shifts
the app chrome down while the dialog stays centered in the layout
viewport, so the overlay and the shifted header collide. After the fix
(`after-kb.png`) html stays static, menus stay under their triggers, and
the dialog stays centered in the layout viewport.
