-- =====================================================================
-- performance.sql — reproducible before/after index experiment
-- Part 4: Workload, Performance & Indexes (Myroslava Lytvyn)
--
-- Run with psql (uses \echo and \ir), after schema.sql and load.sql:
--   psql -U student -d saas_project -f performance.sql
-- Docker example used for the evidence in evidence/performance/:
--   docker exec saas-final-db psql -U student -d saas_project \
--          -f /data/performance.sql > evidence/performance/performance_run.txt
--
-- The script:
--   0. removes ONLY the two experimental indexes (never PK/UNIQUE ones)
--   1. records environment, row counts and data distribution
--   2. runs baseline EXPLAIN (ANALYZE, BUFFERS) + repeated timings
--   3. creates the indexes from indexes.sql (the only change)
--   4. repeats the same queries with the same parameters
--   5. checks that query results are identical (two-way EXCEPT ALL)
--   6. measures index size and write (maintenance) overhead
--      (write tests run last; every write is rolled back)
-- Data and query texts are NOT changed between "before" and "after".
-- The database is left in the final configuration (indexes present).
-- =====================================================================

\pset pager off
\pset footer on

-- ---------------------------------------------------------------------
-- 0. Clean start: drop only the experimental (non-constraint) indexes
-- ---------------------------------------------------------------------
DROP INDEX IF EXISTS saas.idx_allocation_active_subscription;
DROP INDEX IF EXISTS saas.idx_allocation_date_subscription;

-- VACUUM sets the visibility map (needed for Index Only Scans) and
-- ANALYZE refreshes planner statistics, so both runs start from the
-- same, up-to-date state.
VACUUM ANALYZE;

-- ---------------------------------------------------------------------
-- Helper objects (session-only, in pg_temp; nothing is added to saas)
-- ---------------------------------------------------------------------

-- Registry of the measured queries: the text is written once and the
-- exact same text is used before and after the index change.
CREATE TEMP TABLE perf_query (name text PRIMARY KEY, sql text NOT NULL);

INSERT INTO perf_query VALUES
-- Q3 from queries.sql: cost of paid but unused seats (active subscriptions)
('Q3', $q$
SELECT s.subscription_id, o.name AS organization, p.plan, p.period,
       s.number_of_seats AS bought,
       COUNT(a.allocation_id) AS used,
       s.number_of_seats-COUNT(a.allocation_id) AS free_seats,
       (s.number_of_seats-COUNT(a.allocation_id))*
       CASE WHEN p.period='annually'
       THEN p.price_per_seat/12.0
       ELSE p.price_per_seat
       END AS cost_of_underusing_monthly
FROM saas.subscriptions AS s
JOIN saas.organizations AS o ON o.organization_id = s.organization_id
JOIN saas.plan_version AS p ON p.version_id = s.version_id
LEFT JOIN saas.seat_allocation AS a
ON a.subscription_id=s.subscription_id AND a.released_at IS NULL
WHERE s.status='active'
GROUP BY s.subscription_id, o.name, p.plan, p.period, p.price_per_seat
ORDER BY cost_of_underusing_monthly DESC
$q$),
-- Q5 from queries.sql: subscriptions approaching their rotation limit
-- (unique users in the last 30 days of the dataset; the reference date is
--  MAX(assigned_at), so the result does not depend on CURRENT_DATE)
('Q5', $q$
SELECT s.subscription_id, o.name AS organization, s.number_of_seats, s.rotation_limits,
       COUNT(DISTINCT a.member_id) AS unique_users_30d,
       ROUND(100.0*COUNT(DISTINCT a.member_id)/s.rotation_limits, 0) AS percentage_of_limit
FROM saas.subscriptions AS s
JOIN saas.organizations AS o ON o.organization_id = s.organization_id
JOIN saas.seat_allocation AS a ON a.subscription_id = s.subscription_id
WHERE s.status = 'active'
AND a.assigned_at >  (SELECT MAX(assigned_at) FROM saas.seat_allocation) - INTERVAL '30 days'
AND a.assigned_at <= (SELECT MAX(assigned_at) FROM saas.seat_allocation)
GROUP BY s.subscription_id, o.name, s.number_of_seats, s.rotation_limits
HAVING ROUND(100.0*COUNT(DISTINCT a.member_id)/s.rotation_limits, 0)>=50
ORDER BY percentage_of_limit DESC
$q$),
-- W1: the frequent OLTP capacity check performed before every seat
-- assignment (same pattern as the "bought / used / free" check in
-- scenarios.sql). Parameter: subscription_id = 1500 (45 active seats).
('W1_seat_check', $q$
SELECT COUNT(*) AS used_seats
FROM saas.seat_allocation
WHERE subscription_id = 1500
  AND released_at IS NULL
$q$);

