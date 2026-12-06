-- Test data preparation
BEGIN;
UPDATE saas.invitations
SET status = 'accepted', accepted_at = TIMESTAMPTZ '2026-12-02 00:00:00+00'
WHERE invitation_id IN (8985, 8986)
    AND status = 'pending' AND expires_at > TIMESTAMPTZ '2026-12-02 00:00:00+00';
INSERT INTO saas.seat_allocation
    (allocation_id, subscription_id, member_id, invitation_id, assigned_at, released_at)
SELECT CASE WHEN invitation_id = 8985 THEN 990001 ELSE 990002 END,
    subscription_id, member_id, invitation_id, accepted_at, NULL
FROM saas.invitations
WHERE invitation_id IN (8985, 8986) AND status = 'accepted';
UPDATE saas.membership SET left_at = TIMESTAMPTZ '2026-12-02 00:00:00+00'
WHERE member_id = 13873 AND left_at IS NULL;
INSERT INTO saas.invitations
    (invitation_id, member_id, subscription_id, status, created_at, expires_at, accepted_at)
VALUES (990005, 14954, 1710, 'accepted', TIMESTAMPTZ '2026-12-02 00:00:00+00', TIMESTAMPTZ '2026-12-02 00:00:00+00' + INTERVAL '7 days', TIMESTAMPTZ '2026-12-02 00:00:00+00');
INSERT INTO saas.seat_allocation
    (allocation_id, subscription_id, member_id, invitation_id, assigned_at, released_at)
VALUES (990005, 1710, 14954, 990005, TIMESTAMPTZ '2026-12-02 00:00:00+00', NULL);
UPDATE saas.subscriptions SET number_of_seats = 10, rotation_limits = 30
WHERE subscription_id = 1778 AND number_of_seats = 15
    AND (SELECT COUNT(*) FROM saas.seat_allocation
         WHERE subscription_id = 1778 AND released_at IS NULL) = 10;
COMMIT;


-- Story 1: Seat reassignment (transactions.sql), followed by the check
SELECT CASE WHEN (SELECT COUNT(*) FROM saas.seat_allocation WHERE subscription_id = 1674 AND released_at IS NULL) = 20
AND EXISTS (SELECT 1 FROM saas.seat_allocation WHERE allocation_id = 8079 AND released_at = TIMESTAMPTZ '2026-12-02 00:00:00+00')
AND EXISTS (SELECT 1 FROM saas.seat_allocation WHERE allocation_id = 990003 AND member_id = 13877 AND released_at IS NULL)
THEN 'PASS' ELSE 'FAIL' END AS story_1;

-- Story 2: Downgrade (transactions.sql), followed by the check
SELECT CASE WHEN (SELECT number_of_seats FROM saas.subscriptions WHERE subscription_id = 1710) = 10
AND (SELECT COUNT(*) FROM saas.seat_allocation WHERE subscription_id = 1710 AND released_at IS NULL) = 10
AND EXISTS (SELECT 1 FROM saas.subscriptions_history WHERE history_id = 990001 AND old_seats = 15 AND new_seats = 10)
THEN 'PASS' ELSE 'FAIL' END AS story_2;

-- Story 3: Upgrade (transactions.sql), followed by the check
SELECT CASE WHEN (SELECT number_of_seats FROM saas.subscriptions WHERE subscription_id = 1778) = 15
AND (SELECT COUNT(*) FROM saas.seat_allocation WHERE subscription_id = 1778 AND released_at IS NULL) = 15
AND EXISTS (SELECT 1 FROM saas.subscriptions_history WHERE history_id = 990002 AND old_seats = 10 AND new_seats = 15)
THEN 'PASS' ELSE 'FAIL' END AS story_3;

-- Story 4: Membership (transactions.sql), followed by the check
SELECT CASE WHEN EXISTS (SELECT 1 FROM saas.membership WHERE member_id = 13000001 AND user_id = 13877 AND organization_id = 266 AND left_at IS NULL)
AND EXISTS (SELECT 1 FROM saas.membership WHERE member_id = 13877 AND left_at IS NULL)
THEN 'PASS' ELSE 'FAIL' END AS story_4;

