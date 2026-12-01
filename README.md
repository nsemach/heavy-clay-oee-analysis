# OEE and Downtime Analysis: Heavy Clay Brick Line

**Lean Six Sigma made the line steadier, but not more effective. Most lost production now comes from rack shortages and material changeovers, not breakdowns. Fixing those two is worth about €43k of a realistic €60k a year.**

![Dashboard](images/dashboard.png)

**[Open the interactive dashboard](https://nsemach.github.io/heavy-clay-oee-analysis/dashboard/)** · **[See the SQL](sql/oee_analysis.sql)**

## Summary

- **OEE did not improve after LSS.** It was 65.6% before and 64.2% after (Welch t-test p = 0.52). Day-to-day variation did drop clearly (SD 11.8 → 8.3 percentage points, Levene p = 0.006).
- **Availability is the biggest loss.** About 30% of planned time is lost to stops, while speed (94%) and quality (97%) losses are much smaller.
- **The extruder press got worse and is now the #1 stopper** (44 → 55 min of stops per day). The hacking station and the cutter improved.
- **The stops are mostly changeovers and missing racks, not failures.** Rack shortage stops went up five times after LSS (4.6 → 23.9 min/day).
- **The 7 biggest loss items cost about €193k a year** in lost margin. A realistic reduction would bring back about €60k a year, which would justify up to €241k of investment over 5 years.

## Business question

**Main question:** Which machines should the plant focus its next maintenance and improvement work on, and with what method, to reduce lost production the most?

1. How did OEE change after LSS, is the change statistically significant, and which component is the largest remaining loss?
2. Which machines cause the most downtime, and did the ranking change after LSS?
3. Is the downtime of the critical machines caused by frequent failures, long repairs or planned stops, and what are the causes behind it?
4. How much lost production (bricks and euros) does the downtime of the critical machines cause?
5. How much could be recovered with a realistic reduction, and how much could the plant invest to get it?

## Data

Ntoas (2025), *Overall Equipment Effectiveness and Downtime datasets in Heavy Clay production line*, Zenodo, DOI [10.5281/zenodo.17855209](https://doi.org/10.5281/zenodo.17855209), CC BY 4.0.

A real brick production line (extrusion to packaging), logged with Evocon. Two periods: before LSS (Sep–Dec 2025) and after LSS (Feb–Apr 2026). The data has daily OEE figures and every single stop with its machine, reason, type and duration.

All data handling and analysis is done in SQL (DuckDB), in [`sql/oee_analysis.sql`](sql/oee_analysis.sql).

## Data validation and cleaning

The raw files are not changed. All cleaning happens in SQL views, and every decision is commented in the code. The most important decisions:

- **13 "long days" were excluded.** In October 2025 there are 13 days with 15–16 hours of planned time, but only the day shift is logged. This makes their OEE look very low (around 35%). With these days included, OEE seems to improve significantly after LSS (+5.2 pp, p ≈ 0.04). Without them there is no change. This was the most important finding of the validation, because it flips the main conclusion.
- **One partial day was excluded** (3 Apr 2026, the last day, only partly recorded).
- **Performance over 100%** on 10 days means the ideal speed is set too low for some products. I kept these days and checked the result with performance capped at 100%. The conclusion did not change.
- **Stop types:** "Planned – Not included in OEE" stops (breaks, no orders) are left out of the downtime analysis, because they do not affect availability. Unplanned stops and "Planned – Included in OEE" stops (like changeovers) are included.
- **The after-LSS downtime file looked 34x bigger** than the before file, but that was 2,482 empty rows and 1,002 empty columns. The real number of stops is 635 before and 540 after.
- **No overlapping stops.** I checked that no two stops overlap in time, so the minutes can be added up as line downtime.
- Two machine names in Greek were translated, and one stop reason was unified between the periods (WIRE FAILURE) so they can be compared.

Final comparison: 49 days before vs 42 days after. Downtime is compared as **minutes per production day** because the periods are different lengths.

## Findings

### Q1: OEE did not change, but became more stable
Average OEE was 65.6% before and 64.2% after LSS. The difference (−1.4 pp) is not statistically significant (Welch t-test, p = 0.52). What did change is the variation: the standard deviation of daily OEE dropped from 11.8 to 8.3 percentage points (Levene p = 0.006). The largest loss component is availability (69.9% after LSS), so the rest of the analysis focuses on downtime.

### Q2: The extruder press is now the biggest problem
Three machines cause about 81% of all downtime after LSS: extruder press, hacking station and dryer. The ranking changed:

| Machine | Before (min/day) | After (min/day) |
|---|---|---|
| Extruder press | 44.0 | 55.0 |
| Hacking station | 46.8 | 40.6 |
| Dryer | 14.8 | 15.8 |
| Kiln car transporter | 0.0 | 7.0 |
| Cutter | 8.2 | 4.1 |

Total line downtime only dropped a little (146 → 138 min/day). LSS improved some machines, but the extruder press and the kiln car transporter got worse, which cancelled out the gains.

### Q3: Changeovers and missing racks, not breakdowns
Only about a fifth of the critical machines' stop time is failures. The rest is mostly:
- **Material changeovers** at the extruder press: 17.1 → 27.3 min/day. The changeovers are quite consistent in length (p90/p50 ≈ 1.6), so they are a good target for SMED.
- **Rack shortage** (machines waiting for empty racks): 4.6 → 23.9 min/day across extruder, hacking station and dryer. It is logged at the machines that wait, but the root cause is upstream in the rack circulation.

For the machines where failures do matter, MTBF and MTTR point to different fixes:

| Machine | MTBF (run hours) | MTTR (min) | p90 repair (min) | Fix |
|---|---|---|---|---|
| Dryer | 6.9 | 12 | 20 | Frequent, short failures → preventive maintenance |
| Hacking station | 17.1 | 30 | 73 | Few failures, some very long repairs → shorten repairs |
| Kiln car transporter | 44.3 | 58 | 150 | New after LSS, only 5 failures → find root cause |
| Cutter (reference) | 6.2 → 9.2 | 7 → 5 | 13 → 8 | Improved by LSS |

### Q4: The losses cost about €193k a year
Lost production = stop minutes × 97 good bricks per run minute × 252 production days. With a contribution margin of €0.08 per brick, the 7 biggest loss items (72% of all downtime) cost about **€193k a year** (€121k–290k with a margin of €0.05–0.12).

| Loss item | Lost margin / yr |
|---|---|
| Material changeovers (extruder) | €54k |
| Rack shortage | €47k |
| Manual brick handling (hacking) | €31k |
| Failures, 4 machines | €62k |

Changeovers and rack shortage together (€100k) cost more than all failures together (€62k).

### Q5: Two fixes bring back most of the money
Reduction targets are based on what the plant has already reached: the before-LSS level for rack shortage and changeovers, and the cutter's −50% improvement for failures.

| # | Action | Saving / yr (likely) | Range | Break-even investment (5 yrs, 8%) |
|---|---|---|---|---|
| 1 | Restore rack flow | €23k | €14k–37k | €94k |
| 2 | Faster changeovers (SMED) | €20k | €13k–27k | €80k |
| 3–5 | Failure fixes (kiln car, dryer, hacking station) | €17k | €9k–27k | €67k |
| | **Total** | **€60k** | **€36k–91k** | **€241k** |

## Recommendations

1. **Fix the rack circulation first.** Rack shortage was almost zero before LSS and is now one of the biggest losses, so the plant has already shown it can run without it.
2. **Run a SMED project on the extruder press changeovers.** Getting back to the old level would already save about €13k a year.
3. **Handle failures machine by machine:** preventive maintenance for the dryer, faster repairs at the hacking station, and a root cause check for the kiln car transporter.

## Assumptions and limitations

- The margin per brick (€0.05–0.12) is an assumption, not plant data. The ranking of the actions does not depend on it.
- 252 production days a year is estimated from the share of calendar days with production in the data (× 365).
- The line is treated as a serial line, so one machine stop stops the whole line.
- The number of stops may be affected by changes in how stops were logged, so MTBF should be read with care. Minutes are more reliable than counts.
- The periods are in different seasons, so the changes cannot be fully explained by LSS. The tests show that something changed, not why.
- The kiln car transporter result is based on only 5 failures.
- Speed and quality losses are not analysed, because they cannot be linked to single machines in this data.

## Next steps

- Find the root cause of the rack shortage: number of racks, rack cycle time and kiln car flow.
- Replace the fixed low/mid/high scenarios with a Monte Carlo simulation of the savings.
- Track the recommended actions with the same SQL once they are in place.

## Tools

- **DuckDB (SQL)** for cleaning, validation and analysis, run in **DBeaver**
- **Python** only for the p-values of the statistical tests
- **HTML and Chart.js** for the dashboard, built with AI assistance from the SQL results

## Repository structure

```
data/raw/          original CSV files (not modified) and the dataset's own README
data/processed/    result tables exported from DuckDB
sql/               all SQL: cleaning views, validation, Q1–Q5
dashboard/         one-page HTML dashboard
images/            images for this README
```

**To reproduce:** create a DuckDB database (for example in DBeaver), run `sql/oee_analysis.sql` from top to bottom, and the views and result tables are rebuilt from `data/raw`. The file paths in the script point to `C:/SQLprojects/oee project/`, so change them to your own folder.