-- Prints the full plan of a registered query.
CREATE FUNCTION pg_temp.show_plan(p_name text)
RETURNS SETOF text LANGUAGE plpgsql AS $f$
DECLARE r text;
BEGIN
    FOR r IN EXECUTE 'EXPLAIN (ANALYZE, BUFFERS) '
                     || (SELECT sql FROM perf_query WHERE name = p_name)
    LOOP
        RETURN NEXT r;
    END LOOP;
END $f$;

-- Repeated warm-cache measurement: p_warmup runs are discarded, then
-- p_runs runs are measured. TIMING OFF removes per-node clock overhead,
-- so the total Execution Time is closer to the real query time.
CREATE FUNCTION pg_temp.bench(p_name text, p_runs int DEFAULT 21, p_warmup int DEFAULT 3)
RETURNS TABLE (query text, runs int, median_exec_ms numeric, min_exec_ms numeric,
               max_exec_ms numeric, median_planning_ms numeric)
LANGUAGE plpgsql AS $f$
DECLARE
    v_sql text := (SELECT sql FROM perf_query WHERE name = p_name);
    v_plan json;
    v_exec numeric[] := '{}';
    v_plan_t numeric[] := '{}';
BEGIN
    FOR i IN 1 .. p_warmup + p_runs LOOP
        EXECUTE 'EXPLAIN (ANALYZE, TIMING OFF, FORMAT JSON) ' || v_sql INTO v_plan;
        IF i > p_warmup THEN
            v_exec   := v_exec   || (v_plan -> 0 ->> 'Execution Time')::numeric;
            v_plan_t := v_plan_t || (v_plan -> 0 ->> 'Planning Time')::numeric;
        END IF;
    END LOOP;
    RETURN QUERY
    SELECT p_name, p_runs,
           (SELECT round(percentile_cont(0.5) WITHIN GROUP (ORDER BY x)::numeric, 3) FROM unnest(v_exec) x),
           (SELECT round(min(x), 3) FROM unnest(v_exec) x),
           (SELECT round(max(x), 3) FROM unnest(v_exec) x),
           (SELECT round(percentile_cont(0.5) WITHIN GROUP (ORDER BY x)::numeric, 3) FROM unnest(v_plan_t) x);
END $f$;

-- Saves the full result of a registered query into a temp table.
CREATE FUNCTION pg_temp.save_result(p_name text, p_table text)
RETURNS bigint LANGUAGE plpgsql AS $f$
DECLARE n bigint;
BEGIN
    EXECUTE format('DROP TABLE IF EXISTS %I', p_table);
    EXECUTE format('CREATE TEMP TABLE %I AS %s', p_table,
                   (SELECT sql FROM perf_query WHERE name = p_name));
    EXECUTE format('SELECT count(*) FROM %I', p_table) INTO n;
    RETURN n;
END $f$;

-- Measures a data-changing statement p_runs times; every run is rolled
-- back (via an exception inside a sub-transaction), so data never changes.
CREATE FUNCTION pg_temp.bench_dml(p_label text, p_sql text, p_runs int DEFAULT 7)
RETURNS TABLE (operation text, runs int, rows_affected bigint, median_ms numeric, min_ms numeric, max_ms numeric)
LANGUAGE plpgsql AS $f$
DECLARE
    v_t0 timestamptz;
    v_ms numeric[] := '{}';
    v_rows bigint;
