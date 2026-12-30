# Pebble addendum: estimate fallbacks

[Owner approval, 2026-12-21: round 1, variant 1](https://github.com/changelog-app/changelog/issues/546#issuecomment-7929822636).
Extends the [approved estimate sheet](feed-estimate-addendum.md#b-where-do-settings-and-running-feeds-go)
for Automatic only. Keep the result, Close and Estimate settings in place.
Use Core’s explanation unchanged ([Pebble](pebble-spec.md) §§10–11, 16).

## A. What counted?

With fewer feeds than [Automatic needs](feed-estimate-addendum.md#c-which-numbers), show one dot per counted start, oldest first.
Title: “Why 2h 30min?” Use the actual interval. In the recessed tray, show
“4 feeds in 72 hours” with the actual count (“1 feed” for one).
Space dots evenly: position shows order, not gap length. No median or progress target.

<img src="mockups/estimate-fallbacks/sparse-light.png" width="190" alt="Four starts today, last fixed interval of 2h 30min"> <img src="mockups/estimate-fallbacks/sparse-night.png" width="190" alt="Same four starts at night">

Use one local clock format throughout. Caption “Feed starts today” only
if every start falls today. Otherwise use “Feed starts” and prefix each
earlier time with its short date on a separate line. Align all clocks.
Use the [existing grouping and window](feed-estimate-addendum.md#c-which-numbers):
each dot marks the group’s first start. The sum uses the latest raw start.
Keep the merge explanation whenever Core groups starts. With no feeds, keep the existing empty state.

Under the tray ([Pebble](pebble-spec.md) §14):

> Automatic needs at least 6 feeds in 72 hours to estimate a gap from recent feeds.

Name the number that applies: 6, up to 9 when the feeds span three days.
Follow with exactly one line from the reported source. Substitute the actual duration.

| Source | Second line |
|---|---|
| Last fixed | For now, it adds your last fixed interval of 2h 30min to the latest feed start. |
| Default | For now, it adds the default 3h to the latest feed start. |
| Unknown | For now, it adds the fallback interval of 3h to the latest feed start. |

## B. When should the title say “default”?

For long gaps, use “Why the default 3h?” only for a confirmed default.
For last fixed or unknown, use the interval alone: “Why 2h 30min?” or
“Why 3h?”. Name the source in the last sentence using A.

<img src="mockups/estimate-fallbacks/long-light.png" width="190" alt="Eight feeds, typical gap 5h, extra checks above 4h 30min"> <img src="mockups/estimate-fallbacks/long-night.png" width="190" alt="Long gaps with the default 3h at night">

Keep “Feeds in 72 hours”, “Typical gap” and “Extra checks above” in that
order. Use the actual count, median, cutoff and needed number (10 to 15). For the example:

> The typical gap of 5h exceeds 4h 30min. We counted 8 feeds. Long gaps need 10 for an estimate from recent feeds.
>
> With fewer than 10 feeds, Automatic adds the default 3h to the latest feed start.

Show only the [first failed check](feed-estimate-addendum.md#c-which-numbers).
For either failure with enough feeds, replace the count explanation
with its approved reason. Use A’s “For now” sentence instead of “With fewer than …”.

## C. How does the strip read at larger sizes?

Use a vertical list at accessibility sizes or whenever the labels
won’t fit. Keep every start, in order. Expand to a full scrolling sheet.
Stack long-gap labels above values. Never shrink or truncate times.

Keep durations compact on screen (`30min`, `3h`, `2h 30min`). VoiceOver
speaks “2 hours 30 minutes”. After the [sheet summary](feed-estimate-addendum.md#d-reading-and-verification),
give each dot or row one stop: “Feed start, December 14 at 11:30 PM”,
then “Feed start, 2:00 AM”. Skip decorative marks and duplicate labels.
Keep Close and Estimate settings separate ([Pebble](pebble-spec.md) §§6, 15).

Implementation check: compare synthetic light and dark app screenshots
beside both pairs above. Swipe through one and five starts with VoiceOver.
Check midnight, AX5, Increase Contrast and all three sources at the same 3h duration.

## Rejected

- No competing variants. The midnight and large-text previews illustrated layout rules outside the four approved images.