-- Story 5: VIP plan (transactions.sql), followed by the check
SELECT CASE WHEN EXISTS (SELECT 1 FROM saas.plan_version WHERE version_id = 13000001 AND plan = 'VIP')
THEN 'PASS' ELSE 'FAIL' END AS story_5;

BEGIN ISOLATION LEVEL READ COMMITTED;

UPDATE saas.seat_allocation
SET
    released_at = TIMESTAMPTZ '2026-12-02 00:00:00+00'
WHERE subscription_id IN (1446,
    1447)
AND released_at IS NULL;

UPDATE saas.subscriptions
SET
    number_of_seats = 10,
rotation_limits = 30
WHERE subscription_id = 1447;

UPDATE saas.subscriptions
SET
    number_of_seats = 50,
ends_at = TIMESTAMPTZ '2026-12-03 00:00:00+00'
WHERE subscription_id = 1446;

CREATE TEMP TABLE rotation_members AS
SELECT
    DISTINCT ON (user_id) member_id,
user_id
FROM saas.membership
WHERE organization_id = 3
AND joined_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00' - INTERVAL '20 days'
AND left_at IS NULL
ORDER BY user_id,
member_id
LIMIT 31;

INSERT INTO saas.seat_allocation (allocation_id,
    subscription_id,
    member_id,
    assigned_at,
    released_at)
SELECT
    9000000 + member_id,
1447,
member_id,
TIMESTAMPTZ '2026-12-02 00:00:00+00' - INTERVAL '20 days' + (rn / 10) * INTERVAL '2 days',
TIMESTAMPTZ '2026-12-02 00:00:00+00' - INTERVAL '19 days' + (rn / 10) * INTERVAL '2 days'
FROM (
    SELECT
        member_id,
    ROW_NUMBER() OVER (
        ORDER BY user_id) - 1 AS rn
    FROM rotation_members
    ORDER BY user_id
    LIMIT 30) AS x;

INSERT INTO saas.seat_allocation (allocation_id,
    subscription_id,
    member_id,
    assigned_at)
SELECT
    10000000 + member_id,
1446,
member_id,
TIMESTAMPTZ '2026-12-02 00:00:00+00' - INTERVAL '1 day'
FROM (
    SELECT
        DISTINCT ON (user_id) member_id,
    user_id
    FROM saas.membership
    WHERE organization_id = 2
    AND joined_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00' - INTERVAL '1 day'
    AND left_at IS NULL
    ORDER BY user_id,
    member_id
    LIMIT 45) AS x;

CREATE TEMP TABLE split_members AS
SELECT
    member_id,
had_seat,
CASE
WHEN rn <= 30
THEN 12000101
ELSE 12000102
END AS target_org
FROM (
    SELECT
        m.member_id,
    EXISTS (
        SELECT
            1
        FROM saas.seat_allocation AS a
        WHERE a.subscription_id = 1446
        AND a.member_id = m.member_id
        AND a.released_at IS NULL) AS had_seat,
    ROW_NUMBER() OVER (
        ORDER BY EXISTS (
            SELECT
                1
            FROM saas.seat_allocation AS a
            WHERE a.subscription_id = 1446
            AND a.member_id = m.member_id
            AND a.released_at IS NULL) DESC,
        m.member_id) AS rn
    FROM saas.membership AS m
    WHERE organization_id = 2
    AND joined_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00'
    AND left_at IS NULL) AS x;

ALTER TABLE split_members ADD PRIMARY KEY (member_id);

CREATE TEMP TABLE split_request (seats_a integer,
    seats_b integer);

INSERT INTO split_request
VALUES
(30,
    20);

CREATE TEMP TABLE request (subscription_id integer,
    member_id integer,
    new_id integer);

CREATE TEMP TABLE demo_members AS
SELECT
    DISTINCT ON (m.user_id) m.member_id,
m.user_id
FROM saas.membership AS m
WHERE m.organization_id = 410
AND m.joined_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00'
AND m.left_at IS NULL
AND NOT EXISTS (
    SELECT
        1
    FROM saas.seat_allocation AS a
    JOIN saas.membership AS x
    ON x.member_id = a.member_id
    WHERE a.subscription_id = 1854
    AND a.released_at IS NULL
    AND x.user_id = m.user_id)
