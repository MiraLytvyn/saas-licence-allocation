-- =====================================================================
-- indexes.sql — final (non-constraint) index configuration
-- Part 4: Workload, Performance & Indexes (Myroslava Lytvyn)
--
-- Run after schema.sql and load.sql.
-- Indexes created automatically by PRIMARY KEY / UNIQUE constraints
-- (e.g. seat_allocation_pkey, seat_allocation_invitation_id_key) are
-- defined in schema.sql and are NOT repeated here.
-- Evidence for every decision: performance.sql and evidence/performance/.
-- =====================================================================

-- I1. Partial index on ACTIVE seat allocations, by subscription.
--   Supports the most frequent operation of the process: "how many seats
--   of subscription X are occupied right now?" (checked before every
--   assignment / reassignment and in scenarios.sql).
--   Only rows with released_at IS NULL are indexed, because released
--   (historical) allocations are never needed for the capacity check.
--   Note: Q3 (cost of unused licences) does NOT use this index — it reads
--   ~77% of the table, so a sequential scan is cheaper (see evidence).
CREATE INDEX IF NOT EXISTS idx_allocation_active_subscription
    ON saas.seat_allocation (subscription_id)
    WHERE released_at IS NULL;

-- I2. Composite covering index for time-window analysis (Q5).
--   assigned_at is first because Q5 filters by a RANGE of assigned_at
--   (last 30 days) and computes MAX(assigned_at); subscription_id and
--   member_id are added so that Q5 can be answered by an Index Only Scan
--   (all columns of seat_allocation used by Q5 are in the index).
CREATE INDEX IF NOT EXISTS idx_allocation_date_subscription
    ON saas.seat_allocation (assigned_at, subscription_id, member_id);

ANALYZE saas.seat_allocation;
