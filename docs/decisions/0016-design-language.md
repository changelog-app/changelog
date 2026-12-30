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
- Amendment 2026-12-22 ([owner answer #578](https://github.com/changelog-app/changelog/issues/578#issuecomment-7951241700)):
  retain the local 10 PM to 6 AM schedule for low-light use. On light iPhones,
  switch automatically to existing dark colors at 10 PM and back at 6 AM.
  Dark iPhones stay dark. This ends the temporary Night setting under
  [#566 choice A](https://github.com/changelog-app/changelog/issues/566#issuecomment-7953007503).
  Retire #263's amber tabs and still digits at night.
  Reduce Motion still stops digit animation (superseded by #906 below).
- App icon: `AppIcon` single-size 1024 set with default (RGB, no alpha),
  dark and tinted appearances. Sources: `docs/design/icon/` (SVG, layers,
  board).

## Consequences
UI changes cite spec sections; deviations amend the spec in the same PR.
Owner decisions 2026-12-15 (Project chat): Quick log layout B "Two by two,
Stop row"; milk type Breast milk / Formula only (no Mixed); nursing and
pumping timers may run concurrently (pump timer removed by [#807](https://github.com/changelog-app/changelog/issues/807)) →
[`docs/design/pump-addendum.md`](../design/pump-addendum.md).
Mockups and previews use synthetic data only ("Partner" placeholder).

Coordinator QA decision, 2026-12-15 ([#263](https://github.com/changelog-app/changelog/issues/263)):
pin Today’s timer controls at AX sizes, scale its glyphs and reserve banner
space. See Pebble
spec §§8, 11, 12 and 15. Owner can override on the idea.

Coordinator QA decision, 2026-12-16 ([#252 screenshots](https://github.com/changelog-app/changelog/actions/runs/49690576421)):
replace the square AX Stop backing with the Pebble recessed tray. Use
radius 34 and `screenMargin` from the spec. Owner can override on the idea.

Owner decision, 2026-12-19 ([#422, choice A](https://github.com/changelog-app/changelog/issues/422#issuecomment-7863074801)):
at AX1–AX5, put Today log buttons before cards so parents can log without
scrolling past Last feed. See Pebble spec §§10 and 15.

Owner decision, 2026-12-28 ([#798 approval](https://github.com/changelog-app/changelog/issues/798#issuecomment-8147627392)):
one main screen, Today, replaces the Today and Timeline tabs. Summary, log buttons, day lines
and entries share one list. At AX sizes failures come first, then log buttons, then bands.
See the [main screen addendum](../design/main-screen-addendum.md).

Factory decision, 2026-12-30 ([#906 approved plan](https://github.com/changelog-app/changelog/issues/906)):
running-feed digits change without rolling, for everyone. In the simulator, rolling only the changed
digit took 17 to 21 % of a core, no rolling about 0 %; the limit is 5 %. See Pebble spec §§11 and 12.