ORDER BY m.user_id,
m.member_id;

INSERT INTO saas.invitations (invitation_id,
    member_id,
    subscription_id,
    status,
    created_at,
    expires_at)
SELECT
    13000001,
member_id,
1854,
'pending',
TIMESTAMPTZ '2026-12-01 00:00:00+00',
TIMESTAMPTZ '2026-12-03 00:00:00+00'
FROM demo_members
ORDER BY user_id
LIMIT 1;

INSERT INTO saas.invitations (invitation_id,
    member_id,
    subscription_id,
    status,
    created_at,
    expires_at)
SELECT
    13000002,
member_id,
1446,
'pending',
TIMESTAMPTZ '2026-12-01 00:00:00+00',
TIMESTAMPTZ '2026-12-03 00:00:00+00'
FROM split_members
WHERE NOT had_seat
ORDER BY member_id
LIMIT 1;

INSERT INTO saas.invitations (
    invitation_id,
    member_id,
    subscription_id,
    status,
    created_at,
    expires_at
)
SELECT
    13000004,
    member_id,
    1854,
    'pending',
    TIMESTAMPTZ '2026-12-01 00:00:00+00',
    TIMESTAMPTZ '2026-12-03 00:00:00+00'
FROM demo_members
ORDER BY user_id
LIMIT 1
OFFSET 2;

COMMIT;

SELECT

    0 AS case_number,
CASE
WHEN (
    SELECT
        COUNT(*)
    FROM saas.subscriptions
    WHERE (subscription_id = 1854
        AND organization_id = 410
        AND number_of_seats = 15
        AND status = 'active')
    OR (subscription_id = 1447
        AND organization_id = 3
        AND status = 'active')
    OR (subscription_id = 1446
        AND organization_id = 2
        AND number_of_seats = 50
        AND status = 'active')) = 3
AND (
    SELECT
        COUNT(*)
    FROM saas.invitations
    WHERE invitation_id IN (13000001,
        13000002,
        13000004)
    AND status = 'pending') = 3
AND (
    SELECT
        COUNT(*)
    FROM rotation_members) =31
AND (
    SELECT
        COUNT(*)
    FROM saas.seat_allocation
    WHERE subscription_id = 1446
    AND released_at IS NULL) =45
AND (
    SELECT
        COUNT(*)
    FROM saas.seat_allocation
    WHERE subscription_id = 1854
    AND released_at IS NULL) =13
AND (
    SELECT
        COUNT(*)
    FROM demo_members) >=3
AND (
    SELECT
        COUNT(DISTINCT m.user_id)
    FROM saas.seat_allocation a
    JOIN saas.membership m
    ON m.member_id=a.member_id
    WHERE a.subscription_id=1447
    AND a.assigned_at BETWEEN TIMESTAMPTZ '2026-12-02 00:00:00+00' -INTERVAL '30 days'
    AND TIMESTAMPTZ '2026-12-02 00:00:00+00') =30
THEN 'PASS'
ELSE 'FAIL'
END AS test_result;

-- Case 1: successful assignment.
DELETE FROM request;

INSERT INTO request
VALUES
(1854,
    (
        SELECT
            member_id
        FROM demo_members
        ORDER BY user_id
        LIMIT 1
        OFFSET 0),
    12001001);

-- Seat assignment (transactions.sql): expected SUCCESS
SELECT
    1 AS case_number,
CASE
WHEN (
    SELECT
        COUNT(*)
    FROM saas.seat_allocation
    WHERE subscription_id = 1854
    AND released_at IS NULL) =14
AND EXISTS (
    SELECT
        1
    FROM saas.seat_allocation
    WHERE allocation_id=12001001
    AND released_at IS NULL)
AND EXISTS (
    SELECT
        1
    FROM saas.invitations
    WHERE invitation_id = 13000001
        AND status = 'accepted'
)
THEN 'PASS'
ELSE 'FAIL'
END AS test_result;

-- Preparation: assignment of the last available seat
DELETE FROM request;

