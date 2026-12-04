-- Heavy clay brick line: OEE and downtime before and after LSS (DuckDB)
-- Run from the repo root, the paths are relative to it

-- OEE data before LSS
CREATE OR REPLACE VIEW raw_oee_before AS
SELECT * FROM read_csv('data/raw/OEEdataset.csv', header = true);

SELECT * FROM raw_oee_before LIMIT 10;

-- OEE data after LSS
CREATE OR REPLACE VIEW raw_oee_after AS
SELECT * FROM read_csv('data/raw/OEEdataset_afterLSS.csv', header = true);

SELECT * FROM raw_oee_after LIMIT 10;

-- stop events before LSS
CREATE OR REPLACE VIEW raw_dt_before AS
SELECT * FROM read_csv('data/raw/DowntimeDataset.csv', header = true);

SELECT * FROM raw_dt_before LIMIT 10;

-- stop events after LSS
CREATE OR REPLACE VIEW raw_dt_after AS
SELECT * FROM read_csv('data/raw/DowntimeDataset_afterLSS.csv', header = true);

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

-- production days per period without the 13 long days and the partial day (before 49, after 42)
CREATE OR REPLACE VIEW production_days AS
SELECT period, COUNT(*) AS days
FROM oee
WHERE NOT long_day AND NOT partial_day
GROUP BY period;

-- stops that count in OEE, without the 13 long days and the partial day
CREATE OR REPLACE VIEW oee_stops AS
SELECT *
FROM downtime
WHERE stop_type <> 'Planned - Not included in OEE'
  AND date NOT IN (SELECT date FROM oee WHERE long_day OR partial_day);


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

-- OEE = A x P x Q: only 2025-10-22 is off (one day), so the oee column is used for the daily stats in Q1
-- period totals are calculated from the sums, not as an average of daily OEE (see the long day check below)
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


-- MAIN QUESTION: Which machines should the plant target with its next maintenance and improvement actions,
-- and with what approach, to reduce lost production the most?


-- Q1: How did OEE change after the Lean Six Sigma (LSS) implementation, is the change statistically significant,
-- and which component is the largest remaining loss?
-- partial_day (2026-04-03, incomplete last day) is removed from every Q1 calculation

-- Q1a: descriptive stats (main: without the 13 long days)
SELECT
    period,
    AVG(oee)             AS avg_oee,
    STDDEV(oee)          AS stddev_oee,
    MEDIAN(oee)          AS median_oee,
    AVG(availability)    AS avg_a,
    STDDEV(availability) AS stddev_a,
    MEDIAN(availability) AS median_a,
    AVG(performance)     AS avg_p,
    STDDEV(performance)  AS stddev_p,
    MEDIAN(performance)  AS median_p,
    AVG(quality)         AS avg_q,
    STDDEV(quality)      AS stddev_q,
    MEDIAN(quality)      AS median_q,
    COUNT(*)             AS days
FROM oee
WHERE NOT long_day AND NOT partial_day
GROUP BY period;

-- days when the line ran above ideal speed (performance > 1.00)
SELECT period, date, performance
FROM oee
WHERE performance > 1.00 AND NOT partial_day
ORDER BY period DESC, date;

-- same stats with performance capped at 1.00 (without the 13 long days)
WITH capped AS (
    SELECT
        period,
        availability,
        LEAST(performance, 1.00)                          AS performance,
        quality,
        availability * LEAST(performance, 1.00) * quality AS oee
    FROM oee
    WHERE NOT long_day AND NOT partial_day
)
SELECT
    period,
    AVG(oee)             AS avg_oee,
    STDDEV(oee)          AS stddev_oee,
    MEDIAN(oee)          AS median_oee,
    AVG(availability)    AS avg_a,
    STDDEV(availability) AS stddev_a,
    MEDIAN(availability) AS median_a,
    AVG(performance)     AS avg_p,
    STDDEV(performance)  AS stddev_p,
    MEDIAN(performance)  AS median_p,
    AVG(quality)         AS avg_q,
    STDDEV(quality)      AS stddev_q,
    MEDIAN(quality)      AS median_q,
    COUNT(*)             AS days
