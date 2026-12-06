# Workload and Performance (draft — Myroslava Lytvyn)

> DRAFT prepared with AI assistance (see AI disclosure). All numbers come from
> `evidence/performance/performance_run.txt`. Sentences marked **[review]**
> are interpretations that Myroslava must check and rewrite in her own words.

## 1. Expected workload

**Observed facts (from our synthetic dataset):** `seat_allocation` is the largest
table of the process (15 120 rows, 3 845 subscriptions with allocations, 77.4 %
of allocations currently active). It grows with every assignment and is updated
when a seat is released or reassigned. `plan_version` (12 rows) and
`group_subscriptions` (42 rows) are tiny and change rarely.

**Modelling assumptions [review]:**

| Operation | Who | Frequency (assumption) | Type |
|---|---|---|---|
| W1 — check occupied/free seats of one subscription | organisation admin, before every assignment/reassignment | most frequent | read, very selective (one subscription) |
| Assign / release / reassign a seat | organisation admin | frequent | INSERT / UPDATE on `seat_allocation` |
| Q5 — subscriptions approaching the rotation limit (last 30 days) | account manager | daily monitoring | read, time window |
| Q3 — cost of paid but unused seats | account manager / finance | weekly or monthly report | read, whole active set |
| Change seats / plan of a subscription | account manager | rare | UPDATE subscriptions + history |

Workload priority: fast **point checks of one subscription** (W1) and cheap
**writes to `seat_allocation`**; reports (Q3, Q5) are less frequent but scan the
largest table.

## 2. Dataset characteristics

- Row counts after `load.sql`: users 33 931, membership 32 296, invitations 16 846,
  seat_allocation 15 120, organizations 8 773, subscriptions 6 258.
- `load.sql` cleans the CSV files: duplicate emails are removed (49 999 → 33 931
  users), which also removes dependent memberships and allocations (23 151 → 15 120
  allocation rows).
- `seat_allocation` is skewed: active seats per subscription p50 = 2, p90 = 13,
  p99 = 70, max = 94. Allocations grow over time (2023: 780, 2024: 1 479,
  2025: 6 657, 2026: 6 204).
- Selectivity of the filters we index: Q5's 30-day window = 512 rows (3.39 %);
  W1 for subscription 1500 = 45 rows (0.30 %); Q3's `released_at IS NULL` = 77.4 %.
- Limitation: the table is small (100 heap pages, 800 kB), so all data fits in
  `shared_buffers` and absolute times are in milliseconds. We therefore compare
  **plans and buffers** first and use medians of 21 runs for time.

## 3. Query selection

- **Q5 — subscriptions approaching their rotation limit.** Protects a business rule
  of the model (`rotation_limits`): the provider must see which customers rotate
  seats too often. It filters `seat_allocation` by a narrow time range and needs
  `MAX(assigned_at)` — a typical index use case.
- **Q3 — cost of unused licences.** Important commercial report (paid but unused
  seats). It joins all active subscriptions with all active allocations; it is the
  natural test for a partial index on active allocations.
- **W1 — capacity check of one subscription** (supporting query): the most frequent
  operation of the process and the same pattern as the check in `scenarios.sql`.

## 4. Baseline analysis

Only PK/UNIQUE indexes existed (`seat_allocation_pkey`,
`seat_allocation_invitation_id_key`); there was **no index on
`seat_allocation.subscription_id` or `assigned_at`** (PostgreSQL does not create
indexes for foreign keys automatically).

- **Q3:** Seq Scan on `seat_allocation` (filter `released_at IS NULL`, 3 412 rows
  removed) → Hash Right Join with active subscriptions → Hash Joins with
  organizations and plan_version → HashAggregate → Sort. 245 buffers, median 8.939 ms.
- **Q5:** three Seq Scans of `seat_allocation` (two for the `MAX(assigned_at)`
  sub-queries, one for the date filter that removes 14 608 of 15 120 rows) →
  Hash Join → Nested Loop with `organizations_pkey` (512 loops) → Sort →
  GroupAggregate. 1 897 buffers, median 3.349 ms. Estimated 76 rows vs actual 512
  for the date filter (sub-query bounds are unknown at planning time).
- **W1:** Seq Scan of all 100 pages to find 45 rows (15 075 removed), 0.404 ms.

## 5. Index design and hypotheses

**I1 `idx_allocation_active_subscription ON seat_allocation (subscription_id)
WHERE released_at IS NULL`** — partial index.
- Hypothesis H1: W1 will switch from Seq Scan to an index (only-)scan, because it
  needs 0.3 % of rows. Only active rows are indexed, so the index is smaller than a
  full index and released history does not slow the check.
- Hypothesis H2: Q3 will **not** use it, because Q3 needs 77 % of the rows —
  low selectivity, sequential reading is cheaper.

**I2 `idx_allocation_date_subscription ON seat_allocation (assigned_at,
subscription_id, member_id)`** — composite covering index.
- `assigned_at` first: Q5 filters by a **range** on `assigned_at` and takes
  `MAX(assigned_at)`; a B-tree can only use a range efficiently on its leading
  column. With `subscription_id` first, the 30-day range could not be found
  without scanning the whole index.
- `subscription_id, member_id` added so that every column of `seat_allocation`
  used by Q5 is inside the index → Index Only Scan (no heap access).
- Hypothesis H3: the two `MAX` sub-queries become a backward index read of one
  entry, and the date filter reads only the 512 rows of the window.

