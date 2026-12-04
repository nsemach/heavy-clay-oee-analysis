# Heavy Clay Brick Line: OEE and Downtime (SQL)

Analysis of a brick production line before and after a Lean Six Sigma (LSS) project: 91 production days and 1,175 stop events.
I wanted to find out whether LSS improved OEE, which machines stop the line, and what fixing it is worth.

**Main finding:** LSS made the line steadier, not better. Most lost time now comes from rack shortages and material changeovers, not breakdowns. Fixing those two is worth about €43k of a realistic €60k a year.

**Tools:** DuckDB (SQL), DBeaver, HTML + Chart.js

## Dashboard

One-page dashboard with the whole story: KPIs, daily OEE before and after LSS, stops per machine, lost margin and the savings per action.

![OEE dashboard](images/dashboard.png)

**[Open the interactive dashboard](https://nsemach.github.io/heavy-clay-oee-analysis/dashboard/)**

## Key findings

1. **OEE did not improve.** 65.6 % before, 64.2 % after LSS (Welch t-test, p = 0.52). Day-to-day variation did drop (SD 11.8 → 8.3 points).
2. **Availability is the biggest loss.** About 30 % of planned time is lost to stops. Speed (94 %) and quality (97 %) losses are much smaller.
3. **The extruder press is now the #1 stopper.** 44 → 55 min of stops per day. Three machines cause 81 % of all stop minutes.
4. **Changeovers and racks, not breakdowns.** Rack shortage went from 4.6 to 23.9 min/day and material changeovers from 17.1 to 27.3 min/day. Failures are only about a fifth of the critical machines' stop time.
5. **The 7 biggest loss items cost about €193k a year** in lost margin (at €0.08 per brick).
6. **A realistic reduction brings back about €60k a year**, enough to justify up to €241k of investment over 5 years.

## The most important data check

In October 2025 there are 13 days with 15–16 hours of planned time, but only the day shift is logged. Their OEE looks very low (~35 %).
**With these days included, OEE seems to improve after LSS (+5.2 points, p = 0.04). Without them there is no change.**
They are left out of the main analysis, and the all-days result is kept as a sensitivity check.

Other checks: one partial last day removed, an after-LSS file that looked 34× bigger (2,482 empty rows), no duplicate or overlapping stops, Greek values translated and the wire failure code unified between the periods.

## Recommendations

| # | Action | Saving / yr | Max investment (5 yrs, 8 %) |
|---|---|---|---|
| 1 | Restore rack flow (extruder, hacking station, dryer) | €23k | €94k |
| 2 | Faster changeovers on the extruder press (SMED) | €20k | €80k |
| 3 | Failure fixes: root cause for the kiln car, preventive maintenance for the dryer, shorter repairs at the hacking station | €17k | €67k |
| | **Total** | **€60k** (range €36k–91k) | **€241k** |

## Next steps

- Find the root cause of the rack shortage: number of racks and their cycle time.
- Track the actions with the same SQL after they are in place.

## What's in the repo

| Folder | Content |
|---|---|
| `sql/oee_analysis.sql` | Cleaning views, data validation and the analysis (Q1–Q5) |
| `data/raw/` | Original dataset files and their documentation |
| `data/processed/` | Result tables exported from DuckDB |
| `dashboard/` | One-page HTML dashboard |
| `images/` | Images for this README |

**SQL used:** CTEs, views, window functions (running totals, `LAG`, `MAX OVER`), Pareto analysis, Welch t-test, percentiles, MTBF/MTTR, scenario analysis with `VALUES`, present value of savings.

## How to run

1. From the repo root: `duckdb oee.duckdb < sql/oee_analysis.sql`. It builds the views from `data/raw/` and answers Q1–Q5.
2. In DBeaver the paths are read from DBeaver's own folder, so run `SET file_search_path = 'C:/path/to/repo';` first.
3. Open `dashboard/index.html` in a browser.

## Notes

- Data: Ntoas (2025), *OEE and Downtime datasets in Heavy Clay production line*, Zenodo, [DOI 10.5281/zenodo.17855209](https://doi.org/10.5281/zenodo.17855209), CC BY 4.0.
- Lost bricks = stop minutes × 97 good bricks per run minute × 252 production days a year. The margin per brick (€0.05–0.12) is an assumption, but it does not change the ranking of the actions.
- The line is treated as a serial line: one machine stop stops the whole line.
- The savings assume that the extra bricks can be fired in the kiln and sold. If the kiln is the real bottleneck or demand is the limit, the € values are too high.
- DuckDB has no t-distribution, so the p-values come from the t-statistic and degrees of freedom in Excel (`T.DIST.2T`).
- The periods are in different seasons, so the tests show that something changed, not that LSS caused it.
- Stop counts may be affected by how stops were logged, so MTBF should be read with care. The kiln car result is based on only 5 failures.