FROM capped
GROUP BY period;

-- Q1b: Welch t-test, did average OEE change after LSS? (main: without the 13 long days)
-- DuckDB has no t-distribution, p-value from t_stat and df in Excel: =T.DIST.2T(ABS(t_stat), df)
-- result: change -1.4 points, t = -0.64, df = 86, p = 0.52 -> no significant change
WITH stats AS (
    SELECT period, AVG(oee) AS avg_oee, VAR_SAMP(oee) AS variance, COUNT(*) AS days
    FROM oee
    WHERE NOT long_day AND NOT partial_day
    GROUP BY period
)
SELECT
    a.avg_oee - b.avg_oee AS oee_change,
    (a.avg_oee - b.avg_oee) / SQRT(a.variance / a.days + b.variance / b.days) AS t_stat,
    POWER(a.variance / a.days + b.variance / b.days, 2)
        / (POWER(a.variance / a.days, 2) / (a.days - 1) + POWER(b.variance / b.days, 2) / (b.days - 1)) AS df
FROM stats a
JOIN stats b ON a.period = 'after' AND b.period = 'before';

-- same Welch t-test with all days (sensitivity check, includes the 13 long days)
-- result: change +5.2 points, t = 2.06, df = 94, p = 0.04
WITH stats AS (
    SELECT period, AVG(oee) AS avg_oee, VAR_SAMP(oee) AS variance, COUNT(*) AS days
    FROM oee
    WHERE NOT partial_day
    GROUP BY period
)
SELECT
    a.avg_oee - b.avg_oee AS oee_change,
    (a.avg_oee - b.avg_oee) / SQRT(a.variance / a.days + b.variance / b.days) AS t_stat,
    POWER(a.variance / a.days + b.variance / b.days, 2)
        / (POWER(a.variance / a.days, 2) / (a.days - 1) + POWER(b.variance / b.days, 2) / (b.days - 1)) AS df
FROM stats a
JOIN stats b ON a.period = 'after' AND b.period = 'before';

-- Q1c: gap to 100 % for each OEE component after LSS
SELECT
    1 - AVG(availability) AS availability_loss,
    1 - AVG(performance)  AS performance_loss,
    1 - AVG(quality)      AS quality_loss
FROM oee
WHERE period = 'after' AND NOT long_day AND NOT partial_day;

-- same with performance capped at 1.00
SELECT
    1 - AVG(availability)             AS availability_loss,
    1 - AVG(LEAST(performance, 1.00)) AS performance_loss,
    1 - AVG(quality)                  AS quality_loss
FROM oee
WHERE period = 'after' AND NOT long_day AND NOT partial_day;


-- Q2: Which machines cause the most downtime, and did their ranking change after LSS?
-- the 13 long days and partial_day (2026-04-03) are removed from every Q2 query (oee_stops view)

-- number of removed 'Planned - Not included in OEE' stops
SELECT COUNT(*) AS removed_stops
FROM downtime
WHERE stop_type = 'Planned - Not included in OEE'
  AND date NOT IN (SELECT date FROM oee WHERE long_day OR partial_day);

-- Q2a: Pareto, which machines cause 80 % of OEE stop minutes
-- machines are in the 80 % group until cumulative_pct passes 80
CREATE OR REPLACE VIEW q2_pareto AS
WITH minutes_per_machine AS (
    SELECT period, stop_location, SUM(duration_min) AS stop_minutes, COUNT(*) AS stop_count
    FROM oee_stops
    GROUP BY period, stop_location
),
pareto AS (
    SELECT
        period,
        stop_location,
        stop_minutes,
        stop_count,
        100.0 * stop_minutes / SUM(stop_minutes) OVER (PARTITION BY period) AS share_pct,
        100.0 * SUM(stop_minutes) OVER (PARTITION BY period ORDER BY stop_minutes DESC, stop_location
                                        ROWS UNBOUNDED PRECEDING)
              / SUM(stop_minutes) OVER (PARTITION BY period) AS cumulative_pct
    FROM minutes_per_machine
)
SELECT
    period,
    stop_location,
    ROUND(stop_minutes)      AS stop_minutes,
    stop_count,
    ROUND(share_pct, 1)      AS share_pct,
    ROUND(cumulative_pct, 1) AS cumulative_pct
