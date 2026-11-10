-- OEE data before LSS
CREATE OR REPLACE VIEW raw_oee_before AS
SELECT * FROM read_csv('C:/SQLprojects/oee project/data/raw/OEEdataset.csv', header = true);

SELECT * FROM raw_oee_before LIMIT 10;

-- OEE data after LSS
CREATE OR REPLACE VIEW raw_oee_after AS
SELECT * FROM read_csv('C:/SQLprojects/oee project/data/raw/OEEdataset_afterLSS.csv', header = true);

SELECT * FROM raw_oee_after LIMIT 10;

-- stop events before LSS
CREATE OR REPLACE VIEW raw_dt_before AS
SELECT * FROM read_csv('C:/SQLprojects/oee project/data/raw/DowntimeDataset.csv', header = true);

SELECT * FROM raw_dt_before LIMIT 10

-- stop events after LSS
CREATE OR REPLACE VIEW raw_dt_after AS
SELECT * FROM read_csv('C:/SQLprojects/oee project/data/raw/DowntimeDataset_afterLSS.csv', header = true);

SELECT * FROM raw_dt_after LIMIT 10;


-- DATA CLEANING

-- oee: before + after in one view, column names unified, 3 empty rows removed
-- long_day: 15-16 h planned but only day shift logged (13 days, Oct 2025)
-- partial_day: 2026-04-03 is an incomplete last day
CREATE OR REPLACE VIEW oee AS
SELECT *,
       planned_time_sec > 36000 AS long_day,
       date = DATE '2026-04-03' AS partial_day
FROM (
    SELECT 'before' AS period, shiftDate AS date, OEE AS oee, Availability AS availability,
           Performance AS performance, Quality AS quality,
           "Sumof goodProductionTimeSec" AS good_run_sec, "Sum of slowProductionTimeSec" AS slow_run_sec,
           "Sumof plannedTime" AS planned_time_sec, "Sumof idealProductionQuantity" AS ideal_qty,
           "Sum of plannedStopsTimeSec" AS planned_stop_sec, "Sum of unplannedStopsTimeSec" AS unplanned_stop_sec,
           "Sum of goodQty" AS good_qty, "Sum of totalQty" AS total_qty
    FROM raw_oee_before
    WHERE shiftDate IS NOT NULL
    UNION ALL
    SELECT 'after', shiftDate, OEE, Availability, Performance, Quality,
           "Sum of goodProdction", "Sum of slowProduction", "Sum of plannedTime", "Sum of idealQty",
           "Sum of plannedStopsTimeSec", "Sum of unplannedStopsTimeSec", "Sum of goodQty", "Sum of totalQty"
    FROM raw_oee_after
);

-- downtime: before + after in one view, empty rows and columns removed, greek values translated
-- stop_comparable: before LSS wire failures were logged as MECHANICAL FAILURE with note 'WIRE FAILURE'
CREATE OR REPLACE VIEW downtime AS
SELECT *,
       CASE WHEN period = 'before' AND stop = 'MECHANICAL FAILURE'
                 AND stop_location = 'CUTTER' AND operator_note ILIKE '%WIRE%'
            THEN 'WIRE FAILURE' ELSE stop END AS stop_comparable
FROM (
    SELECT 'before' AS period, "Date" AS date,
           REPLACE(Productcode, '9ΚΚ25Η', '9KK25H') AS product_code,
           CASE WHEN Stop = 'AUTOMATION FAILURE' THEN 'FAILURE' ELSE StopGroup END AS stop_group,
           Stop AS stop, StopType AS stop_type, StopLocation AS stop_location, ExtraText AS operator_note,
           StopStartTime AS stop_start, StopEndTime AS stop_end, "StopDuration(min)"::DOUBLE AS duration_min
    FROM raw_dt_before
    UNION ALL
    SELECT 'after', "Date", "Product code", "Stop group",
           REPLACE("Stop", 'ΕΛΕΓΧΟΣ ΠΟΙΟΤΗΤΑΣ', 'QUALITY CONTROL'),
           "Stop type",
           CASE "Stop Location"
                WHEN 'ΜΕΤΑΦΟΡΕΑΣ ΑΔΕΙΩΝ ΤΕΛΑΡΩΝ' THEN 'EMPTY RACK TRANSPORTER'
                WHEN 'ΕΝΔΙΑΜΕΣΟΣ ΜΕΤΑΦΟΡΕΑΣ ΤΕΛΑΡΩΝ' THEN 'MIDDLE RACK TRANSPORTER'
                ELSE "Stop Location" END,
           "Extra text", "Stop start time", "Stop end time", "Stop duration (min) (TTR)"::DOUBLE
    FROM raw_dt_after
    WHERE "Date" IS NOT NULL
);


-- DATA VALIDATION

-- rows per period: oee 62 / 43 days, downtime 635 / 540 stops
SELECT 'oee' AS source, period, COUNT(*) AS n_rows, MIN(date) AS first_day, MAX(date) AS last_day FROM oee GROUP BY ALL
UNION ALL
SELECT 'downtime', period, COUNT(*), MIN(date), MAX(date) FROM downtime GROUP BY ALL;

-- duplicate days: 0 rows
SELECT date FROM oee GROUP BY date HAVING COUNT(*) > 1;

-- duplicate stops (same start, location and stop): 0 rows
SELECT period, stop_start, stop_location, stop, COUNT(*) AS n
FROM downtime
GROUP BY ALL
HAVING COUNT(*) > 1;