BEGIN
    FOR i IN 1 .. p_runs LOOP
        BEGIN
            v_t0 := clock_timestamp();
            EXECUTE p_sql;
            GET DIAGNOSTICS v_rows = ROW_COUNT;
            v_ms := v_ms || (extract(epoch FROM clock_timestamp() - v_t0) * 1000)::numeric;
            RAISE EXCEPTION 'rollback_measurement';
        EXCEPTION WHEN raise_exception THEN
            NULL;  -- changes of this run are rolled back
        END;
    END LOOP;
    RETURN QUERY
    SELECT p_label, p_runs, v_rows,
           (SELECT round(percentile_cont(0.5) WITHIN GROUP (ORDER BY x)::numeric, 2) FROM unnest(v_ms) x),
           (SELECT round(min(x), 2) FROM unnest(v_ms) x),
           (SELECT round(max(x), 2) FROM unnest(v_ms) x);
END $f$;

-- Write operations used for the maintenance-cost comparison.
CREATE TEMP TABLE perf_dml (label text PRIMARY KEY, sql text NOT NULL);
INSERT INTO perf_dml VALUES
-- bulk assignment of seats: inserts a copy of every allocation row
('INSERT 15120 allocations', $q$
INSERT INTO saas.seat_allocation (allocation_id, subscription_id, member_id, invitation_id, assigned_at, released_at)
SELECT allocation_id + 1000000, subscription_id, member_id, NULL, assigned_at, released_at
FROM saas.seat_allocation
$q$),
-- release of every active seat (row leaves the partial index predicate)
('UPDATE release all active seats', $q$
UPDATE saas.seat_allocation
SET released_at = assigned_at + INTERVAL '1 day'
WHERE released_at IS NULL
$q$);

-- =====================================================================
-- 1. ENVIRONMENT AND DATASET
-- =====================================================================
\echo
\echo ========== 1.1 Environment ==========
SELECT version(), now() AS run_started_at;
SELECT name, setting, unit FROM pg_settings
WHERE name IN ('shared_buffers', 'work_mem', 'random_page_cost', 'seq_page_cost',
               'effective_cache_size', 'jit', 'max_parallel_workers_per_gather')
ORDER BY name;

\echo
\echo ========== 1.2 Row counts ==========
SELECT 'users' AS table_name, count(*) AS row_count FROM saas.users
UNION ALL SELECT 'organizations', count(*) FROM saas.organizations
UNION ALL SELECT 'membership', count(*) FROM saas.membership
UNION ALL SELECT 'plan_version', count(*) FROM saas.plan_version
UNION ALL SELECT 'group_subscriptions', count(*) FROM saas.group_subscriptions
UNION ALL SELECT 'subscriptions', count(*) FROM saas.subscriptions
UNION ALL SELECT 'subscriptions_history', count(*) FROM saas.subscriptions_history
UNION ALL SELECT 'invitations', count(*) FROM saas.invitations
UNION ALL SELECT 'seat_allocation', count(*) FROM saas.seat_allocation;

\echo
\echo ========== 1.3 Table sizes (heap pages = 8 kB blocks) ==========
SELECT c.relname, c.relpages AS heap_pages, c.reltuples::bigint AS est_rows,
       pg_size_pretty(pg_relation_size(c.oid)) AS heap_size
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'saas' AND c.relkind = 'r'
ORDER BY pg_relation_size(c.oid) DESC;

\echo
\echo ========== 1.4 Distribution: seat_allocation ==========
SELECT count(*) AS total_allocations,
       count(*) FILTER (WHERE released_at IS NULL) AS active_allocations,
       round(100.0 * count(*) FILTER (WHERE released_at IS NULL) / count(*), 1) AS active_pct,
       count(DISTINCT subscription_id) AS subscriptions_with_allocations,
       min(assigned_at) AS first_assigned, max(assigned_at) AS last_assigned
FROM saas.seat_allocation;

\echo -- allocations assigned per year
SELECT extract(year FROM assigned_at)::int AS year, count(*) AS allocations
FROM saas.seat_allocation GROUP BY 1 ORDER BY 1;

\echo -- Q5 window: rows in the last 30 days (selectivity of the date filter)
SELECT count(*) AS rows_in_window,
       round(100.0 * count(*) / (SELECT count(*) FROM saas.seat_allocation), 2) AS pct_of_table
FROM saas.seat_allocation
WHERE assigned_at >  (SELECT max(assigned_at) FROM saas.seat_allocation) - INTERVAL '30 days'
  AND assigned_at <= (SELECT max(assigned_at) FROM saas.seat_allocation);