FROM pareto
ORDER BY period DESC, stop_minutes DESC;

SELECT * FROM q2_pareto;

-- Q2b: stop minutes and stops per production day, so periods of different length can be compared
CREATE OR REPLACE VIEW q2_per_day AS
WITH minutes_per_machine AS (
    SELECT period, stop_location, SUM(duration_min) AS stop_minutes, COUNT(*) AS stop_count
    FROM oee_stops
    GROUP BY period, stop_location
)
SELECT
    m.period,
    m.stop_location,
    ROUND(m.stop_minutes / d.days, 1) AS stop_minutes_per_day,
    ROUND(m.stop_count / d.days, 2)   AS stops_per_day
FROM minutes_per_machine m
JOIN production_days d ON m.period = d.period
ORDER BY m.period DESC, stop_minutes_per_day DESC, m.stop_location;

SELECT * FROM q2_per_day;

-- Q2c: Pareto of failure minutes per machine (stop_group FAILURE only)
WITH minutes_per_machine AS (
    SELECT period, stop_location, SUM(duration_min) AS stop_minutes, COUNT(*) AS stop_count
    FROM downtime
    WHERE stop_group = 'FAILURE'
      AND date NOT IN (SELECT date FROM oee WHERE long_day OR partial_day)
    GROUP BY period, stop_location
),
pareto AS (
    SELECT
        period,
        stop_location,
        stop_minutes,
        stop_count,
        100.0 * stop_minutes / SUM(stop_minutes) OVER (PARTITION BY period) AS share_pct,
        100.0 * SUM(stop_minutes) OVER (PARTITION BY period ORDER BY stop_minutes DESC, stop_location
                                        ROWS UNBOUNDED PRECEDING)
              / SUM(stop_minutes) OVER (PARTITION BY period) AS cumulative_pct
    FROM minutes_per_machine
)
SELECT
    period,
    stop_location,
    ROUND(stop_minutes)      AS stop_minutes,
    stop_count,
    ROUND(share_pct, 1)      AS share_pct,
    ROUND(cumulative_pct, 1) AS cumulative_pct
FROM pareto
ORDER BY period DESC, stop_minutes DESC;


-- Q3: Is the downtime of the critical machines driven by frequent failures, long repairs, or planned stops,
-- and what are the underlying causes?

-- setup and material stops per machine and period (without long days and partial day)
SELECT stop_group, stop_location, period, COUNT(*) AS stop_count, SUM(duration_min) AS stop_minutes
FROM downtime
WHERE stop_group IN ('SETUPS-CHANGEOVERS', 'MATERIALS')
  AND date NOT IN (SELECT date FROM oee WHERE long_day OR partial_day)
GROUP BY stop_group, stop_location, period
ORDER BY stop_group DESC, period DESC, stop_count DESC;

-- Q3a: failure analysis, MTBF, MTTR, p50 and p90 per machine
-- MTBF = run minutes in the period / number of failures, MTTR = failure minutes / number of failures
CREATE OR REPLACE VIEW q3a_failures AS
WITH failures AS (
    SELECT
        period,
        stop_location,
        SUM(duration_min)                AS total_stop_time,
        COUNT(*)                         AS number_of_stops,
        QUANTILE_CONT(duration_min, 0.5) AS p50,
        QUANTILE_CONT(duration_min, 0.9) AS p90
    FROM downtime
    WHERE stop_group = 'FAILURE'
      AND stop_location IN ('HACKING STATION', 'DRYER', 'HYDRAULIC ELEVATOR (UNLOADING)',
                            'KILN CAR TRANSPORTER (EXIT)', 'CUTTER')
      AND date NOT IN (SELECT date FROM oee WHERE long_day OR partial_day)
    GROUP BY period, stop_location
),
running_time AS (
    SELECT period, SUM(good_run_sec + slow_run_sec) AS total_running_time
    FROM oee
    WHERE NOT long_day AND NOT partial_day
    GROUP BY period
)
SELECT
    f.period,
    f.stop_location,
    f.number_of_stops,
    ROUND((r.total_running_time / 60) / f.number_of_stops, 2) AS MTBF,
    ROUND(f.total_stop_time / f.number_of_stops, 2)          AS MTTR,
    ROUND(f.p50, 2)                                           AS p50,
    ROUND(f.p90, 2)                                           AS p90