-- overlapping stops (a stop starts before any earlier stop has ended): 0 rows
-- serial line -> overlaps would count the same lost time twice
-- previous_end = latest end time of all earlier stops (catches a long stop still running)
WITH ordered_stops AS (
    SELECT period, stop_location, stop, stop_start, stop_end,
           MAX(stop_end) OVER (PARTITION BY period ORDER BY stop_start, stop_end
                               ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS previous_end
    FROM downtime
)
SELECT period, stop_location, stop, stop_start, stop_end, previous_end
FROM ordered_stops
WHERE stop_start < previous_end;

-- OEE = A x P x Q: only 2025-10-22 is off -> calculate OEE from sums, not from the oee column
SELECT date, oee, ROUND(availability * performance * quality, 4) AS a_p_q
FROM oee
WHERE ABS(oee - availability * performance * quality) > 0.005;

-- stop minutes match between files (planned = both planned stop types) -> tables can be joined by date
-- result: only 2026-04-03 differs (> 5 min)
WITH d AS (
    SELECT date,
           SUM(duration_min) FILTER (WHERE stop_type = 'Unplanned')  AS unplanned_min,
           SUM(duration_min) FILTER (WHERE stop_type <> 'Unplanned') AS planned_min
    FROM downtime
    GROUP BY date
)
SELECT o.date,
       ROUND(o.unplanned_stop_sec / 60) AS oee_unplanned_min, d.unplanned_min AS dt_unplanned_min,
       ROUND(o.planned_stop_sec / 60)   AS oee_planned_min,   d.planned_min   AS dt_planned_min
FROM oee o
LEFT JOIN d USING (date)
WHERE ABS(o.unplanned_stop_sec / 60 - COALESCE(d.unplanned_min, 0)) > 5
   OR ABS(o.planned_stop_sec / 60 - COALESCE(d.planned_min, 0)) > 5;

-- long days pull OEE down: before 0.66 without them, 0.54 with them (after 0.63)
SELECT period, long_day, COUNT(*) AS days,
       ROUND(SUM(good_run_sec + slow_run_sec) / SUM(planned_time_sec)
           * SUM(total_qty) / SUM(ideal_qty)
           * SUM(good_qty) / SUM(total_qty), 3) AS oee_weighted
FROM oee
GROUP BY ALL
ORDER BY period DESC, long_day;


--  MAIN Which machines should the plant target with its next maintenance and improvement actions, and with what approach, to reduce lost production the most?

--1. How did OEE change after the Lean Six Sigma (LSS) implementation, is the change statistically significant, and which component is the largest remaining loss?

-- partial_day (2026-04-03, incomplete last day) is removed from every Q1 calculation

-- A: descriptive stats (main: without the 13 long days)
SELECT period,
AVG(oee) as avg_oee, STDDEV(oee) as stddev_oee, MEDIAN(oee) as median_oee,
AVG(availability) as avg_av, STDDEV(availability) as stddev_av, MEDIAN(availability) as median_av,
AVG(performance) as avg_P, STDDEV(performance) as stddev_P, MEDIAN(performance) as median_P,
AVG(quality) as avg_Q, STDDEV(quality) as stddev_Q, MEDIAN(quality) as median_Q,
count(*) as count_of_days
FROM oee
WHERE NOT long_day AND NOT partial_day
GROUP BY period

-- days when the line ran above ideal speed (perfromance > 1.00)
select period, performance
from oee
WHERE performance > 1.00 AND NOT partial_day
ORDER BY 1 DESC

-- capped performance without the 13 long days
with new_table_change_performance_and_oee as (
SELECT period as period, LEAST(performance, 1.00) as performance , availability as availability , quality as quality, (LEAST(performance, 1)*availability*quality) as oee
FROM oee
WHERE NOT long_day AND NOT partial_day
)
SELECT period,
AVG(oee) as avg_oee, STDDEV(oee) as stddev_oee, MEDIAN(oee) as median_oee,
AVG(availability) as avg_av, STDDEV(availability) as stddev_av, MEDIAN(availability) as median_av,
AVG(performance) as avg_P, STDDEV(performance) as stddev_P, MEDIAN(performance) as median_P,
AVG(quality) as avg_Q, STDDEV(quality) as stddev_Q, MEDIAN(quality) as median_Q,
count(*) as count_of_days
FROM new_table_change_performance_and_oee
GROUP BY period

-- B: Welch t-test, did average OEE change after LSS? (main: without the 13 long days)
WITH stats AS (
SELECT period, AVG(oee) as avg_oee, VAR_SAMP(oee) as variance, COUNT(*) as days
FROM oee
WHERE NOT long_day AND NOT partial_day
GROUP BY period
)
SELECT a.avg_oee - b.avg_oee as oee_change,
(a.avg_oee - b.avg_oee) / SQRT(a.variance / a.days + b.variance / b.days) as t_stat,
POWER(a.variance / a.days + b.variance / b.days, 2)
/ (POWER(a.variance / a.days, 2) / (a.days - 1) + POWER(b.variance / b.days, 2) / (b.days - 1)) as df
FROM stats a
JOIN stats b ON a.period = 'after' AND b.period = 'before'

-- same Welch t-test with all days
-- sensitivity check (includes the 13 long days)
WITH stats AS (
SELECT period, AVG(oee) as avg_oee, VAR_SAMP(oee) as variance, COUNT(*) as days
FROM oee
WHERE NOT partial_day
GROUP BY period
)
SELECT a.avg_oee - b.avg_oee as oee_change,
(a.avg_oee - b.avg_oee) / SQRT(a.variance / a.days + b.variance / b.days) as t_stat,
POWER(a.variance / a.days + b.variance / b.days, 2)
/ (POWER(a.variance / a.days, 2) / (a.days - 1) + POWER(b.variance / b.days, 2) / (b.days - 1)) as df
FROM stats a
JOIN stats b ON a.period = 'after' AND b.period = 'before'

-- C: gap to 100 % for each OEE component after LSS
SELECT
1 - AVG(availability) as availability_loss,
1 - AVG(performance) as performance_loss,
1 - AVG(quality) as quality_loss
FROM oee
WHERE period = 'after' AND NOT long_day AND NOT partial_day

-- same with performance capped at 1
SELECT
1 - AVG(availability) as availability_loss,
1 - AVG(LEAST(performance, 1.00)) as performance_loss,
1 - AVG(quality) as quality_loss
FROM oee
WHERE period = 'after' AND NOT long_day AND NOT partial_day


--2. Which machines cause the most downtime, and did their ranking change after LSS?

-- the 13 long days and partial_day (2026-04-03, incomplete last day) are removed from every Q2 query

-- number of removed Planned - Not included in OEE stops
SELECT count(*) as removed_stops
FROM downtime
WHERE stop_type = 'Planned - Not included in OEE'
AND date NOT IN (SELECT date FROM oee WHERE long_day OR partial_day)

-- Pareto: which machines cause 80 % of OEE stop minutes (without the 13 long days)
-- oee_stops = stops that count in OEE
CREATE OR REPLACE VIEW q2_pareto AS
with oee_stops as (
SELECT period, stop_location, duration_min
FROM downtime
WHERE NOT stop_type = 'Planned - Not included in OEE'
AND date NOT IN (SELECT date FROM oee WHERE long_day OR partial_day)
),
-- total stop minutes and stop count per machine
minutes_per_machine as (
SELECT period, stop_location, SUM(duration_min) as stop_minutes, count(*) as stop_count
FROM oee_stops
GROUP BY period, stop_location
),
-- machine share of all stop minutes and running total from the biggest machine down
pareto as (
SELECT period, stop_location, stop_minutes, stop_count,
100.0 * stop_minutes / SUM(stop_minutes) OVER (PARTITION BY period) as share_pct,
100.0 * SUM(stop_minutes) OVER (PARTITION BY period ORDER BY stop_minutes DESC, stop_location ROWS UNBOUNDED PRECEDING)
/ SUM(stop_minutes) OVER (PARTITION BY period) as cumulative_pct
FROM minutes_per_machine
)
-- machines are in the 80 % group until cumulative_pct passes 80
SELECT period, stop_location, ROUND(stop_minutes) as stop_minutes, stop_count,
ROUND(share_pct, 1) as share_pct, ROUND(cumulative_pct, 1) as cumulative_pct
FROM pareto
ORDER BY period DESC, stop_minutes DESC

-- stop minutes and stops per production day, so periods of different length can be compared
-- (without the 13 long days)
CREATE OR REPLACE VIEW q2_per_day AS
with oee_stops as (
SELECT period, stop_location, duration_min
FROM downtime
WHERE NOT stop_type = 'Planned - Not included in OEE'
AND date NOT IN (SELECT date FROM oee WHERE long_day OR partial_day)
),
-- total stop minutes and stop count per machine
minutes_per_machine as (
SELECT period, stop_location, SUM(duration_min) as stop_minutes, count(*) as stop_count
FROM oee_stops
GROUP BY period, stop_location
),
-- production days per period (before 49, after 42)
production_days as (
SELECT period, COUNT(*) as days
FROM oee
WHERE NOT long_day AND NOT partial_day
GROUP BY period
)
SELECT m.period, m.stop_location,
ROUND(m.stop_minutes / d.days, 1) as stop_minutes_per_day,
ROUND(m.stop_count / d.days, 2) as stops_per_day
FROM minutes_per_machine m
JOIN production_days d ON m.period = d.period
ORDER BY m.period DESC, stop_minutes_per_day DESC


-- Pareto of failure minutes per machine (stop_group FAILURE only, without the 13 long days)
with oee_stops as (
SELECT period, stop_location, duration_min
FROM downtime
WHERE stop_group = 'FAILURE'
AND date NOT IN (SELECT date FROM oee WHERE long_day OR partial_day)
),
-- total stop minutes and stop count per machine
minutes_per_machine as (
SELECT period, stop_location, SUM(duration_min) as stop_minutes, count(*) as stop_count
FROM oee_stops
GROUP BY period, stop_location
),
-- machine share of all stop minutes and running total from the biggest machine down
pareto as (
SELECT period, stop_location, stop_minutes, stop_count,
100.0 * stop_minutes / SUM(stop_minutes) OVER (PARTITION BY period) as share_pct,
100.0 * SUM(stop_minutes) OVER (PARTITION BY period ORDER BY stop_minutes DESC, stop_location ROWS UNBOUNDED PRECEDING)
/ SUM(stop_minutes) OVER (PARTITION BY period) as cumulative_pct
FROM minutes_per_machine
)
-- machines are in the 80 % group until cumulative_pct passes 80
SELECT period, stop_location, ROUND(stop_minutes) as stop_minutes, stop_count,
ROUND(share_pct, 1) as share_pct, ROUND(cumulative_pct, 1) as cumulative_pct
FROM pareto
ORDER BY period DESC, stop_minutes DESC

-- K2 FINDINGS (OEE stops, without long days and partial day; after = current state)
-- After LSS 3 machines cause 80.9 % of OEE stop minutes: EXTRUDER PRESS 39.9 %,
--   HACKING STATION 29.5 %, DRYER 11.5 %. Before LSS 5 machines were needed for 80 %.
-- Ranking changed: before HACKING STATION was 1st (32.1 %), after EXTRUDER PRESS is 1st.
-- Per production day (before 49, after 42 days):
--   EXTRUDER PRESS 44.0 -> 55.0 min/day, stops 2.65 -> 4.48/day (worse)
--   HACKING STATION 46.8 -> 40.6 min/day (better)
--   DRYER 14.8 -> 15.8 min/day (about the same)
--   CUTTER 8.2 -> 4.1 min/day (better, likely LSS target)
-- Failures are only ~30 % of OEE stop minutes (after ~1 690 of ~5 780 min).
--   EXTRUDER PRESS has only 99 failure minutes after -> its downtime is not failures (see K3):
--   setups 1 166, materials 525, operational 519, failures 99 min.
-- Failure Pareto after: HACKING STATION 23.3 %, DRYER 23.2 %, KILN CAR TRANSPORTER (EXIT) 17.3 %,
--   HYDRAULIC ELEVATOR (UNLOADING) 14.2 % -> these 4 machines are analysed in K3a.


--3. Is the downtime of the critical machines driven by frequent failures, long repairs, or planned stops, and what are the underlying causes?
-- setup and material stops per machine and period (without long days and partial day)
SELECT stop_group, stop_location, COUNT(*) AS stop_count, period, SUM(duration_min) AS stop_minutes
FROM downtime
WHERE date NOT IN (SELECT date FROM oee WHERE long_day OR partial_day) AND stop_group IN ('SETUPS-CHANGEOVERS', 'MATERIALS')
GROUP BY 1, 2, 4
ORDER BY 1 desc, 4 desc, 3 desc

-- K3 overview FINDINGS
-- EXTRUDER PRESS setups grew: 53 -> 59 stops, 915 -> 1 166 min -> analysed in K3c.
-- HACKING STATION material stops: 1 669 -> 1 172 min with about the same count (125 -> 130).
-- EXTRUDER PRESS material stops are new after LSS: 4 -> 74 stops, 19 -> 525 min,
--   mostly explained by new RACK STARVATION stops (see K3b); likely a real rack shortage
--   since it appears on three machines, but a new logging code cannot be ruled out.

-- K3a failure analysis: MTBF, MTTR, p50 and p90 per machine
-- (HACKING STATION, DRYER, KILN CAR TRANSPORTER (EXIT), HYDRAULIC ELEVATOR (UNLOADING), CUTTER)

CREATE OR REPLACE VIEW q3a_failures AS
with calculation as (SELECT stop_location, SUM(duration_min) as total_stop_time, count(*) as number_of_stops, period,
QUANTILE_CONT(duration_min, 0.5) as p50, QUANTILE_CONT(duration_min, 0.9) as p90
FROM downtime
WHERE stop_group = 'FAILURE' AND stop_location IN ('HACKING STATION', 'DRYER', 'HYDRAULIC ELEVATOR (UNLOADING)', 'KILN CAR TRANSPORTER (EXIT)', 'CUTTER') AND date NOT IN (SELECT date FROM oee WHERE long_day OR partial_day)
GROUP BY 1, 4
),
running_time as (SELECT period, SUM(good_run_sec + slow_run_sec) as total_running_time FROM oee
WHERE date NOT IN (SELECT date FROM oee WHERE long_day OR partial_day)
GROUP BY period
),
result_table as (SELECT c.period, c.stop_location, c.number_of_stops, ROUND((r.total_running_time/60)/ c.number_of_stops, 2) as MTBF, ROUND(c.total_stop_time / c.number_of_stops, 2) as MTTR,
ROUND(c.p50, 2) as p50, ROUND(c.p90, 2) as p90 FROM calculation c
JOIN running_time r ON r.period = c.period
)
SELECT period, stop_location, number_of_stops, MTBF, MTTR, p50, p90 FROM result_table
ORDER BY 1 DESC, 2 ASC

-- K3a FINDINGS (failures, without long days and partial day; after = current state)
-- DRYER: most frequent failures on the line (MTBF ~416 min run time after, ~286 before).
--   Repairs short and consistent (MTTR ~12, p50 8, p90 ~20, p90/p50 ~2.4).
--   -> Problem is failure frequency, not repair length -> preventive / condition-based maintenance.
-- HACKING STATION: few failures (MTBF ~1000 min, unchanged), but long and uneven repairs
--   (MTTR ~30 > p50 19, p90 ~73, p90/p50 ~3.9). A few long repairs dominate.
--   -> Reduce MTTR: identify the long failures (stop, operator_note), spare parts, repair instructions.
-- HYDRAULIC ELEVATOR (UNLOADING): after LSS more frequent (MTBF 1009 -> 665) but shorter repairs
--   (MTTR 21.7 -> 12.0). Count change may partly reflect logging changes.
-- KILN CAR TRANSPORTER (EXIT): no failures before, 5 after. Rare but very long (MTTR ~58, p90 ~150).
--   New problem after LSS. Only 5 observations -> uncertain.
-- CUTTER (reference, likely LSS target - wire failures): both improved after LSS,
--   MTBF 369 -> 554 (fewer failures) and MTTR 7.0 -> 5.0, p90 12.9 -> 7.7.
--   Example of what a successful improvement looks like in these metrics.
-- CAVEAT: MTBF is based on stop counts, which may be affected by changed logging granularity.
--   MTBF assumes each machine runs whenever the line runs (serial line).

-- K3b unplanned material stop analysis for hacking station, extruder press and dryer, by period
CREATE OR REPLACE VIEW q3b_materials AS
with result_table as(SELECT period, stop_location, stop,  SUM(duration_min) as total_minutes, count(*) as number_of_stops,
QUANTILE_CONT(duration_min, 0.5) as p50, QUANTILE_CONT(duration_min, 0.9) as p90 FROM downtime
WHERE stop_group = 'MATERIALS' AND stop_type = 'Unplanned' AND stop_location IN ('HACKING STATION', 'EXTRUDER PRESS', 'DRYER') AND date NOT IN (SELECT date FROM oee WHERE long_day OR partial_day)
GROUP BY 1,2,3
),
production_days as (SELECT period, COUNT(*) as days
FROM oee
WHERE NOT long_day AND NOT partial_day
GROUP BY period
)
SELECT r.period, r.stop_location, r.stop, r.total_minutes, r.number_of_stops,
ROUND((r.total_minutes / p.days) ,2) as min_per_day, ROUND((r.total_minutes / r.number_of_stops), 2) as avg_duration,
ROUND(r.p50, 2) as p50, ROUND(r.p90, 2) as p90
FROM result_table r
JOIN production_days p ON p.period = r.period
ORDER BY r.period DESC, min_per_day DESC

-- K3b FINDINGS (unplanned material stops, min per production day)
-- HACKING STATION manual brick handling halved: 31.6 -> 16.0 min/day (113 -> 66 stops)
--   -> biggest single improvement after LSS.
-- Rack shortage is the new main material problem after LSS:
--   EXTRUDER PRESS rack starvation 0 -> 8.6 min/day (49 stops),
--   HACKING STATION rack starvation 1.5 -> 8.3 min/day (7 -> 48 stops),
--   DRYER racks 0.4 -> 3.8 min/day.
--   -> Line waits for empty racks -> check rack flow / number of racks, not the machines.
-- New stop codes after LSS (EXTRUSION DEFECTS, CRACKED / WET WIP BRICKS) may partly reflect
--   more detailed logging, not new problems.

-- K3c setup / changeover analysis for extruder press, by period
CREATE OR REPLACE VIEW q3c_setups AS
with result_table as (
SELECT period, stop_location, stop_type, stop, SUM(duration_min) as total_minutes, count(*) as number_of_stops,
QUANTILE_CONT(duration_min, 0.5) as p50, QUANTILE_CONT(duration_min, 0.9) as p90
FROM downtime
WHERE stop_group = 'SETUPS-CHANGEOVERS' AND stop_location = 'EXTRUDER PRESS' AND stop_type <> 'Planned - Not included in OEE'
AND date NOT IN (SELECT date FROM oee WHERE long_day OR partial_day)
GROUP BY period, stop_location, stop_type, stop
),
production_days as (SELECT period, COUNT(*) as days
FROM oee
WHERE NOT long_day AND NOT partial_day
GROUP BY period
)
SELECT r.period, r.stop_location, r.stop_type, r.stop, r.number_of_stops,
ROUND(r.total_minutes, 2) as total_minutes,
ROUND(r.total_minutes / p.days, 2) as min_per_day,
ROUND(r.total_minutes / r.number_of_stops, 2) as avg_duration,
ROUND(r.p50, 2) as p50,
ROUND(r.p90, 2) as p90
FROM result_table r
JOIN production_days p ON p.period = r.period
ORDER BY r.period DESC, min_per_day DESC

-- K3c FINDINGS (extruder press setups, min per production day)
-- Material changeovers (planned, included in OEE) are the largest setup loss and grew after LSS:
--   17.1 -> 27.3 min/day, 51 -> 57 changeovers (1.04 -> 1.36 per day),
--   avg 16.4 -> 20.1 min, p50 13.8 -> 18.0, p90 25.6 -> 28.0.
--   -> Changeovers became both more frequent and longer.
--   -> SMED (shorter changeovers) and production planning (fewer product changes) are the levers.
-- p90/p50 ~1.6 -> changeovers are consistent and standardisable -> supports SMED.
-- Unplanned calibrations and wire roll replacements are small (< 2 min/day).


--4. How much lost production (bricks and euros) does the downtime of the critical machines cause?

-- K4 uses the after period (current state), partial day removed. After = 42 production days.

-- line speed after LSS, bricks per run minute
-- realistic_speed = good bricks actually made per run minute (used for lost production)
-- ideal_speed = bricks per run minute at the ideal rate
SELECT (SUM(good_qty)/SUM(good_run_sec + slow_run_sec)*60) as realistic_speed, (SUM(ideal_qty)/SUM(good_run_sec + slow_run_sec)*60) as ideal_speed FROM oee
WHERE period = 'after' AND DATE NOT IN (SELECT date FROM oee WHERE partial_day)

-- K4a-K4d are detail queries for checking; K4e is the summary used in the analysis.

-- K4a detail: rack starvation minutes per machine (all machines)
SELECT stop_location, SUM(duration_min) as total_of_minutes,
ROUND(SUM(duration_min) / (SELECT COUNT(*) FROM oee WHERE period = 'after' AND NOT partial_day), 2) as min_per_day
FROM downtime
WHERE period = 'after' AND stop IN ('RACK STARVATION', 'RACKS')
AND date NOT IN (SELECT date FROM oee WHERE partial_day)
GROUP BY 1
ORDER BY 2 DESC

-- K4b detail: material changeover minutes, extruder press only
SELECT stop_location, SUM(duration_min) as total_of_minutes,
ROUND(SUM(duration_min) / (SELECT COUNT(*) FROM oee WHERE period = 'after' AND NOT partial_day), 2) as min_per_day
FROM downtime
WHERE period = 'after' AND stop_location = 'EXTRUDER PRESS' AND stop = 'MATERIAL CHANGEOVER'
AND date NOT IN (SELECT date FROM oee WHERE partial_day)
GROUP BY 1

-- K4c detail: manual brick handling minutes, hacking station only
SELECT stop_location, SUM(duration_min) as total_of_minutes,
ROUND(SUM(duration_min) / (SELECT COUNT(*) FROM oee WHERE period = 'after' AND NOT partial_day), 2) as min_per_day
FROM downtime
WHERE period = 'after' AND stop_location = 'HACKING STATION' AND stop = 'MANUAL BRICK HANDLING'
AND date NOT IN (SELECT date FROM oee WHERE partial_day)
GROUP BY 1

-- K4d detail: failure minutes per machine (dryer and hacking station; hydraulic elevator and kiln car optional)
SELECT stop_location, SUM(duration_min) as total_of_minutes,
ROUND(SUM(duration_min) / (SELECT COUNT(*) FROM oee WHERE period = 'after' AND NOT partial_day), 2) as min_per_day
FROM downtime
WHERE period = 'after' AND stop_group = 'FAILURE'
AND stop_location IN ('DRYER', 'HACKING STATION', 'HYDRAULIC ELEVATOR (UNLOADING)', 'KILN CAR TRANSPORTER (EXIT)')
AND date NOT IN (SELECT date FROM oee WHERE partial_day)
GROUP BY 1
ORDER BY 2 DESC

-- K4e summary: lost bricks per loss item (K4a-K4d combined)
-- lost bricks per day = stop minutes per day x line speed (serial line: when one machine stops, the line stops)
-- realistic = good bricks actually made per run minute, upper bound = ideal speed
-- production days after LSS (one row)

CREATE OR REPLACE VIEW k4_losses AS
with production_days as (
SELECT COUNT(*) as days
FROM oee
WHERE period = 'after' AND NOT partial_day
),
-- line speed in bricks per run minute: realistic and ideal (one row)
line_speed as (
SELECT SUM(good_qty) / SUM(good_run_sec + slow_run_sec) * 60 as realistic_speed,
SUM(ideal_qty) / SUM(good_run_sec + slow_run_sec) * 60 as ideal_speed
FROM oee
WHERE period = 'after' AND NOT partial_day
),
-- OEE stops after LSS without the partial day
after_stops as (
SELECT stop_location, stop_group, stop, duration_min
FROM downtime
WHERE period = 'after'
AND stop_type <> 'Planned - Not included in OEE'
AND date NOT IN (SELECT date FROM oee WHERE partial_day)
),
-- K4a rack starvation, all machines
rack_starvation as (
SELECT 'rack starvation (all machines)' as loss_item, SUM(duration_min) as total_minutes
FROM after_stops
WHERE stop IN ('RACK STARVATION', 'RACKS')
),
-- K4b material changeovers, extruder press
material_changeover as (
SELECT 'material changeover (extruder press)' as loss_item, SUM(duration_min) as total_minutes
FROM after_stops
WHERE stop_location = 'EXTRUDER PRESS' AND stop = 'MATERIAL CHANGEOVER'
),
-- K4c manual brick handling, hacking station
manual_handling as (
SELECT 'manual brick handling (hacking station)' as loss_item, SUM(duration_min) as total_minutes
FROM after_stops
WHERE stop_location = 'HACKING STATION' AND stop = 'MANUAL BRICK HANDLING'
),
-- K4d failures, one row per machine
failures as (
SELECT 'failures (' || LOWER(stop_location) || ')' as loss_item, SUM(duration_min) as total_minutes
FROM after_stops
WHERE stop_group = 'FAILURE'
AND stop_location IN ('DRYER', 'HACKING STATION', 'HYDRAULIC ELEVATOR (UNLOADING)', 'KILN CAR TRANSPORTER (EXIT)')
GROUP BY stop_location
),
-- all loss items in one table
loss_items as (
SELECT loss_item, total_minutes FROM rack_starvation
UNION ALL
SELECT loss_item, total_minutes FROM material_changeover
UNION ALL
SELECT loss_item, total_minutes FROM manual_handling
UNION ALL
SELECT loss_item, total_minutes FROM failures
),
-- production days and calendar days per period (for the yearly estimate)
after_days as (SELECT COUNT(*) as a_production_days, MAX(date) - MIN(date) + 1 as a_calendar_days
FROM oee
WHERE period = 'after'
),
before_days as (SELECT COUNT(*) as b_production_days, MAX(date) - MIN(date) + 1 as b_calendar_days
FROM oee
WHERE period = 'before'
),
-- assumptions (one row): production days per year from the data, margin per brick in EUR (low / mid / high)
assumptions as (
SELECT ROUND((b_production_days + a_production_days) / (a_calendar_days + b_calendar_days) * 365, 0) as production_days_per_year,
0.05 as margin_low,
0.08 as margin_mid,
0.12 as margin_high
FROM after_days
CROSS JOIN before_days
),
results as (SELECT l.loss_item,
l.total_minutes,
ROUND(l.total_minutes / d.days, 2) as min_per_day,
ROUND(l.total_minutes / d.days * s.realistic_speed) as lost_bricks_per_day_realistic,
ROUND(l.total_minutes / d.days * s.ideal_speed) as lost_bricks_per_day_upper,
ROUND(l.total_minutes / d.days * s.realistic_speed * a.production_days_per_year) as lost_bricks_per_year,
ROUND(l.total_minutes / d.days * s.realistic_speed * a.production_days_per_year * a.margin_low) as lost_eur_per_year_low,
ROUND(l.total_minutes / d.days * s.realistic_speed * a.production_days_per_year * a.margin_mid) as lost_eur_per_year_mid,
ROUND(l.total_minutes / d.days * s.realistic_speed * a.production_days_per_year * a.margin_high) as lost_eur_per_year_high
FROM loss_items l
CROSS JOIN production_days d
CROSS JOIN line_speed s
CROSS JOIN assumptions a
)
SELECT * FROM (
SELECT * FROM results
UNION ALL
SELECT 'TOTAL (critical loss items)', SUM(total_minutes), ROUND(SUM(min_per_day), 2), SUM(lost_bricks_per_day_realistic), SUM(lost_bricks_per_day_upper),
SUM(lost_bricks_per_year), SUM(lost_eur_per_year_low), SUM(lost_eur_per_year_mid), SUM(lost_eur_per_year_high) FROM results
) AS final
-- TOTAL row last, loss items from biggest down
ORDER BY loss_item LIKE 'TOTAL%', total_minutes DESC

-- K4f before LSS: same calculation as K4e with before minutes (without the 13 long days)
-- uses the after line speed, the same margins and the same production days per year,
-- so the difference to K4e comes only from the stop minutes
-- production days before LSS without long days (one row)
with production_days as (
SELECT COUNT(*) as days
FROM oee
WHERE period = 'before' AND NOT long_day AND NOT partial_day
),
-- after line speed in bricks per run minute: realistic and ideal (one row)
line_speed as (
SELECT SUM(good_qty) / SUM(good_run_sec + slow_run_sec) * 60 as realistic_speed,
SUM(ideal_qty) / SUM(good_run_sec + slow_run_sec) * 60 as ideal_speed
FROM oee
WHERE period = 'after' AND NOT partial_day
),
-- OEE stops before LSS without the long days
before_stops as (
SELECT stop_location, stop_group, stop, duration_min
FROM downtime
WHERE period = 'before'
AND stop_type <> 'Planned - Not included in OEE'
AND date NOT IN (SELECT date FROM oee WHERE long_day OR partial_day)
),
-- rack starvation, all machines
rack_starvation as (
SELECT 'rack starvation (all machines)' as loss_item, SUM(duration_min) as total_minutes
FROM before_stops
WHERE stop IN ('RACK STARVATION', 'RACKS')
),
-- material changeovers, extruder press
material_changeover as (
SELECT 'material changeover (extruder press)' as loss_item, SUM(duration_min) as total_minutes
FROM before_stops
WHERE stop_location = 'EXTRUDER PRESS' AND stop = 'MATERIAL CHANGEOVER'
),
-- manual brick handling, hacking station
manual_handling as (
SELECT 'manual brick handling (hacking station)' as loss_item, SUM(duration_min) as total_minutes
FROM before_stops
WHERE stop_location = 'HACKING STATION' AND stop = 'MANUAL BRICK HANDLING'
),
-- failures, one row per machine (kiln car transporter had no failures before)
failures as (
SELECT 'failures (' || LOWER(stop_location) || ')' as loss_item, SUM(duration_min) as total_minutes
FROM before_stops
WHERE stop_group = 'FAILURE'
AND stop_location IN ('DRYER', 'HACKING STATION', 'HYDRAULIC ELEVATOR (UNLOADING)', 'KILN CAR TRANSPORTER (EXIT)')
GROUP BY stop_location
),
-- all loss items in one table
loss_items as (
SELECT loss_item, total_minutes FROM rack_starvation
UNION ALL
SELECT loss_item, total_minutes FROM material_changeover
UNION ALL
SELECT loss_item, total_minutes FROM manual_handling
UNION ALL
SELECT loss_item, total_minutes FROM failures
),
-- production days and calendar days per period (same yearly estimate as K4e)
after_days as (SELECT COUNT(*) as a_production_days, MAX(date) - MIN(date) + 1 as a_calendar_days
FROM oee
WHERE period = 'after'
),
before_days as (SELECT COUNT(*) as b_production_days, MAX(date) - MIN(date) + 1 as b_calendar_days
FROM oee
WHERE period = 'before'
),
-- assumptions (one row): same as K4e
assumptions as (
SELECT ROUND((b_production_days + a_production_days) / (a_calendar_days + b_calendar_days) * 365, 0) as production_days_per_year,
0.05 as margin_low,
0.08 as margin_mid,
0.12 as margin_high
FROM after_days
CROSS JOIN before_days
),
results as (SELECT l.loss_item,
l.total_minutes,
ROUND(l.total_minutes / d.days, 2) as min_per_day,
ROUND(l.total_minutes / d.days * s.realistic_speed) as lost_bricks_per_day_realistic,
ROUND(l.total_minutes / d.days * s.ideal_speed) as lost_bricks_per_day_upper,
ROUND(l.total_minutes / d.days * s.realistic_speed * a.production_days_per_year) as lost_bricks_per_year,
ROUND(l.total_minutes / d.days * s.realistic_speed * a.production_days_per_year * a.margin_low) as lost_eur_per_year_low,
ROUND(l.total_minutes / d.days * s.realistic_speed * a.production_days_per_year * a.margin_mid) as lost_eur_per_year_mid,
ROUND(l.total_minutes / d.days * s.realistic_speed * a.production_days_per_year * a.margin_high) as lost_eur_per_year_high
FROM loss_items l
CROSS JOIN production_days d
CROSS JOIN line_speed s
CROSS JOIN assumptions a
)
SELECT * FROM (
SELECT * FROM results
UNION ALL
SELECT 'TOTAL (critical loss items)', SUM(total_minutes), ROUND(SUM(min_per_day), 2), SUM(lost_bricks_per_day_realistic), SUM(lost_bricks_per_day_upper),
SUM(lost_bricks_per_year), SUM(lost_eur_per_year_low), SUM(lost_eur_per_year_mid), SUM(lost_eur_per_year_high) FROM results
) AS final
-- TOTAL row last, loss items from biggest down
ORDER BY loss_item LIKE 'TOTAL%', total_minutes DESC

-- K4g before vs after per loss item (main comparison, without long days and partial day)
-- same after line speed, same margins and same production days per year for both periods
-- change = after - before (negative = smaller loss after LSS)
-- production days per period without long days (before 49, after 42)

CREATE OR REPLACE VIEW k4_comparison AS
with production_days as (
SELECT period, COUNT(*) as days
FROM oee
WHERE NOT long_day AND NOT partial_day
GROUP BY period
),
-- after line speed, good bricks per run minute (one row)
line_speed as (
SELECT SUM(good_qty) / SUM(good_run_sec + slow_run_sec) * 60 as realistic_speed
FROM oee
WHERE period = 'after' AND NOT partial_day
),
-- OEE stops in both periods without long days and partial day
oee_stops as (
SELECT period, stop_location, stop_group, stop, duration_min
FROM downtime
WHERE stop_type <> 'Planned - Not included in OEE'
AND date NOT IN (SELECT date FROM oee WHERE long_day OR partial_day)
),
-- loss items per period
rack_starvation as (
SELECT period, 'rack starvation (all machines)' as loss_item, SUM(duration_min) as total_minutes
FROM oee_stops
WHERE stop IN ('RACK STARVATION', 'RACKS')
GROUP BY period
),
material_changeover as (
SELECT period, 'material changeover (extruder press)' as loss_item, SUM(duration_min) as total_minutes
FROM oee_stops
WHERE stop_location = 'EXTRUDER PRESS' AND stop = 'MATERIAL CHANGEOVER'
GROUP BY period
),
manual_handling as (
SELECT period, 'manual brick handling (hacking station)' as loss_item, SUM(duration_min) as total_minutes
FROM oee_stops
WHERE stop_location = 'HACKING STATION' AND stop = 'MANUAL BRICK HANDLING'
GROUP BY period
),
failures as (
SELECT period, 'failures (' || LOWER(stop_location) || ')' as loss_item, SUM(duration_min) as total_minutes
FROM oee_stops
WHERE stop_group = 'FAILURE'
AND stop_location IN ('DRYER', 'HACKING STATION', 'HYDRAULIC ELEVATOR (UNLOADING)', 'KILN CAR TRANSPORTER (EXIT)')
GROUP BY period, stop_location
),
loss_items as (
SELECT period, loss_item, total_minutes FROM rack_starvation
UNION ALL
SELECT period, loss_item, total_minutes FROM material_changeover
UNION ALL
SELECT period, loss_item, total_minutes FROM manual_handling
UNION ALL
SELECT period, loss_item, total_minutes FROM failures
),
-- same yearly estimate and margins as K4e
after_days as (SELECT COUNT(*) as a_production_days, MAX(date) - MIN(date) + 1 as a_calendar_days
FROM oee
WHERE period = 'after'
),
before_days as (SELECT COUNT(*) as b_production_days, MAX(date) - MIN(date) + 1 as b_calendar_days
FROM oee
WHERE period = 'before'
),
assumptions as (
SELECT ROUND((b_production_days + a_production_days) / (a_calendar_days + b_calendar_days) * 365, 0) as production_days_per_year,
0.05 as margin_low,
0.08 as margin_mid,
0.12 as margin_high
FROM after_days
CROSS JOIN before_days
),
-- minutes per day, bricks per year and EUR per year (mid margin) per period
per_period as (
SELECT l.period, l.loss_item,
l.total_minutes / d.days as min_per_day,
l.total_minutes / d.days * s.realistic_speed * a.production_days_per_year as bricks_per_year,
l.total_minutes / d.days * s.realistic_speed * a.production_days_per_year * a.margin_mid as eur_per_year_mid
FROM loss_items l
JOIN production_days d ON d.period = l.period
CROSS JOIN line_speed s
CROSS JOIN assumptions a
),
-- before and after side by side (0 when a loss item did not occur in a period)
comparison as (
SELECT loss_item,
ROUND(COALESCE(SUM(min_per_day) FILTER (WHERE period = 'before'), 0), 2) as min_per_day_before,
ROUND(COALESCE(SUM(min_per_day) FILTER (WHERE period = 'after'), 0), 2) as min_per_day_after,
ROUND(COALESCE(SUM(min_per_day) FILTER (WHERE period = 'after'), 0) - COALESCE(SUM(min_per_day) FILTER (WHERE period = 'before'), 0), 2) as min_per_day_change,
ROUND(COALESCE(SUM(bricks_per_year) FILTER (WHERE period = 'before'), 0)) as bricks_per_year_before,
ROUND(COALESCE(SUM(bricks_per_year) FILTER (WHERE period = 'after'), 0)) as bricks_per_year_after,
ROUND(COALESCE(SUM(eur_per_year_mid) FILTER (WHERE period = 'before'), 0)) as eur_per_year_mid_before,
ROUND(COALESCE(SUM(eur_per_year_mid) FILTER (WHERE period = 'after'), 0)) as eur_per_year_mid_after,
ROUND(COALESCE(SUM(eur_per_year_mid) FILTER (WHERE period = 'after'), 0) - COALESCE(SUM(eur_per_year_mid) FILTER (WHERE period = 'before'), 0)) as eur_per_year_mid_change
FROM per_period
GROUP BY loss_item
)
SELECT * FROM (
SELECT * FROM comparison
UNION ALL
SELECT 'TOTAL (critical loss items)', SUM(min_per_day_before), SUM(min_per_day_after), SUM(min_per_day_change),
SUM(bricks_per_year_before), SUM(bricks_per_year_after), SUM(eur_per_year_mid_before), SUM(eur_per_year_mid_after), SUM(eur_per_year_mid_change)
FROM comparison
) AS final
-- TOTAL row last, loss items from biggest after loss down
ORDER BY loss_item LIKE 'TOTAL%', min_per_day_after DESC


-- K4 FINDINGS (after LSS, 42 production days, partial day removed)
-- Line speed: realistic 97.2 good bricks/min, ideal 107.2 bricks/min.
-- The 7 loss items = 98.6 min/day = ~72 % of all line OEE downtime (137.6 min/day after).
-- Biggest losses are not failures: material changeovers (27.3 min/day, ~2 655 bricks/day)
--   and rack starvation (23.9 min/day, ~2 324 bricks/day).
-- All 7 items: ~9 590 bricks/day realistic, ~10 570 bricks/day upper bound.
-- Yearly: 252 production days/year (share of production days in the data x 365)
--   -> ~2.4 million lost bricks/year (realistic speed).
-- Euros (margin per brick is an assumption, not in the data):
--   0.05 EUR -> ~121 000, 0.08 EUR -> ~193 000, 0.12 EUR -> ~290 000 EUR/year.
-- Before vs after (K4f, K4g; same speed, margin and days/year, without long days):
--   7 loss items 83.3 -> 98.6 min/day (+15.3), mid margin ~163 000 -> ~193 000 EUR/year (+30 000).
--   Improved: manual brick handling -15.6 min/day (-30 500 EUR), dryer failures -4.1 (-8 000 EUR).
--   Worse: rack starvation +19.3 min/day (+37 800 EUR), material changeovers +10.2 (+20 100 EUR),
--   kiln car transporter failures new +7.0 (+13 600 EUR).
--   -> LSS fixed manual handling, but rack shortage and longer changeovers ate the gain.
-- NOTE: the 7 items were chosen because they are large after LSS, so their total
--   is not the net LSS effect. Total line OEE downtime fell 145.5 -> 137.6 min/day (K2).
--   -> LSS fixed manual handling, cutter and several smaller losses, but rack shortage,
--   longer changeovers and new kiln car failures now dominate.

--5. How much production and money could be recovered if the critical machines downtime were realistically reduced, and what is the maximum investment the plant could justify to achieve it?

-- K5 how much can be recovered and how much the plant can invest (after LSS, from k4_losses)
-- reduction = how much of today's loss is removed, euros with mid margin, investment = 5 years at 8 %
CREATE OR REPLACE VIEW q5_recovery AS
with losses as (SELECT loss_item, min_per_day, lost_bricks_per_year, lost_eur_per_year_mid FROM k4_losses
WHERE loss_item NOT LIKE 'TOTAL%'
),
-- reduction targets (conservative; mid is a level already reached in the data where possible,
-- except rack starvation, where the before level is used only as the high scenario):
-- low = partial progress towards mid, conservative assumption
-- material changeover: mid = back to before level (27.31 -> 17.07 min/day), high = typical first SMED result
-- rack starvation: high = back to before level (23.90 -> 4.61 min/day), before level may be partly a logging change
-- dryer failures: mid = repeat its own LSS improvement (~-30 %), high = cutter benchmark (~-50 %)
-- hacking station failures: no change after LSS, only 13 failures -> small targets, shorten the few long repairs (MTTR)
-- kiln car failures: new after LSS (0 before), only 5 failures -> uncertain
targets as (SELECT loss_item, reduction_low, reduction_mid, reduction_high FROM (VALUES
('material changeover (extruder press)', 0.25, 0.375, 0.50),
('rack starvation (all machines)', 0.30, 0.50, 0.80),
('failures (dryer)', 0.15, 0.30, 0.50),
('failures (hacking station)', 0.15, 0.25, 0.40),
('failures (kiln car transporter (exit))', 0.25, 0.50, 0.75)
) AS t(loss_item, reduction_low, reduction_mid, reduction_high)
),
finance as (SELECT 0.08 as rate, 5 as years, (1 - POWER(1 + rate, -years)) / rate as pvifa
),
result_table as (SELECT l.loss_item, ROUND(l.min_per_day, 2) as min_per_day, ROUND(l.lost_eur_per_year_mid) as lost_eur_per_year_mid,
ROUND(l.min_per_day * t.reduction_low, 2) as recovered_min_per_day_low,
ROUND(l.min_per_day * t.reduction_mid, 2) as recovered_min_per_day_mid,
ROUND(l.min_per_day * t.reduction_high, 2) as recovered_min_per_day_high,
ROUND(l.lost_bricks_per_year * t.reduction_mid) as recovered_bricks_per_year_mid,
ROUND(l.lost_eur_per_year_mid * t.reduction_low) as recovered_eur_per_year_low,
ROUND(l.lost_eur_per_year_mid * t.reduction_mid) as recovered_eur_per_year_mid,
ROUND(l.lost_eur_per_year_mid * t.reduction_high) as recovered_eur_per_year_high,
ROUND(l.lost_eur_per_year_mid * t.reduction_mid * f.pvifa) as max_investment_mid
FROM losses l
JOIN targets t ON t.loss_item = l.loss_item
CROSS JOIN finance f
)
SELECT * FROM (SELECT * FROM result_table
UNION ALL
SELECT 'TOTAL (5 target loss items)', ROUND(SUM(min_per_day), 2), SUM(lost_eur_per_year_mid), ROUND(SUM(recovered_min_per_day_low), 2), ROUND(SUM(recovered_min_per_day_mid), 2),
ROUND(SUM(recovered_min_per_day_high), 2), SUM(recovered_bricks_per_year_mid), SUM(recovered_eur_per_year_low), SUM(recovered_eur_per_year_mid),
SUM(recovered_eur_per_year_high), SUM(max_investment_mid) FROM result_table
) AS final
ORDER BY loss_item LIKE 'TOTAL%', recovered_eur_per_year_mid DESC




SELECT * FROM k4_losses


-- EXPORT for Power BI: result tables to data/processed as CSV
-- run the whole script first (creates the views), then run these COPY lines again after every change
-- change the path to your own project folder if needed

-- daily OEE, both periods (flags long_day and partial_day for filtering in Power BI)
COPY (SELECT period, date, oee, availability, performance, quality, good_run_sec, slow_run_sec, planned_time_sec,
ideal_qty, total_qty, good_qty, planned_stop_sec, unplanned_stop_sec, long_day, partial_day FROM oee)
TO 'C:/SQLprojects/oee project/data/processed/q1_daily_oee.csv' (HEADER);

-- all stop events, both periods
COPY (SELECT period, date, product_code, stop_group, stop, stop_comparable, stop_type, stop_location, stop_start, stop_end, duration_min FROM downtime)
TO 'C:/SQLprojects/oee project/data/processed/stop_events.csv' (HEADER);

COPY (SELECT * FROM q2_pareto) TO 'C:/SQLprojects/oee project/data/processed/q2_pareto.csv' (HEADER);
COPY (SELECT * FROM q2_per_day) TO 'C:/SQLprojects/oee project/data/processed/q2_per_day.csv' (HEADER);
COPY (SELECT * FROM q3a_failures) TO 'C:/SQLprojects/oee project/data/processed/q3a_failures.csv' (HEADER);
COPY (SELECT * FROM q3b_materials) TO 'C:/SQLprojects/oee project/data/processed/q3b_materials.csv' (HEADER);
COPY (SELECT * FROM q3c_setups) TO 'C:/SQLprojects/oee project/data/processed/q3c_setups.csv' (HEADER);
COPY (SELECT * FROM k4_losses) TO 'C:/SQLprojects/oee project/data/processed/q4_losses.csv' (HEADER);
COPY (SELECT * FROM k4_comparison) TO 'C:/SQLprojects/oee project/data/processed/q4_comparison.csv' (HEADER);
COPY (SELECT * FROM q5_recovery) TO 'C:/SQLprojects/oee project/data/processed/q5_recovery.csv' (HEADER);