\echo -- active seats per subscription (percentiles)
SELECT min(c) AS min, percentile_cont(0.5) WITHIN GROUP (ORDER BY c) AS p50,
       percentile_cont(0.9) WITHIN GROUP (ORDER BY c) AS p90,
       percentile_cont(0.99) WITHIN GROUP (ORDER BY c) AS p99, max(c) AS max
FROM (SELECT count(*) AS c FROM saas.seat_allocation
      WHERE released_at IS NULL GROUP BY subscription_id) t;

\echo -- W1 parameter: active seats of subscription 1500
SELECT count(*) AS active_seats_sub_1500,
       round(100.0 * count(*) / (SELECT count(*) FROM saas.seat_allocation), 2) AS pct_of_table
FROM saas.seat_allocation WHERE subscription_id = 1500 AND released_at IS NULL;

\echo -- subscriptions by status
SELECT status, count(*) AS subscriptions,
       round(100.0 * count(*) / sum(count(*)) OVER (), 1) AS pct
FROM saas.subscriptions GROUP BY status ORDER BY 2 DESC;

\echo -- planner statistics for the indexed columns
SELECT attname, null_frac, n_distinct, correlation
FROM pg_stats
WHERE schemaname = 'saas' AND tablename = 'seat_allocation'
  AND attname IN ('subscription_id', 'member_id', 'assigned_at', 'released_at')
ORDER BY attname;

\echo
\echo ========== 1.5 Existing indexes BEFORE the experiment ==========
SELECT tablename, indexname, indexdef
FROM pg_indexes WHERE schemaname = 'saas' ORDER BY tablename, indexname;

-- =====================================================================
-- 2. BASELINE (no experimental indexes)
-- =====================================================================
\echo
\echo ========== 2.1 BASELINE plan: Q3 ==========
SELECT * FROM pg_temp.show_plan('Q3');
\echo ========== 2.2 BASELINE plan: Q5 ==========
SELECT * FROM pg_temp.show_plan('Q5');
\echo ========== 2.3 BASELINE plan: W1 seat check ==========
SELECT * FROM pg_temp.show_plan('W1_seat_check');

\echo
\echo ========== 2.4 BASELINE repeated timings (warm cache, 3 warm-up + 21 measured runs) ==========
SELECT * FROM pg_temp.bench('Q3')
UNION ALL SELECT * FROM pg_temp.bench('Q5')
UNION ALL SELECT * FROM pg_temp.bench('W1_seat_check');

\echo
\echo ========== 2.5 BASELINE results saved for the correctness check ==========
SELECT 'Q3' AS query, pg_temp.save_result('Q3', 'q3_before') AS result_rows
UNION ALL SELECT 'Q5', pg_temp.save_result('Q5', 'q5_before')
UNION ALL SELECT 'W1_seat_check', pg_temp.save_result('W1_seat_check', 'w1_before');

-- =====================================================================
-- 3. THE ONLY CHANGE: create the indexes from indexes.sql
-- =====================================================================
\echo
\echo ========== 3. Creating indexes (indexes.sql) ==========
\ir indexes.sql

SELECT indexname, indexdef FROM pg_indexes
WHERE schemaname = 'saas' AND indexname LIKE 'idx_%' ORDER BY indexname;

-- =====================================================================
-- 4. AFTER (same data, same query texts, same parameters)
-- =====================================================================
\echo
\echo ========== 4.1 AFTER plan: Q3 ==========
SELECT * FROM pg_temp.show_plan('Q3');
\echo ========== 4.2 AFTER plan: Q5 ==========
SELECT * FROM pg_temp.show_plan('Q5');
\echo ========== 4.3 AFTER plan: W1 seat check ==========
SELECT * FROM pg_temp.show_plan('W1_seat_check');

\echo
\echo ========== 4.4 AFTER repeated timings (warm cache, 3 warm-up + 21 measured runs) ==========
SELECT * FROM pg_temp.bench('Q3')
UNION ALL SELECT * FROM pg_temp.bench('Q5')
UNION ALL SELECT * FROM pg_temp.bench('W1_seat_check');