FROM failures f
JOIN running_time r ON r.period = f.period
ORDER BY f.period DESC, f.stop_location;

SELECT * FROM q3a_failures;

-- Q3b: unplanned material stops for hacking station, extruder press and dryer, by period
CREATE OR REPLACE VIEW q3b_materials AS
WITH material_stops AS (
    SELECT
        period,
        stop_location,
        stop,
        SUM(duration_min)                AS total_minutes,
        COUNT(*)                         AS number_of_stops,
        QUANTILE_CONT(duration_min, 0.5) AS p50,
        QUANTILE_CONT(duration_min, 0.9) AS p90
    FROM downtime
    WHERE stop_group = 'MATERIALS'
      AND stop_type = 'Unplanned'
      AND stop_location IN ('HACKING STATION', 'EXTRUDER PRESS', 'DRYER')
      AND date NOT IN (SELECT date FROM oee WHERE long_day OR partial_day)
    GROUP BY period, stop_location, stop
)
SELECT
    m.period,
    m.stop_location,
    m.stop,
    m.total_minutes,
    m.number_of_stops,
    ROUND(m.total_minutes / d.days, 2)            AS min_per_day,
    ROUND(m.total_minutes / m.number_of_stops, 2) AS avg_duration,
    ROUND(m.p50, 2)                               AS p50,
    ROUND(m.p90, 2)                               AS p90
FROM material_stops m
JOIN production_days d ON d.period = m.period
ORDER BY m.period DESC, min_per_day DESC;

SELECT * FROM q3b_materials;

-- Q3c: setups and changeovers on the extruder press, by period
CREATE OR REPLACE VIEW q3c_setups AS
WITH setups AS (
    SELECT
        period,
        stop_location,
        stop_type,
        stop,
        SUM(duration_min)                AS total_minutes,
        COUNT(*)                         AS number_of_stops,
        QUANTILE_CONT(duration_min, 0.5) AS p50,
        QUANTILE_CONT(duration_min, 0.9) AS p90
    FROM oee_stops
    WHERE stop_group = 'SETUPS-CHANGEOVERS'
      AND stop_location = 'EXTRUDER PRESS'
    GROUP BY period, stop_location, stop_type, stop
)
SELECT
    s.period,
    s.stop_location,
    s.stop_type,
    s.stop,
    s.number_of_stops,
    ROUND(s.total_minutes, 2)                     AS total_minutes,
    ROUND(s.total_minutes / d.days, 2)            AS min_per_day,
    ROUND(s.total_minutes / s.number_of_stops, 2) AS avg_duration,
    ROUND(s.p50, 2)                               AS p50,
    ROUND(s.p90, 2)                               AS p90
FROM setups s
JOIN production_days d ON d.period = s.period
ORDER BY s.period DESC, min_per_day DESC;

SELECT * FROM q3c_setups;


-- Q4: How much lost production (bricks and euros) does the downtime of the critical machines cause?
-- uses the after period (current state), partial day removed. After = 42 production days

-- line speed after LSS, bricks per run minute
-- realistic_speed = good bricks actually made per run minute (used for lost production)
-- ideal_speed = bricks per run minute at the ideal rate
SELECT
    SUM(good_qty)  / SUM(good_run_sec + slow_run_sec) * 60 AS realistic_speed,
    SUM(ideal_qty) / SUM(good_run_sec + slow_run_sec) * 60 AS ideal_speed
FROM oee
WHERE period = 'after' AND NOT partial_day;

