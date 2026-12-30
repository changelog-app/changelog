# Growth tables

Input files for growth percentiles ([#884](https://github.com/changelog-app/changelog/issues/884)). The app does not read this folder. The build of #884 checks the SHA-256 values below, then moves the twelve CSV files to the app unchanged.

- `<sex>-<measure>.csv`: birth to 24 months, one row per month. The CDC's files of the WHO growth standards, byte for byte, including byte order mark and CRLF line endings.
- `<sex>-<measure>-weekly.csv`: birth to 13 weeks, one row per week. Converted from the WHO's Excel files.

Weight in kilograms, length and head circumference in centimeters. Value at a z-score: `M * (1 + L * S * z)^(1 / L)`, or `M * exp(S * z)` if L is 0.

- Monthly files: `2nd (2.3rd)` is z = -2, `98th (97.7th)` is z = 2. Values have 7 significant digits.
- Weekly files: `P01` is the 0.1st percentile, `P999` the 99.9th. Values have one decimal.

## Sources

All files retrieved on 2026-12-29.

| File | Source |
|---|---|
| `girls-weight.csv` | [WHO-Girls-Weight-for-age%20Percentiles.csv](https://ftp.cdc.gov/pub/Health_Statistics/NCHS/growthcharts/WHO-Girls-Weight-for-age%20Percentiles.csv) |
| `girls-length.csv` | [WHO-Girls-Length-for-age-Percentiles.csv](https://ftp.cdc.gov/pub/Health_Statistics/NCHS/growthcharts/WHO-Girls-Length-for-age-Percentiles.csv) |
| `girls-head.csv` | [WHO-Girls-Head-Circumference-for-age-Percentiles.csv](https://ftp.cdc.gov/pub/Health_Statistics/NCHS/growthcharts/WHO-Girls-Head-Circumference-for-age-Percentiles.csv) |
| `boys-weight.csv` | [WHO-Boys-Weight-for-age-Percentiles.csv](https://ftp.cdc.gov/pub/Health_Statistics/NCHS/growthcharts/WHO-Boys-Weight-for-age-Percentiles.csv) |
| `boys-length.csv` | [WHO-Boys-Length-for-age-Percentiles.csv](https://ftp.cdc.gov/pub/Health_Statistics/NCHS/growthcharts/WHO-Boys-Length-for-age-Percentiles.csv) |
| `boys-head.csv` | [WHO-Boys-Head-Circumference-for-age-Percentiles.csv](https://ftp.cdc.gov/pub/Health_Statistics/NCHS/growthcharts/WHO-Boys-Head-Circumference-for-age-Percentiles.csv) |
| `girls-weight-weekly.csv` | [tab_wfa_girls_p_0_13.xlsx](https://cdn.who.int/media/docs/default-source/child-growth/child-growth-standards/indicators/weight-for-age/tab_wfa_girls_p_0_13.xlsx) |
| `girls-length-weekly.csv` | [tab_lhfa_girls_p_0_13.xlsx](https://cdn.who.int/media/docs/default-source/child-growth/child-growth-standards/indicators/length-height-for-age/tab_lhfa_girls_p_0_13.xlsx) |
| `girls-head-weekly.csv` | [tab_hcfa_girls_p_0_13.xlsx](https://cdn.who.int/media/docs/default-source/child-growth/child-growth-standards/indicators/head-circumference-for-age/tab_hcfa_girls_p_0_13.xlsx) |
| `boys-weight-weekly.csv` | [tab_wfa_boys_p_0_13.xlsx](https://cdn.who.int/media/docs/default-source/child-growth/child-growth-standards/indicators/weight-for-age/tab_wfa_boys_p_0_13.xlsx) |
| `boys-length-weekly.csv` | [tab_lhfa_boys_p_0_13.xlsx](https://cdn.who.int/media/docs/default-source/child-growth/child-growth-standards/indicators/length-height-for-age/tab_lhfa_boys_p_0_13.xlsx) |
| `boys-head-weekly.csv` | [tab_hcfa_boys_p_0_13.xlsx](https://cdn.who.int/media/docs/default-source/child-growth/child-growth-standards/indicators/head-circumference-for-age/tab_hcfa_boys_p_0_13.xlsx) |

Pages that link to them:

- CDC: <https://www.cdc.gov/growthcharts/who-data-files.htm>
- WHO, "Birth to 13 weeks", percentiles: [weight](https://www.who.int/tools/child-growth-standards/standards/weight-for-age), [length](https://www.who.int/tools/child-growth-standards/standards/length-height-for-age), [head circumference](https://www.who.int/tools/child-growth-standards/standards/head-circumference-for-age)

## SHA-256

```text
00a152538466f649d58d66665e8f1fc0ab25bc3157c4706197eb772925ef7cae  girls-weight.csv
1b06300e72c137078e6fbed4a52238c04e2a3c445665e7f739ae62f34c294911  girls-length.csv
8e95121c0bf437cda44bf6de168a2672c8a387d8343f4001c0dc5afb71b0bcc3  girls-head.csv
6fcb43be71ced3fb068d992a86f2a50ef7bb4c2b615b4554e67b6371578d0d7f  boys-weight.csv
42df3d55815c8f55bd64bffdda466913a24caeed6a9b3c7c651569a45b20d6f9  boys-length.csv
5af6d648fb119568016fcdc7c53a61687a9cd9093ba100fe44bc0ddf7f5bf8fb  boys-head.csv
5b1761aaee7a579b3f650888f4dd546566d615d778e451ceefb2d164427879fc  girls-weight-weekly.csv
1019bccd8caa68b39861ce38a1c5d7fe7860d5d9d87351793eb23878dad1aa85  girls-length-weekly.csv
406591905de817300dc85f163d0a195eae194080f0cb07a487ee3efb8f5327b2  girls-head-weekly.csv
6e8c177a30896545e8f8e096182bf25d84a9572d6115831b94424d6d431455c8  boys-weight-weekly.csv
8e1cd5194295ef9d79a0ef4c091234371b119800df63e5316d6c29dd8dc2d5ce  boys-length-weekly.csv
042825cccd73101eec74b55702e1916dabed2b504972b1158ca33662d4a24e4d  boys-head-weekly.csv
```

## Conversion of the weekly files

Each Excel file has one sheet. Its header names, rows and numbers are kept and nothing is rounded. A number is written the way Excel shows it, for example `0.3809` for the stored `0.38090000000000002`. The column `SD` (length and head circumference only, M * S) is left out. The CSV files are UTF-8 without byte order mark, with LF line endings.

## Terms

### CDC, six monthly files

[Use of Agency Materials](https://www.cdc.gov/other/agencymaterials.html)

- Source: Centers for Disease Control and Prevention (CDC), National Center for Health Statistics.
- Using these files here does not imply endorsement by CDC, ATSDR, HHS or the United States Government.
- The content is unchanged.
- The files are available free of charge on the [CDC website](https://www.cdc.gov/growthcharts/who-data-files.htm).

### WHO, six weekly files

[Copyright, Licensing and Permissions](https://www.who.int/about/policies/publishing/copyright)

- Source: World Health Organization (WHO), WHO Child Growth Standards, tables from birth to 13 weeks, Excel files dated 2020-11-10.
- Used free of charge, for non-commercial purposes and with credit.
- The WHO does not endorse this app. Its logo is not used.
- The WHO did not make the CSV conversion and is not responsible for it. Its Excel files are authoritative.
- The WHO's terms do not name these tables. Its open licence (CC BY-NC-SA 3.0 IGO) covers its publications. Other material needs its permission, and the page lists tables as an example. Its [terms for datasets](https://www.who.int/about/policies/publishing/data-policy/terms-and-conditions) allow use in other products for public health purposes, with credit and only minimal changes.
- Ask the WHO first if the app ever costs money.
