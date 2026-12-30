# Growth tables

Input files for growth percentiles ([#884](https://github.com/changelog-app/changelog/issues/884)). The values are the WHO growth standards as published by the CDC. The app does not read this folder.

- `who-by-day.csv`: L, M and S for weight, length and head circumference, one row per day from day 0 to 730. In the app: [`App/WHOGrowth/`](../../App/WHOGrowth/NOTICE.md). `GrowthPercentileTests` checks its SHA-256.
- `<sex>-<measure>.csv`: birth to 24 months, one row per month, with printed percentiles. For unit tests only. The CDC's files byte for byte, including byte order mark and CRLF line endings.

Weight in kilograms, length and head circumference in centimeters. Value at a z-score: `M * (1 + L * S * z)^(1 / L)`, or `M * exp(S * z)` if L is 0. A month has 30.4375 days.

- Daily file: `sex` is 1 for boys and 2 for girls, `_agedays` the age in days. `_wei_` is weight, `_len_` length, `_headc_` head circumference.
- Monthly files: `2nd (2.3rd)` is z = -2, `98th (97.7th)` is z = 2. Values have 7 significant digits.

## Sources

All files retrieved on 2026-12-29.

| File | Source |
|---|---|
| `who-by-day.csv` | extract of [WHOref_d.csv](https://www.cdc.gov/growth-chart-training/media/files/WHOref_d.csv) |
| `girls-weight.csv` | [WHO-Girls-Weight-for-age%20Percentiles.csv](https://ftp.cdc.gov/pub/Health_Statistics/NCHS/growthcharts/WHO-Girls-Weight-for-age%20Percentiles.csv) |
| `girls-length.csv` | [WHO-Girls-Length-for-age-Percentiles.csv](https://ftp.cdc.gov/pub/Health_Statistics/NCHS/growthcharts/WHO-Girls-Length-for-age-Percentiles.csv) |
| `girls-head.csv` | [WHO-Girls-Head-Circumference-for-age-Percentiles.csv](https://ftp.cdc.gov/pub/Health_Statistics/NCHS/growthcharts/WHO-Girls-Head-Circumference-for-age-Percentiles.csv) |
| `boys-weight.csv` | [WHO-Boys-Weight-for-age-Percentiles.csv](https://ftp.cdc.gov/pub/Health_Statistics/NCHS/growthcharts/WHO-Boys-Weight-for-age-Percentiles.csv) |
| `boys-length.csv` | [WHO-Boys-Length-for-age-Percentiles.csv](https://ftp.cdc.gov/pub/Health_Statistics/NCHS/growthcharts/WHO-Boys-Length-for-age-Percentiles.csv) |
| `boys-head.csv` | [WHO-Boys-Head-Circumference-for-age-Percentiles.csv](https://ftp.cdc.gov/pub/Health_Statistics/NCHS/growthcharts/WHO-Boys-Head-Circumference-for-age-Percentiles.csv) |

Pages that describe them: [daily file](https://www.cdc.gov/growth-chart-training/hcp/computer-programs/sas-who.html), [monthly files](https://www.cdc.gov/growthcharts/who-data-files.htm).

## SHA-256

```text
3d8315bfc02d6bc1c0a8fbdb00528b06557ca7d756d0bf64c7030e894ce47592  who-by-day.csv
00a152538466f649d58d66665e8f1fc0ab25bc3157c4706197eb772925ef7cae  girls-weight.csv
1b06300e72c137078e6fbed4a52238c04e2a3c445665e7f739ae62f34c294911  girls-length.csv
8e95121c0bf437cda44bf6de168a2672c8a387d8343f4001c0dc5afb71b0bcc3  girls-head.csv
6fcb43be71ced3fb068d992a86f2a50ef7bb4c2b615b4554e67b6371578d0d7f  boys-weight.csv
42df3d55815c8f55bd64bffdda466913a24caeed6a9b3c7c651569a45b20d6f9  boys-length.csv
5af6d648fb119568016fcdc7c53a61687a9cd9093ba100fe44bc0ddf7f5bf8fb  boys-head.csv
```

Original download, not in the repository:

```text
709d04e07de554b6e379aa21ede29b14e41946943f62b9fadea9f80c56f1c4d3  WHOref_d.csv
```

## Extract of the daily file

- Rows: `_denom` is `forage` and `_agedays` is at most 730. That is 731 days for each sex, 1,462 rows, in the original order. Later ages and the weight-for-length rows are left out.
- Columns: `sex`, `_agedays`, then L, M and S for weight, length and head circumference, under their original names. The other columns are left out.
- Every value is copied as the text in the original, not rounded or reformatted. Line endings are LF instead of CRLF.

## Terms

[Use of Agency Materials](https://www.cdc.gov/other/agencymaterials.html)

- Source: Centers for Disease Control and Prevention (CDC), WHO growth standards.
- Using these files here does not imply endorsement by CDC, ATSDR, HHS or the United States Government.
- The values are unchanged. `who-by-day.csv` is an extract, the monthly files are complete.
- The files are available free of charge on the CDC website: [daily](https://www.cdc.gov/growth-chart-training/hcp/computer-programs/sas-who.html), [monthly](https://www.cdc.gov/growthcharts/who-data-files.htm).