INSERT INTO request
SELECT
    1854,
    member_id,
    12001013
FROM demo_members
ORDER BY user_id
LIMIT 1
OFFSET 1;

-- Seat assignment (transactions.sql): expected SUCCESS

-- Case 2: full subscription.
DELETE FROM request;

INSERT INTO request
VALUES
(1854,
    (
        SELECT
            member_id
        FROM demo_members
        ORDER BY user_id
        LIMIT 1
        OFFSET 2),
    12001002);

-- Seat assignment: expected REJECTED
SELECT
    2 AS case_number,
    CASE
        WHEN (
            SELECT
                COUNT(*)
            FROM saas.seat_allocation
            WHERE subscription_id = 1854
                AND released_at IS NULL
        ) = 15
        AND NOT EXISTS (
            SELECT
                1
            FROM saas.seat_allocation
            WHERE allocation_id = 12001002
        )
        THEN 'PASS'
        ELSE 'FAIL'
    END AS test_result;

-- Cases 3 and 4: checks after concurrency.sql
SELECT
    3 AS case_number,
CASE
WHEN (
    SELECT
        status
    FROM saas.subscriptions
    WHERE subscription_id = 1854) = 'paused'
AND (
    SELECT
        COUNT(*)
    FROM saas.seat_allocation
    WHERE subscription_id = 1854
    AND released_at IS NULL) =0
AND EXISTS (
    SELECT
        1
    FROM saas.subscriptions_history
    WHERE history_id=12000001)
AND EXISTS (
    SELECT
        1
    FROM saas.invitations
    WHERE invitation_id = 13000004
    AND status = 'cancelled')
AND NOT EXISTS (
    SELECT
        1
    FROM saas.invitations
    WHERE subscription_id=1854
    AND status= 'pending')
AND NOT EXISTS (
    SELECT
        1
    FROM saas.seat_allocation
    WHERE allocation_id = 12000002
)
THEN 'PASS'
ELSE 'FAIL'
END AS test_result;

SELECT
    4 AS case_number,
    CASE
        WHEN NOT EXISTS (
            SELECT
                1
            FROM saas.seat_allocation
            WHERE allocation_id = 12000002
        )
        THEN 'PASS'
        ELSE 'FAIL'
    END AS test_result;

-- Case 5: 31st unique user.
DELETE FROM request;

INSERT INTO request
VALUES
(1447,
    (
        SELECT
            member_id
        FROM rotation_members
        ORDER BY user_id DESC
        LIMIT 1),
    12000003);

-- Seat assignment: expected UNDER_REVIEW
SELECT
    5 AS case_number,
CASE
WHEN (
    SELECT
        status
    FROM saas.subscriptions
    WHERE subscription_id = 1447) = 'under_review'
AND (
    SELECT
        COUNT(*)
    FROM saas.seat_allocation
    WHERE subscription_id = 1447
    AND released_at IS NULL) =0
AND NOT EXISTS (
    SELECT
        1
    FROM saas.seat_allocation
    WHERE allocation_id = 12000003)
AND NOT EXISTS (
    SELECT
        1
    FROM saas.invitations
    WHERE invitation_id = 12000003)
AND EXISTS (
    SELECT
        1
    FROM saas.subscriptions_history
    WHERE history_id=12000003
    AND new_status= 'under_review')
THEN 'PASS'
ELSE 'FAIL'
END AS test_result;

-- Case 6: status under_review blocks even a previously counted user.
DELETE FROM request;

INSERT INTO request
VALUES
(1447,
    (
        SELECT
            member_id
        FROM rotation_members
        ORDER BY user_id
        LIMIT 1),
    12000004);

CREATE TEMP TABLE before_subscriptions AS
SELECT
    *
FROM saas.subscriptions;

CREATE TEMP TABLE before_seat_allocation AS
SELECT
    *
FROM saas.seat_allocation;

CREATE TEMP TABLE before_invitations AS
SELECT
    *
FROM saas.invitations;

CREATE TEMP TABLE before_subscriptions_history AS
SELECT
    *
FROM saas.subscriptions_history;

CREATE TEMP TABLE before_membership AS
SELECT
    *
FROM saas.membership;

