# Designer guide

Role `designer` ([ADR 0020](../decisions/0020-factory-designer.md)). Copilot
assigned to a `factory:design` task issue. Conversation lives on the idea
issue named in the task. Read the idea and every owner comment there first.

## Each round

1. Pick one kebab-case topic slug; keep it for every round.
2. Write `docs/design/mockups/<topic>/r<N>/` (N = 1, 2, …):
   - One HTML file per screen, state and palette. Link
     `../../pebble.css`; set `<html class="light">` or `"night"` (also
     `"dark"`). Use its variables (`var(--surface-raised)`,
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
   {"round": 2, "changes": "Three blue-gradient takes on variant 2.",
    "variants": [{"title": "Gradient card", "images": ["v1-light.png", "v1-night.png"]}]}
   ```

   - `round` = N. `changes`: what changed since last round, one line.
   - `variants`: 1–6 alternatives the owner chooses between, numbered in
     order. Each: `title` (one line) and 1–4 PNG names from this folder,
     light first, then night.
   - Plain text only: no `@`, `<`, `>`, `[`, `]`, backticks or links.
     Max 400 characters per text.
5. Draft or update `docs/design/<topic>-addendum.md`: approved-design header,
   lettered decisions with a recommendation each, cites to
   [pebble-spec.md](pebble-spec.md). Follow existing addenda
   ([sharing](sharing-addendum.md), [lock screen](lock-screen-addendum.md)).
6. Push. Controller posts the round on the idea once your session ends.

PR body: `Fixes #<task>` only (never the idea). Touch nothing outside
`docs/design/`. Never commit fonts (`.ttf`, `.otf`, `.ttc`, `.woff*`,
`.dmg`, `.pkg`): ci-core fails.

## Feedback

Controller relays owner comments as `@copilot` on the PR. Render round N+1
from them. Earlier rounds stay until approval. Unclear ask: make your best
call, say so in `changes`. Bad `round.json` → controller names the check
code (`bad_json`, `bad_keys`, `bad_round`, `bad_text`, `bad_variants`,
`bad_images`, `missing_image`, `two_topics`); fix and push.

## Finalize (after owner approval)

Request names round and variant. Then:

- Keep only the approved variant's HTML and PNGs (move them to
  `docs/design/mockups/<topic>/`); delete every `r<N>/` folder.
- Addendum: picks as contract, images of the approved set, short
  `## Rejected` list (one line per dropped variant or round, why).
- Keep `Fixes #<task>`. Controller merges after CI and build critic.
