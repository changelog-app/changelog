# Weight band for today

Status: Accepted (owner, 2026-12-30, from chat, [#921](https://github.com/changelog-app/changelog/issues/921))

## Context
Owner asked: estimate weight between weighings, but no trend line without enough data. Research: later weighings of real
babies in public data sets hidden, then predicted from earlier ones. Keeping the percentile was as good as a Bayesian model,
clearly better than a straight line.

## Decision
Growth shows two things, weight only:
- Gain per day: fact from two weighings. Shown one against the newest at least 7 calendar days older, from the whole log.
  Needs no birth date or sex.
- Band: soft shade from the last weighing to today. Never a number.

Method: WHO score of the last weighing, unrounded, turned back into a weight for each day until today, 5 % up and down.
Never the shown percentile: rounded, stops at 1 and 99. The shade widens from the last point to the full 5 % at today.

All limits must hold, compared unrounded, the limit itself counts as fine. One place: `WeightBand.Limit` in Core.

| Limit | Value |
|---|---|
| Birth date and sex | both set |
| Age today | 61 to 730 days |
| First weight in the log | ≥2,500 g |
| Weighings | ≥3 |
| Days since the last weighing × 7 | ≤ age today in days |
| Last weight | > the one before |
| Last weight against the one before, carried on to its day | ≤10 % away |
| Middle of the band today | ≥100 g above the last weight |
| Last weighing | not after today |
| Last two weighings | in the WHO table, not impossible |

One missed: no band, no text says why. Several weighings on one day count one by one, in time order.

Measured inside the limits:

| Babies | Typical error | Keeping the last weight | 9 of 10 errors below |
|---|---|---|---|
| 246 in the US, unused by earlier steps | 1.6 % | 4.2 % | 4.9 % |
| 111 in Lima, Peru | 1.5 % | 3.1 % | 3.8 % |

Outside, error grows fast. First two months far worse: babies lose weight first, then gain unevenly.

Data doesn't cover: babies born early, sick babies, difference between scales at home and at the doctor.
So limits may get stricter, never looser without new numbers.

## Consequences
- Birth date and sex get a second use, on the phone only ([ADR 0002](0002-storage.md#birth-date-and-sex)).
- Calculated on each draw from the Trends clock: a new day moves or ends it. Never saved, logged or sent. Not in reading, tap,
  list, VoiceOver values, Today, widgets, Siri, export, backup or server.
- One sentence names the shade on screen and in VoiceOver. No judgment, alert or color for up or down.
- Length and head size get neither.