-- =====================================================================
-- 5. RESULT CORRECTNESS: two-way EXCEPT ALL (duplicates are respected)
-- =====================================================================
\echo
\echo ========== 5. Result equivalence (all difference counts must be 0) ==========
SELECT pg_temp.save_result('Q3', 'q3_after') AS q3_rows_after,
       pg_temp.save_result('Q5', 'q5_after') AS q5_rows_after,
       pg_temp.save_result('W1_seat_check', 'w1_after') AS w1_rows_after;

SELECT 'Q3' AS query,
       (SELECT count(*) FROM q3_before) AS rows_before,
       (SELECT count(*) FROM q3_after)  AS rows_after,
       (SELECT count(*) FROM (SELECT * FROM q3_before EXCEPT ALL SELECT * FROM q3_after) d) AS before_minus_after,
       (SELECT count(*) FROM (SELECT * FROM q3_after EXCEPT ALL SELECT * FROM q3_before) d) AS after_minus_before
UNION ALL
SELECT 'Q5',
       (SELECT count(*) FROM q5_before), (SELECT count(*) FROM q5_after),
       (SELECT count(*) FROM (SELECT * FROM q5_before EXCEPT ALL SELECT * FROM q5_after) d),
       (SELECT count(*) FROM (SELECT * FROM q5_after EXCEPT ALL SELECT * FROM q5_before) d)
UNION ALL
SELECT 'W1_seat_check',
       (SELECT count(*) FROM w1_before), (SELECT count(*) FROM w1_after),
       (SELECT count(*) FROM (SELECT * FROM w1_before EXCEPT ALL SELECT * FROM w1_after) d),
       (SELECT count(*) FROM (SELECT * FROM w1_after EXCEPT ALL SELECT * FROM w1_before) d);

\echo -- W1 value before / after
SELECT (SELECT used_seats FROM w1_before) AS used_seats_before,
       (SELECT used_seats FROM w1_after)  AS used_seats_after;

-- =====================================================================
-- 6. TRADE-OFFS: storage and write (maintenance) overhead
-- =====================================================================
\echo
\echo ========== 6.1 Storage: table vs indexes of seat_allocation ==========
SELECT c.relname AS relation,
       CASE c.relkind WHEN 'r' THEN 'table' ELSE 'index' END AS kind,
       c.relpages AS pages,
       pg_relation_size(c.oid) AS bytes,
       pg_size_pretty(pg_relation_size(c.oid)) AS size
FROM pg_class c
WHERE c.oid = 'saas.seat_allocation'::regclass
   OR c.oid IN (SELECT indexrelid FROM pg_index WHERE indrelid = 'saas.seat_allocation'::regclass)
ORDER BY c.relkind DESC, c.relname;

-- Write cost is measured AFTER all read measurements, because even
-- rolled-back writes leave dead tuples; VACUUM is run between the
-- phases so that every phase starts from the same clean table.
\echo
\echo ========== 6.2 Write cost WITHOUT the experimental indexes (each run rolled back) ==========
DROP INDEX IF EXISTS saas.idx_allocation_active_subscription;
DROP INDEX IF EXISTS saas.idx_allocation_date_subscription;
VACUUM ANALYZE saas.seat_allocation;
SELECT b.* FROM perf_dml d, LATERAL pg_temp.bench_dml(d.label, d.sql) b;
VACUUM ANALYZE saas.seat_allocation;

\echo
\echo ========== 6.3 Write cost WITH the indexes from indexes.sql (each run rolled back) ==========
\ir indexes.sql
SELECT b.* FROM perf_dml d, LATERAL pg_temp.bench_dml(d.label, d.sql) b;
VACUUM ANALYZE saas.seat_allocation;

\echo
\echo ========== 6.4 Data unchanged by the write benchmark ==========
SELECT count(*) AS seat_allocation_rows,
       count(*) FILTER (WHERE released_at IS NULL) AS active_allocations
FROM saas.seat_allocation;

-- Rolled-back writes leave dead entries in every index of the table and
-- VACUUM does not shrink indexes, so all seat_allocation indexes are rebuilt
-- (REINDEX keeps PK/UNIQUE constraints; it only rebuilds their B-trees).
REINDEX TABLE saas.seat_allocation;
ANALYZE saas.seat_allocation;

\echo
\echo ========== Done: final configuration = schema.sql constraints + indexes.sql ==========