Alternatives considered [review]: a full (non-partial) index on
`subscription_id` (would also index 3 412 released rows and is useless for Q3 for
the same reason); an index on `assigned_at` only (helps the range, but Q5 would
still visit the heap for `subscription_id` and `member_id`).

## 6. Before/after experiment

Method (`performance.sql`): same data, same query text and parameters; only the
index configuration changes. `VACUUM ANALYZE` before the baseline (fresh
statistics and visibility map); warm cache in both phases (3 discarded warm-up
runs, then 21 measured runs, median reported); `enable_seqscan` was **not**
changed. Full plans are in `performance_run.txt`.

| Query | Plan before → after | Buffers before → after | Median ms before → after |
|---|---|---:|---|
| Q3 | Seq Scan + Hash Right Join → **same plan** | 245 → 245 | 8.939 → 8.721 (noise) |
| Q5 | 3 × Seq Scan → 2 × Index Only Scan Backward + Index Only Scan (Heap Fetches 0) | 1 897 → 1 608 | 3.349 → 1.105 (≈ 3×) |
| W1 | Seq Scan → Index Only Scan on partial index | 100 → 3 | 0.404 → 0.005 |

- H1 confirmed (W1). H3 confirmed (Q5): the `seat_allocation` part fell from
  300 to 14 buffers; the remaining 1 536 buffers come from 512 lookups in
  `organizations_pkey`, which our index does not affect. [review]
- H2 confirmed (Q3): the planner kept the Seq Scan. Q3 aggregates almost all
  active allocations, so an index would add random lookups without removing work.
  This is an accepted negative result. [review]

## 7. Result correctness

Results before and after were saved to temporary tables and compared with
two-way `EXCEPT ALL` (keeps duplicates): Q3 3 146 = 3 146 rows, Q5 14 = 14 rows,
W1 45 = 45 seats; all difference counts are **0**.

## 8. Trade-offs

- Storage: I1 152 kB, I2 480 kB vs table 800 kB (I2 is large because it stores
  three columns for every row; I1 is small because it is partial).
- Writes (median of 7 rolled-back runs): INSERT of 15 120 rows 145.03 → 157.91 ms;
  UPDATE releasing 11 708 seats 42.35 → 94.05 ms. `released_at` is part of the
  partial index predicate, so releasing a seat cannot be a HOT update and every
  index of the table must receive a new entry.
- Q5's estimate error (76 vs 512 rows) remains; on bigger data it could lead to a
  poor join choice. [review]

## 9. Final recommendations [review]

- **Keep I1** (partial): serves the most frequent operation (W1, 100 → 3 buffers),
  small size; not used by Q3, which is expected and documented.
- **Keep I2** (composite covering): Q5 ≈ 3× faster with Index Only Scans; it also
  supports time-window history queries. The price is 480 kB and slower bulk writes,
  acceptable because writes are per-seat (single rows) in this process.
- Do not add an index for Q3: no plan using it was cheaper.
- Limitation: small dataset in memory; with more history the benefit of both indexes
  grows (Seq Scan cost grows with the table, index range scans with the result).

---

## Contribution record (whole team)

> Rows of Yana, Daryna and Mariia are placeholders: responsibilities come from the
> team's division of work; every member must fill in her own artifacts,
> key decision and verification. Move this table to the final team report.

| Student | Technical responsibility | Submitted artifact or section | Decision and verification |
|---|---|---|---|
| Yana Lavreniuk | Schema, Data Generation & Integrity | `schema.sql`, `load.sql`, synthetic CSV files *(Yana to confirm / add)* | *TODO (Yana): key decision, e.g. constraints and data cleaning in load.sql; how it was checked* |
| Daryna Kostenko | Business Queries & Process Demonstration | `queries.sql` (Q1–Q7), `scenarios.sql` *(Daryna to confirm / add)* | *TODO (Daryna): key decision and how query results / scenarios were checked* |
| Mariia Kolesnikova | Transactions & Concurrency | *TODO (Mariia): transaction / concurrency SQL file(s) and report section* | *TODO (Mariia): transaction boundary, locking / isolation choice; COMMIT/ROLLBACK evidence* |
| Myroslava Lytvyn | Workload, Performance & Indexes; created and organised the team GitHub repository | `indexes.sql`, `performance.sql`, `evidence/performance/`, report section "Workload and Performance" | Chose Q5 and Q3 (+ W1 capacity check), designed a partial and a composite covering index, kept both and rejected an index for Q3. Verified with EXPLAIN (ANALYZE, BUFFERS) before/after, 21-run medians, two-way EXCEPT ALL result checks, index sizes and write-cost measurements. |

## AI disclosure entry

| Tool | Date | Original prompt (short) | Affected files | Type of assistance | How checked / revised |
|---|---|---|---|---|---|
| ChatGPT | before 2026-12-06 | Analyse queries.sql and suggest queries/indexes for the performance part | first ideas for Q3/Q5 and two candidate indexes | suggestions | candidates re-checked against real plans |
| Claude Code (Claude Opus 5.5) | 2026-12-06 | "Help set up PostgreSQL in Docker, load the data, choose two queries and run a controlled before/after index experiment" (full prompt kept by Myroslava) | `indexes.sql`, `performance.sql`, `evidence/performance/README.md`, this draft | environment setup, SQL drafting, running the experiment, draft text | Myroslava reviewed the query choice and indexes, re-ran `performance.sql`, checked plans and numbers against `performance_run.txt`, rewrote [review] passages |