CREATE TEMP TABLE before_organizations AS
SELECT
    *
FROM saas.organizations;

-- Seat assignment: expected REJECTED
SELECT
    6 AS case_number,
CASE
WHEN NOT EXISTS ((
        SELECT
            *
        FROM saas.subscriptions
        EXCEPT ALL
        SELECT
            *
        FROM before_subscriptions)
    UNION ALL (
        SELECT
            *
        FROM before_subscriptions
        EXCEPT ALL
        SELECT
            *
        FROM saas.subscriptions))
AND NOT EXISTS ((
        SELECT
            *
        FROM saas.seat_allocation
        EXCEPT ALL
        SELECT
            *
        FROM before_seat_allocation)
    UNION ALL (
        SELECT
            *
        FROM before_seat_allocation
        EXCEPT ALL
        SELECT
            *
        FROM saas.seat_allocation))
AND NOT EXISTS ((
        SELECT
            *
        FROM saas.invitations
        EXCEPT ALL
        SELECT
            *
        FROM before_invitations)
    UNION ALL (
        SELECT
            *
        FROM before_invitations
        EXCEPT ALL
        SELECT
            *
        FROM saas.invitations))
AND NOT EXISTS ((
        SELECT
            *
        FROM saas.subscriptions_history
        EXCEPT ALL
        SELECT
            *
        FROM before_subscriptions_history)
    UNION ALL (
        SELECT
            *
        FROM before_subscriptions_history
        EXCEPT ALL
        SELECT
            *
        FROM saas.subscriptions_history))
AND NOT EXISTS ((
        SELECT
            *
        FROM saas.membership
        EXCEPT ALL
        SELECT
            *
        FROM before_membership)
    UNION ALL (
        SELECT
            *
        FROM before_membership
        EXCEPT ALL
        SELECT
            *
        FROM saas.membership))
AND NOT EXISTS ((
        SELECT
            *
        FROM saas.organizations
        EXCEPT ALL
        SELECT
            *
        FROM before_organizations)
    UNION ALL (
        SELECT
            *
        FROM before_organizations
        EXCEPT ALL
        SELECT
            *
        FROM saas.organizations))
THEN 'PASS'
ELSE 'FAIL'
END AS test_result;

DROP TABLE before_subscriptions;

DROP TABLE before_seat_allocation;

DROP TABLE before_invitations;

DROP TABLE before_subscriptions_history;

DROP TABLE before_membership;

DROP TABLE before_organizations;

-- Case 7: total seat limit exceeded.
UPDATE split_request
SET
    seats_a = 31,
    seats_b = 20;

-- Story 8 split: expected REJECTED
SELECT
    7 AS case_number,
    CASE
        WHEN EXISTS (
            SELECT
                1
            FROM saas.subscriptions
            WHERE subscription_id = 1446
                AND status = 'active'
                AND number_of_seats = 50
        )
        AND (
            SELECT
                COUNT(*)
            FROM saas.seat_allocation
            WHERE subscription_id = 1446
                AND released_at IS NULL
        ) = 45
        AND NOT EXISTS (
            SELECT
                1
            FROM saas.subscriptions
            WHERE subscription_id IN (12000101, 12000102)
        )
        THEN 'PASS'
        ELSE 'FAIL'
    END AS test_result;

-- Case 8: organization seat limit exceeded.
UPDATE split_request
SET
    seats_a = 29,
    seats_b = 21;

-- Story 8 split: expected REJECTED
SELECT
    8 AS case_number,
    CASE
        WHEN EXISTS (
            SELECT
                1
            FROM saas.subscriptions
            WHERE subscription_id = 1446
                AND status = 'active'
                AND number_of_seats = 50
        )
        AND (
            SELECT
                COUNT(*)
            FROM saas.seat_allocation
            WHERE subscription_id = 1446
                AND released_at IS NULL
        ) = 45
        AND NOT EXISTS (
            SELECT
                1
            FROM saas.subscriptions
            WHERE subscription_id IN (12000101, 12000102)
        )
        THEN 'PASS'
        ELSE 'FAIL'
    END AS test_result;

-- Case 9: rollback after duplicate history error (23505)
UPDATE split_request
SET
    seats_a=30,