-- loss items after LSS, minutes per production day (these are summed up in q4_losses)
-- rack starvation on all machines, material changeover on the extruder press,
-- manual brick handling on the hacking station, failures on four critical machines
SELECT
    CASE WHEN stop IN ('RACK STARVATION', 'RACKS')                                   THEN 'rack starvation'
         WHEN stop_location = 'EXTRUDER PRESS' AND stop = 'MATERIAL CHANGEOVER'      THEN 'material changeover'
         WHEN stop_location = 'HACKING STATION' AND stop = 'MANUAL BRICK HANDLING'   THEN 'manual brick handling'
         ELSE 'failure'
    END AS loss_type,
    stop_location,
    SUM(duration_min)                                                      AS total_minutes,
    ROUND(SUM(duration_min) / (SELECT days FROM production_days WHERE period = 'after'), 2) AS min_per_day
FROM oee_stops
WHERE period = 'after'
  AND (stop IN ('RACK STARVATION', 'RACKS')
       OR (stop_location = 'EXTRUDER PRESS' AND stop = 'MATERIAL CHANGEOVER')
       OR (stop_location = 'HACKING STATION' AND stop = 'MANUAL BRICK HANDLING')
       OR (stop_group = 'FAILURE' AND stop_location IN ('DRYER', 'HACKING STATION',
                                                        'HYDRAULIC ELEVATOR (UNLOADING)', 'KILN CAR TRANSPORTER (EXIT)')))
GROUP BY ALL
ORDER BY loss_type, total_minutes DESC;

-- loss items in both periods, one row per period and loss item (used by q4_losses and q4_comparison)
CREATE OR REPLACE VIEW loss_items AS
SELECT period, 'rack starvation (all machines)' AS loss_item, SUM(duration_min) AS total_minutes
FROM oee_stops
WHERE stop IN ('RACK STARVATION', 'RACKS')
GROUP BY period
UNION ALL
SELECT period, 'material changeover (extruder press)', SUM(duration_min)
FROM oee_stops
WHERE stop_location = 'EXTRUDER PRESS' AND stop = 'MATERIAL CHANGEOVER'
GROUP BY period
UNION ALL
SELECT period, 'manual brick handling (hacking station)', SUM(duration_min)
FROM oee_stops
WHERE stop_location = 'HACKING STATION' AND stop = 'MANUAL BRICK HANDLING'
GROUP BY period
UNION ALL
-- kiln car transporter had no failures before LSS
SELECT period, 'failures (' || LOWER(stop_location) || ')', SUM(duration_min)
FROM oee_stops
WHERE stop_group = 'FAILURE'
  AND stop_location IN ('DRYER', 'HACKING STATION', 'HYDRAULIC ELEVATOR (UNLOADING)', 'KILN CAR TRANSPORTER (EXIT)')
GROUP BY period, stop_location;

-- assumptions in one row:
-- line speed = after LSS speed for both periods, so differences come only from the stop minutes
-- production days per year = production days / calendar days in the data x 365
-- margin per brick in EUR (low / mid / high) is an assumption
CREATE OR REPLACE VIEW assumptions AS
WITH line_speed AS (
    SELECT
        SUM(good_qty)  / SUM(good_run_sec + slow_run_sec) * 60 AS realistic_speed,
        SUM(ideal_qty) / SUM(good_run_sec + slow_run_sec) * 60 AS ideal_speed
    FROM oee
    WHERE period = 'after' AND NOT partial_day
),
calendar AS (
    SELECT COUNT(*) AS production_days, MAX(date) - MIN(date) + 1 AS calendar_days
    FROM oee
    GROUP BY period
)
SELECT
    s.realistic_speed,
    s.ideal_speed,
    ROUND((SELECT SUM(production_days) / SUM(calendar_days) FROM calendar) * 365, 0) AS production_days_per_year,
    0.05 AS margin_low,
    0.08 AS margin_mid,
    0.12 AS margin_high
FROM line_speed s;

