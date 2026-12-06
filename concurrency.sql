-- Case 4: payment suspension and seat assignment
-- Session B: assignment request
CREATE TEMP TABLE IF NOT EXISTS request (subscription_id integer,
    member_id integer,
    new_id integer);

DELETE FROM request;

INSERT INTO request
SELECT
    1854,
m.member_id,
12000002
FROM saas.membership AS m
WHERE m.organization_id = 410
AND m.left_at IS NULL
AND m.joined_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00'
AND NOT EXISTS (
    SELECT
        1
    FROM saas.seat_allocation AS a
    JOIN saas.membership AS x
    ON x.member_id = a.member_id
    WHERE a.subscription_id = 1854
    AND a.released_at IS NULL
    AND x.user_id = m.user_id)
ORDER BY m.member_id
LIMIT 1;

SELECT

    m.member_id,
m.organization_id,
s.status,
m.left_at
FROM request r
JOIN saas.membership m
ON m.member_id=r.member_id
JOIN saas.subscriptions s
ON s.subscription_id=r.subscription_id
WHERE m.organization_id=s.organization_id;

-- Session A: Payment missed (transactions.sql), BEGIN through final SELECT.
-- Session B: Seat assignment (transactions.sql), BEGIN through COMMIT.
-- Session B waits at the subscription lock.
-- Session A: COMMIT.
-- Session B: expected REJECTED.
-- Session A: Cases 3 and 4 checks (transaction_tests.sql).