seats_b=20;

CREATE TEMP TABLE before_subscriptions AS
SELECT
    *
FROM saas.subscriptions;

CREATE TEMP TABLE before_seat_allocation AS
SELECT
    *
FROM saas.seat_allocation;

CREATE TEMP TABLE before_invitations AS
SELECT
    *
FROM saas.invitations;

CREATE TEMP TABLE before_subscriptions_history AS
SELECT
    *
FROM saas.subscriptions_history;

CREATE TEMP TABLE before_membership AS
SELECT
    *
FROM saas.membership;

CREATE TEMP TABLE before_organizations AS
SELECT
    *
FROM saas.organizations;

-- Subscription split from transactions.sql (BEGIN through final SELECT, without COMMIT).

INSERT INTO saas.subscriptions_history (history_id,
    subscription_id,
    old_seats,
    new_seats,
    old_version_id,
    new_version_id,
    changed_at,
    effective_from,
    old_status,
    new_status,
    change_reason)
SELECT
    12000100,
subscription_id,
number_of_seats,
number_of_seats,
version_id,
version_id,
TIMESTAMPTZ '2026-12-02 00:00:00+00',
TIMESTAMPTZ '2026-12-02 00:00:00+00',
'active',
'cancelled',
'Rollback test'
FROM saas.subscriptions
WHERE subscription_id=1446;

-- Separate statement after the error
ROLLBACK;

SELECT

    9 AS case_number,
CASE
WHEN NOT EXISTS ((
        SELECT
            *
        FROM saas.subscriptions
        EXCEPT ALL
        SELECT
            *
        FROM before_subscriptions)
    UNION ALL (
        SELECT
            *
        FROM before_subscriptions
        EXCEPT ALL
        SELECT
            *
        FROM saas.subscriptions))
AND NOT EXISTS ((
        SELECT
            *
        FROM saas.seat_allocation
        EXCEPT ALL
        SELECT
            *
        FROM before_seat_allocation)
    UNION ALL (
        SELECT
            *
        FROM before_seat_allocation
        EXCEPT ALL
        SELECT
            *
        FROM saas.seat_allocation))
AND NOT EXISTS ((
        SELECT
            *
        FROM saas.invitations
        EXCEPT ALL
        SELECT
            *
        FROM before_invitations)
    UNION ALL (
        SELECT
            *
        FROM before_invitations
        EXCEPT ALL
        SELECT
            *
        FROM saas.invitations))
AND NOT EXISTS ((
        SELECT
            *
        FROM saas.subscriptions_history
        EXCEPT ALL
        SELECT
            *
        FROM before_subscriptions_history)
    UNION ALL (
        SELECT
            *
        FROM before_subscriptions_history
        EXCEPT ALL
        SELECT
            *
        FROM saas.subscriptions_history))
AND NOT EXISTS ((
        SELECT
            *
        FROM saas.membership
        EXCEPT ALL
        SELECT
            *
        FROM before_membership)
    UNION ALL (
        SELECT
            *
        FROM before_membership
        EXCEPT ALL
        SELECT
            *
        FROM saas.membership))
AND NOT EXISTS ((
        SELECT
            *
        FROM saas.organizations
        EXCEPT ALL
        SELECT
            *
        FROM before_organizations)
    UNION ALL (
        SELECT
            *
        FROM before_organizations
        EXCEPT ALL
        SELECT
            *
        FROM saas.organizations))
THEN 'PASS'
ELSE 'FAIL'
END AS test_result;

DROP TABLE before_subscriptions;

DROP TABLE before_seat_allocation;

DROP TABLE before_invitations;

DROP TABLE before_subscriptions_history;

DROP TABLE before_membership;

DROP TABLE before_organizations;

-- Case 10: valid split.
-- Story 8 split with COMMIT: expected SUCCESS
SELECT
    10 AS case_number,
CASE
WHEN (
    SELECT
        status
    FROM saas.subscriptions
    WHERE subscription_id = 1446) = 'cancelled'
AND (
    SELECT
        COUNT(*)
    FROM saas.seat_allocation
    WHERE subscription_id = 1446
    AND released_at IS NULL) =0
