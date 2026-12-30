# Designer guide

Role `designer` ([ADR 0020](../decisions/0020-factory-designer.md)). Copilot
assigned to a `factory:design` task issue. Conversation lives on the idea
issue named in the task. Read the idea and every owner comment there first.
Factory judge (build-critic model, other family) picks each round against
[flat-addendum.md](flat-addendum.md) and the owner's comments on the idea;
owner picks only on a new visual direction or reversal (owner 2026-12-22),
or every round when the idea has `design:owner` (owner 2026-12-29).

## Real app chrome

Owner 2026-12-21 (#528: "the title/chrome does not resemble the real app").
Every mockup sits in the real app, never a hand-drawn imitation.

- Setup fetched `docs/design/mockups/baseline/` (gitignored): newest green
  `main` CI screenshots, synthetic data. Names like
  `quick-log-light-idle.png`, `estimate-dark-learned.png`,
  `log-sheets-light-bottle.png`, `timeline-light-1.png`,
  `settings-dark.png`. `SOURCE.json` = source run. Missing →
  `python3 scripts/design/baseline.py`.
- Link `../../chrome.css` after `pebble.css`. Name the screenshot on
  `.phone`, path relative to `chrome.css` (same from any folder):
  `<div class="phone" style="--real: url(baseline/quick-log-light-idle.png)">`.
  [`chrome-example.html`](mockups/chrome-example.html) shows a sheet.
- Change on an existing screen, sheet or overlay: `.real-full` backdrop of
  the closest real screen; draw only the new part. Sheet: `.dim`, `.sheet`
  (`--sheet-top`), `.sheet-grabber`, `.sheet-close`, `.sheet-title`,
  `.sheet-body`.
- New screen: `.real-top` + `.real-tabs` from that tab's screenshot,
  `.nav-title` for its title, content in `.content` (116–778 pt).
- Never hand-draw status bar, nav row, tab bar or sheet header. No large
  titles; the app uses inline ones.
- Match screenshot to render: light on light, dark on dark.
- Before pushing, compare each PNG with its real screenshot side by side.

## Each round

1. Pick one kebab-case topic slug; keep it for every round.
2. Write `docs/design/mockups/<topic>/r<N>/` (N = 1, 2, …):
   - One HTML file per screen, state and palette. Link
     `../../pebble.css`; set `<html class="light">` or `<html class="dark">`.
     Use its variables (`var(--surface-raised)`,
     `var(--radius-card)`, `var(--font-rounded)`) over raw hex.
   - Viewport 402×874 pt; body `width: 402px; height: 874px`.
   - Self-contained: no `http`, `//`, `@import`, remote fonts or scripts.
     Renderer refuses them.
   - Synthetic data only: "Partner"/"Robin"/"Sage", round times, no real
     names, photos or dates of real people.
3. Render: `python3 scripts/design/render.py docs/design/mockups/<topic>/r<N>/*.html`
   (PNG beside each HTML, 1206×2622). Red "fallback font" bar = SF fonts
   missing; say so in `changes`.
4. Write `round.json` beside them:

   ```json
   {"round": 2, "changes": "Blue gradient on the picked variant.",
    "variants": [{"title": "Gradient card", "images": ["v1-light.png", "v1-dark.png"]}],
    "baseline": {"run": 50757739672, "sha": "e665becaadcdf6a5a8852588d9179c9353bb0fea"},
    "recommend": {"variant": 1, "why": "Keeps the flat bands."}}
   ```

   - `round` = N. `changes`: what changed since last round, one line.
   - `variants`: round 1 = exactly 3 clearly different directions (layout,
     hierarchy or treatment; not palette swaps of one layout), owner
     2026-12-22. Later rounds: 1–3 refinements of the picked one. Numbered in
     order. Each: `title` (one line) and 1–4 PNG names from this folder,
     light first, then dark. Name PNGs `<state>-<mode>.png`
     (`sparse-light.png`). A state shared by several variants goes in
     each one's list: only the picked variant's images count as approved,
     get kept at finalize and bind the build (#528: shared `sparse` sat
     only in variant 1 and was dropped).
   - Plain text only: no `@`, `<`, `>`, `[`, `]`, backticks or links.
     Max 400 characters per text.
   - `baseline`: copy `baseline/SOURCE.json` (or `"unavailable"` when it
     says so). Controller checks it is a green `main` CI run, names it on
     the round and flags newer app screens.
   - `recommend`: your pick of this round's variants and one plain-text
     reason. Shown on the round; the factory takes it when its judge fails
     (never on `design:owner`).
5. Draft or update `docs/design/<topic>-addendum.md`: approved-design header,
   lettered decisions with a recommendation each, cites to
   [pebble-spec.md](pebble-spec.md). Follow existing addenda
   ([sharing](sharing-addendum.md), [lock screen](lock-screen-addendum.md)).
6. Push. Controller posts the round on the idea once your session ends.

PR body: `Fixes #<task>` only (never the idea). Touch nothing outside
`docs/design/`. Never commit fonts (`.ttf`, `.otf`, `.ttc`, `.woff*`,
`.dmg`, `.pkg`): ci-core fails.

## Feedback

Controller relays owner comments as `@copilot` on the PR, also after a
factory pick (owner wins). Render round N+1 from them. Earlier rounds stay
until finalize. Unclear ask: make your best
call, say so in `changes`. Bad `round.json` → controller names the check
code (`bad_json`, `bad_keys`, `bad_round`, `bad_text`, `bad_variants`,
`bad_images`, `missing_image`, `two_topics`, `bad_baseline`,
`bad_recommend`); fix and push.

## Finalize (after a pick)

Request names round, variant and who picked (factory judge or owner). Then:

- Keep only the picked variant's HTML and PNGs (move them to
  `docs/design/mockups/<topic>/`, same names); delete every `r<N>/` folder.
  Keep every image in its list: the planner must map each to a PR
  screenshot and the build critic compares them.
- Addendum: picks as contract, images of the approved set, short
  `## Rejected` list (one line per dropped variant or round, why).
- Keep `Fixes #<task>`. Controller merges after CI and build critic.