-- Q4a: lost bricks and euros per loss item after LSS
-- lost bricks per day = stop minutes per day x line speed (serial line: when one machine stops, the line stops)
-- realistic = good bricks actually made per run minute, upper bound = ideal speed
CREATE OR REPLACE VIEW q4_losses AS
WITH results AS (
    SELECT
        l.loss_item,
        l.total_minutes,
        ROUND(l.total_minutes / d.days, 2) AS min_per_day,
        ROUND(l.total_minutes / d.days * a.realistic_speed) AS lost_bricks_per_day_realistic,
        ROUND(l.total_minutes / d.days * a.ideal_speed)     AS lost_bricks_per_day_upper,
        ROUND(l.total_minutes / d.days * a.realistic_speed * a.production_days_per_year) AS lost_bricks_per_year,
        ROUND(l.total_minutes / d.days * a.realistic_speed * a.production_days_per_year * a.margin_low)  AS lost_eur_per_year_low,
        ROUND(l.total_minutes / d.days * a.realistic_speed * a.production_days_per_year * a.margin_mid)  AS lost_eur_per_year_mid,
        ROUND(l.total_minutes / d.days * a.realistic_speed * a.production_days_per_year * a.margin_high) AS lost_eur_per_year_high
    FROM loss_items l
    JOIN production_days d ON d.period = l.period
    CROSS JOIN assumptions a
    WHERE l.period = 'after'
)
SELECT * FROM (
    SELECT * FROM results
    UNION ALL
    SELECT 'TOTAL (critical loss items)', SUM(total_minutes), ROUND(SUM(min_per_day), 2),
           SUM(lost_bricks_per_day_realistic), SUM(lost_bricks_per_day_upper), SUM(lost_bricks_per_year),
           SUM(lost_eur_per_year_low), SUM(lost_eur_per_year_mid), SUM(lost_eur_per_year_high)
    FROM results
)
-- TOTAL row last, loss items from biggest down
ORDER BY loss_item LIKE 'TOTAL%', total_minutes DESC;

SELECT * FROM q4_losses;

-- Q4b: before vs after per loss item (same line speed, margins and production days per year)
-- change = after - before (negative = smaller loss after LSS)
CREATE OR REPLACE VIEW q4_comparison AS
WITH per_period AS (
    SELECT
        l.period,
        l.loss_item,
        l.total_minutes / d.days                                                         AS min_per_day,
        l.total_minutes / d.days * a.realistic_speed * a.production_days_per_year        AS bricks_per_year,
        l.total_minutes / d.days * a.realistic_speed * a.production_days_per_year * a.margin_mid AS eur_per_year_mid
    FROM loss_items l
    JOIN production_days d ON d.period = l.period
    CROSS JOIN assumptions a
),
-- before and after side by side (0 when a loss item did not occur in a period)
comparison AS (
    SELECT
        loss_item,
        ROUND(COALESCE(SUM(min_per_day) FILTER (WHERE period = 'before'), 0), 2) AS min_per_day_before,
        ROUND(COALESCE(SUM(min_per_day) FILTER (WHERE period = 'after'), 0), 2)  AS min_per_day_after,
        ROUND(COALESCE(SUM(min_per_day) FILTER (WHERE period = 'after'), 0)
            - COALESCE(SUM(min_per_day) FILTER (WHERE period = 'before'), 0), 2) AS min_per_day_change,
        ROUND(COALESCE(SUM(bricks_per_year) FILTER (WHERE period = 'before'), 0)) AS bricks_per_year_before,
        ROUND(COALESCE(SUM(bricks_per_year) FILTER (WHERE period = 'after'), 0))  AS bricks_per_year_after,
        ROUND(COALESCE(SUM(eur_per_year_mid) FILTER (WHERE period = 'before'), 0)) AS eur_per_year_mid_before,
        ROUND(COALESCE(SUM(eur_per_year_mid) FILTER (WHERE period = 'after'), 0))  AS eur_per_year_mid_after,
        ROUND(COALESCE(SUM(eur_per_year_mid) FILTER (WHERE period = 'after'), 0)
            - COALESCE(SUM(eur_per_year_mid) FILTER (WHERE period = 'before'), 0)) AS eur_per_year_mid_change
    FROM per_period
    GROUP BY loss_item
)
SELECT * FROM (
    SELECT * FROM comparison
    UNION ALL
    SELECT 'TOTAL (critical loss items)', SUM(min_per_day_before), SUM(min_per_day_after), SUM(min_per_day_change),
           SUM(bricks_per_year_before), SUM(bricks_per_year_after),
           SUM(eur_per_year_mid_before), SUM(eur_per_year_mid_after), SUM(eur_per_year_mid_change)
    FROM comparison
)
-- TOTAL row last, loss items from biggest after loss down
ORDER BY loss_item LIKE 'TOTAL%', min_per_day_after DESC;

