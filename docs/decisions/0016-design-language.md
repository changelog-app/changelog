# Pebble design language and Daymark icon

Status: Accepted (owner decision 2026-12-14, Project chat)

## Context
Placeholder icon and system-default UI. [PRODUCT.md](../PRODUCT.md): design
for one hand, darkness, quiet. App needs one consistent visual language.

## Decision
Owner decision 2026-12-14 (Project chat): design language = Pebble
(Lamplight sans + Quilt softness); app icon = Daymark final (no waves,
scaled up).

- UI follows [`docs/design/pebble-spec.md`](../design/pebble-spec.md);
  values in `pebble-tokens.json` are the source of truth.
- [Bands approval, #566](https://github.com/changelog-app/changelog/issues/566#issuecomment-7951274603)
  supersedes earlier surface and tray rules below. Follow the
  [flat addendum](../design/flat-addendum.md): tonal bands, records and day
  lines on one background, no shadows or grain. Keep AX control priority.
- [Recorded choice A](https://github.com/changelog-app/changelog/issues/566#issuecomment-7953007503):
  keep the flat Night palette row and automatic 10 PM–6 AM behavior until
  [#578](https://github.com/changelog-app/changelog/issues/578). Review light and system dark captures.
- App icon: `AppIcon` single-size 1024 set with default (RGB, no alpha),
  dark and tinted appearances. Sources: `docs/design/icon/` (SVG, layers,
  board).

## Consequences
UI changes cite spec sections; deviations amend the spec in the same PR.
Owner decisions 2026-12-15 (Project chat): Quick log layout B "Two by two,
Stop row"; milk type Breast milk / Formula only (no Mixed); nursing and
pumping timers may run concurrently →
[`docs/design/pump-addendum.md`](../design/pump-addendum.md).
Mockups and previews use synthetic data only ("Partner" placeholder).

Coordinator QA decision, 2026-12-15 ([#263](https://github.com/changelog-app/changelog/issues/263)):
pin Today’s timer controls at AX sizes, scale its glyphs, reserve banner
space, and keep night tabs amber and timer digits still. See Pebble
spec §§8, 11, 12 and 15. Owner can override in
[#79](https://github.com/changelog-app/changelog/issues/79).

Coordinator QA decision, 2026-12-16 ([#252 screenshots](https://github.com/changelog-app/changelog/actions/runs/49690576421)):
replace the square AX Stop backing with the Pebble recessed tray. Use
radius 34 and `screenMargin` from the spec. Owner can override in #79.

Owner decision, 2026-12-19 ([#422, choice A](https://github.com/changelog-app/changelog/issues/422#issuecomment-7863074801)):
at AX1–AX5, put Today log buttons before cards so parents can log without
scrolling past Last feed. See Pebble spec §§10 and 15.