AND (
    SELECT
        COUNT(*)
    FROM saas.seat_allocation
    WHERE subscription_id = 12000101
    AND released_at IS NULL) =30
AND (
    SELECT
        COUNT(*)
    FROM saas.seat_allocation
    WHERE subscription_id = 12000102
    AND released_at IS NULL) =15
AND (
    SELECT
        SUM (number_of_seats)
    FROM saas.subscriptions
    WHERE subscription_id IN (12000101,
        12000102)) =50
AND (
    SELECT
        COUNT(*)
    FROM saas.subscriptions
    WHERE subscription_id IN (12000101,
        12000102)
    AND status= 'split'
    AND version_id= (
        SELECT
            version_id
        FROM saas.subscriptions
        WHERE subscription_id=1446)
    AND ends_at=TIMESTAMPTZ '2026-12-03 00:00:00+00') =2
AND EXISTS (
    SELECT
        1
    FROM saas.invitations
    WHERE invitation_id = 13000002
    AND status = 'cancelled')
THEN 'PASS'
ELSE 'FAIL'
END AS test_result;

-- Case 11: renewal blocked.
CREATE TEMP TABLE before_subscriptions AS
SELECT
    *
FROM saas.subscriptions;

CREATE TEMP TABLE before_seat_allocation AS
SELECT
    *
FROM saas.seat_allocation;

CREATE TEMP TABLE before_invitations AS
SELECT
    *
FROM saas.invitations;

CREATE TEMP TABLE before_subscriptions_history AS
SELECT
    *
FROM saas.subscriptions_history;

CREATE TEMP TABLE before_membership AS
SELECT
    *
FROM saas.membership;

CREATE TEMP TABLE before_organizations AS
SELECT
    *
FROM saas.organizations;

-- Renewal transaction: expected zero rows
SELECT
    11 AS case_number,
CASE
WHEN NOT EXISTS ((
        SELECT
            *
        FROM saas.subscriptions
        EXCEPT ALL
        SELECT
            *
        FROM before_subscriptions)
    UNION ALL (
        SELECT
            *
        FROM before_subscriptions
        EXCEPT ALL
        SELECT
            *
        FROM saas.subscriptions))
AND NOT EXISTS ((
        SELECT
            *
        FROM saas.seat_allocation
        EXCEPT ALL
        SELECT
            *
        FROM before_seat_allocation)
    UNION ALL (
        SELECT
            *
        FROM before_seat_allocation
        EXCEPT ALL
        SELECT
            *
        FROM saas.seat_allocation))
AND NOT EXISTS ((
        SELECT
            *
        FROM saas.invitations
        EXCEPT ALL
        SELECT
            *
        FROM before_invitations)
    UNION ALL (
        SELECT
            *
        FROM before_invitations
        EXCEPT ALL
        SELECT
            *
        FROM saas.invitations))
AND NOT EXISTS ((
        SELECT
            *
        FROM saas.subscriptions_history
        EXCEPT ALL
        SELECT
            *
        FROM before_subscriptions_history)
    UNION ALL (
        SELECT
            *
        FROM before_subscriptions_history
        EXCEPT ALL
        SELECT
            *
        FROM saas.subscriptions_history))
AND NOT EXISTS ((
        SELECT
            *
        FROM saas.membership
        EXCEPT ALL
        SELECT
            *
        FROM before_membership)
    UNION ALL (
        SELECT
            *
        FROM before_membership
        EXCEPT ALL
        SELECT
            *
        FROM saas.membership))
AND NOT EXISTS ((
        SELECT
            *
        FROM saas.organizations
        EXCEPT ALL
        SELECT
            *
        FROM before_organizations)
    UNION ALL (
        SELECT
            *
        FROM before_organizations
        EXCEPT ALL
        SELECT
            *
        FROM saas.organizations))
THEN 'PASS'
ELSE 'FAIL'
END AS test_result;

DROP TABLE before_subscriptions;

DROP TABLE before_seat_allocation;

DROP TABLE before_invitations;

DROP TABLE before_subscriptions_history;

DROP TABLE before_membership;

DROP TABLE before_organizations;