SELECT * FROM q4_comparison;


-- Q5: How much production and money could be recovered if the critical machines downtime were realistically reduced,
-- and what is the maximum investment the plant could justify to achieve it?
-- reduction = how much of today's loss is removed, euros with mid margin, investment = 5 years at 8 %

-- reduction targets (conservative; mid is a level already reached in the data where possible,
-- except rack starvation, where the before level is used only as the high scenario):
-- low = partial progress towards mid, conservative assumption
-- material changeover: mid = back to before level (27.31 -> 17.07 min/day), high = typical first SMED result
-- rack starvation: high = back to before level (23.90 -> 4.61 min/day), before level may be partly a logging change
-- dryer failures: mid = repeat its own LSS improvement (~-30 %), high = cutter benchmark (~-50 %)
-- hacking station failures: no change after LSS, only 13 failures -> small targets, shorten the few long repairs (MTTR)
-- kiln car failures: new after LSS (0 before), only 5 failures -> uncertain
CREATE OR REPLACE VIEW q5_recovery AS
WITH losses AS (
    SELECT loss_item, min_per_day, lost_bricks_per_year, lost_eur_per_year_mid
    FROM q4_losses
    WHERE loss_item NOT LIKE 'TOTAL%'
),
targets AS (
    SELECT * FROM (VALUES
        ('material changeover (extruder press)',   0.25, 0.375, 0.50),
        ('rack starvation (all machines)',         0.30, 0.50,  0.80),
        ('failures (dryer)',                       0.15, 0.30,  0.50),
        ('failures (hacking station)',             0.15, 0.25,  0.40),
        ('failures (kiln car transporter (exit))', 0.25, 0.50,  0.75)
    ) AS t(loss_item, reduction_low, reduction_mid, reduction_high)
),
-- present value factor of 1 EUR a year for 5 years at 8 %
finance AS (
    SELECT 0.08 AS rate, 5 AS years, (1 - POWER(1 + rate, -years)) / rate AS pvifa
),
results AS (
    SELECT
        l.loss_item,
        ROUND(l.min_per_day, 2)                             AS min_per_day,
        ROUND(l.lost_eur_per_year_mid)                      AS lost_eur_per_year_mid,
        ROUND(l.min_per_day * t.reduction_low, 2)           AS recovered_min_per_day_low,
        ROUND(l.min_per_day * t.reduction_mid, 2)           AS recovered_min_per_day_mid,
        ROUND(l.min_per_day * t.reduction_high, 2)          AS recovered_min_per_day_high,
        ROUND(l.lost_bricks_per_year * t.reduction_mid)     AS recovered_bricks_per_year_mid,
        ROUND(l.lost_eur_per_year_mid * t.reduction_low)    AS recovered_eur_per_year_low,
        ROUND(l.lost_eur_per_year_mid * t.reduction_mid)    AS recovered_eur_per_year_mid,
        ROUND(l.lost_eur_per_year_mid * t.reduction_high)   AS recovered_eur_per_year_high,
        ROUND(l.lost_eur_per_year_mid * t.reduction_mid * f.pvifa) AS max_investment_mid
    FROM losses l
    JOIN targets t ON t.loss_item = l.loss_item
    CROSS JOIN finance f
)
SELECT * FROM (
    SELECT * FROM results
    UNION ALL
    SELECT 'TOTAL (5 target loss items)', ROUND(SUM(min_per_day), 2), SUM(lost_eur_per_year_mid),
           ROUND(SUM(recovered_min_per_day_low), 2), ROUND(SUM(recovered_min_per_day_mid), 2),
           ROUND(SUM(recovered_min_per_day_high), 2), SUM(recovered_bricks_per_year_mid),
           SUM(recovered_eur_per_year_low), SUM(recovered_eur_per_year_mid), SUM(recovered_eur_per_year_high),
           SUM(max_investment_mid)
    FROM results
)
ORDER BY loss_item LIKE 'TOTAL%', recovered_eur_per_year_mid DESC;

SELECT * FROM q5_recovery;
