# Performance evidence — Workload, Performance & Indexes

Owner: Myroslava Lytvyn. All numbers below are copied from
[`performance_run.txt`](performance_run.txt), the full, unedited output of
[`performance.sql`](../../performance.sql), run on **2026-12-06**.

## How to reproduce

Environment used: Docker container `saas-final-db`, image `postgres:18.6`
(PostgreSQL 18.6, default settings: `shared_buffers` 128 MB, `work_mem` 4 MB,
`random_page_cost` 4). The repository folder is mounted read-only as `/data`.

```powershell
docker run --name saas-final-db -e POSTGRES_USER=student -e POSTGRES_PASSWORD=student -e POSTGRES_DB=saas_project -p 127.0.0.1:5433:5432 -v "${PWD}:/data:ro" -d postgres:18.6
docker exec saas-final-db psql -U student -d saas_project -f /data/schema.sql
docker exec -e PGDATESTYLE="ISO, DMY" saas-final-db psql -U student -d saas_project -f /data/load.sql -o /dev/null
docker exec saas-final-db psql -U student -d saas_project -f /data/performance.sql > evidence/performance/performance_run.txt
```

`PGDATESTYLE="ISO, DMY"` is needed because several CSV files store dates as
`DD.MM.YYYY` (e.g. `25.01.2025`).

`performance.sql` drops only the two experimental indexes, runs `VACUUM ANALYZE`,
measures the baseline, creates the indexes from [`indexes.sql`](../../indexes.sql)
(the **only** change), measures again with the same query texts and parameters,
compares the results, and finally measures storage and write overhead.

## Dataset (after `load.sql`)

| Table | Rows |
|---|---:|
| users | 33 931 |
| membership | 32 296 |
| invitations | 16 846 |
| seat_allocation | 15 120 (100 heap pages, 800 kB) |
| organizations | 8 773 |
| subscriptions | 6 258 (3 146 active) |
| group_subscriptions / subscriptions_history / plan_version | 42 / 49 / 12 |

`seat_allocation`: 11 708 of 15 120 rows (77.4 %) are active (`released_at IS NULL`);
3 845 subscriptions have allocations; active seats per subscription p50 = 2,
p90 = 13, p99 = 70, max = 94. Q5's 30-day window contains 512 rows (3.39 %).

## Measured queries

| Name | Source | Parameters |
|---|---|---|
| Q3 — cost of unused licences | `queries.sql` Q3 | all active subscriptions |
| Q5 — subscriptions near the rotation limit | `queries.sql` Q5 | window = last 30 days before `MAX(assigned_at)` = 2026-12-02 12:00 UTC |
| W1 — seat capacity check | pattern used in `scenarios.sql` | `subscription_id = 1500` (45 active seats) |

## Indexes tested (final configuration, `indexes.sql`)

| Index | Definition | Size |
|---|---|---:|
| `idx_allocation_active_subscription` | `(subscription_id) WHERE released_at IS NULL` — partial | 152 kB (19 pages) |
| `idx_allocation_date_subscription` | `(assigned_at, subscription_id, member_id)` — composite, covering for Q5 | 480 kB (60 pages) |

For comparison: table 800 kB, `seat_allocation_pkey` 352 kB, `seat_allocation_invitation_id_key` 352 kB.

## Before / after comparison

Timings: warm cache, 3 discarded warm-up runs + **21 measured runs**,
`EXPLAIN (ANALYZE, TIMING OFF)`; the median is reported. Plan nodes and buffers
come from one `EXPLAIN (ANALYZE, BUFFERS)` run in each phase.

| Query | Phase | Access path on `seat_allocation` | Buffers (shared hit+read, whole query) | Rows removed by filter on `seat_allocation` | Median exec, ms (min–max) | Median planning, ms |
|---|---|---|---:|---:|---|---:|
| Q3 | before | Seq Scan (Filter `released_at IS NULL`) → Hash Right Join | 245 | 3 412 | 8.939 (8.023–49.102) | 0.216 |
| Q3 | after | **unchanged**: Seq Scan → Hash Right Join | 245 | 3 412 | 8.721 (8.169–10.645) | 0.243 |
| Q5 | before | 3 × Seq Scan (2 for `MAX`, 1 for date filter) | 1 897 | 14 608 | 3.349 (3.236–4.362) | 0.172 |
| Q5 | after | 2 × Index Only Scan Backward (`MAX`) + Index Only Scan (range), Heap Fetches 0 | 1 608 | 0 | **1.105** (1.056–2.967) | 0.172 |
| W1 | before | Seq Scan | 100 | 15 075 | 0.404 (0.390–0.441) | 0.007 |
| W1 | after | Index Only Scan on partial index, Heap Fetches 0 | 3 | 0 | **0.005** (0.005–0.005) | 0.008 |

Notes:

- Q5 buffers: 1 536 of the 1 608 "after" buffers belong to 512 index lookups in
  `organizations_pkey` (nested loop), which the new index does not touch. The
  `seat_allocation` part fell from 300 buffers (3 × 100 pages) to 14 (3 + 3 + 11 index pages).
- Q5 estimate: the planner expected **76** rows from the date filter but got **512**,
  because the window bounds come from sub-queries (InitPlans) whose values are
  unknown at planning time, so a default range selectivity is used.
- Q3 did not use either index. It needs 11 708 of 15 120 rows (77 %) for 3 146
  subscriptions, so reading all 100 heap pages sequentially and hashing is cheaper
  than 11 708 index lookups. The ~0.2 ms difference in the median is within noise.

## Result correctness (two-way `EXCEPT ALL`, respects duplicates)

| Query | Rows before | Rows after | before − after | after − before |
|---|---:|---:|---:|---:|
| Q3 | 3 146 | 3 146 | 0 | 0 |
| Q5 | 14 | 14 | 0 | 0 |
| W1 | 1 (45 seats) | 1 (45 seats) | 0 | 0 |

## Write (maintenance) cost

Each statement was run 7 times; every run was rolled back, so the data did not change
(checked in section 6.4 of the output). Median (min–max), ms:

| Operation | Without new indexes | With both new indexes |
|---|---|---|
| INSERT 15 120 allocation rows (incl. FK checks) | 145.03 (127.28–220.27) | 157.91 (152.97–178.49) |
| UPDATE `released_at` of 11 708 active rows (release seats) | 42.35 (40.29–63.91) | 94.05 (58.88–112.96) |

The UPDATE became about 2× slower. `released_at` appears in the predicate of the
partial index, so these updates cannot be HOT updates: every new row version
needs new entries in **all** indexes of the table (PK, UNIQUE and both new ones).
