-- Story 1: Seat reassignment
BEGIN ISOLATION LEVEL READ COMMITTED;

SELECT subscription_id
FROM saas.subscriptions
WHERE subscription_id = 1674
FOR UPDATE;

SELECT member_id
FROM saas.membership
WHERE member_id IN (13873, 13877)
ORDER BY member_id
FOR UPDATE;

WITH eligible AS MATERIALIZED (
    SELECT s.subscription_id, m.member_id
    FROM saas.subscriptions AS s
    JOIN saas.membership AS m
        ON m.organization_id = s.organization_id
    WHERE s.subscription_id = 1674
        AND m.member_id = 13877
        AND s.status = 'active'
        AND s.group_id IS NULL
        AND s.starts_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00'
        AND (s.ends_at IS NULL OR s.ends_at > TIMESTAMPTZ '2026-12-02 00:00:00+00')
        AND m.joined_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00'
        AND m.left_at IS NULL
        AND NOT EXISTS (
            SELECT 1
            FROM saas.seat_allocation AS a
            WHERE a.subscription_id = s.subscription_id
                AND a.member_id IN (SELECT member_id FROM saas.membership WHERE user_id = m.user_id)
                AND a.released_at IS NULL
        )
        AND (
            SELECT COUNT(*)
            FROM saas.seat_allocation AS a
            WHERE a.subscription_id = s.subscription_id
                AND a.released_at IS NULL
        ) <= s.number_of_seats
        AND (
            SELECT COUNT(DISTINCT rm.user_id)
            FROM saas.seat_allocation AS a
            JOIN saas.membership AS rm ON rm.member_id = a.member_id
            WHERE a.subscription_id = s.subscription_id
                AND a.assigned_at >= TIMESTAMPTZ '2026-12-02 00:00:00+00' - INTERVAL '30 days'
                AND a.assigned_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00' 
        ) + CASE WHEN EXISTS (
            SELECT 1 FROM saas.seat_allocation AS a
            JOIN saas.membership AS rm ON rm.member_id = a.member_id
            WHERE a.subscription_id = s.subscription_id
            AND rm.user_id = m.user_id
            AND a.assigned_at >= TIMESTAMPTZ '2026-12-02 00:00:00+00' - INTERVAL '30 days'
            AND a.assigned_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00'
        ) THEN 0 ELSE 1 END <= s.rotation_limits
),
released AS (
    UPDATE saas.seat_allocation AS a
    SET released_at = TIMESTAMPTZ '2026-12-02 00:00:00+00'
    FROM saas.membership AS m
    WHERE a.allocation_id = 8079
        AND a.subscription_id = 1674
        AND a.member_id = 13873
        AND a.member_id = m.member_id
        AND m.left_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00'
        AND a.released_at IS NULL
        AND EXISTS (SELECT 1 FROM eligible)
    RETURNING a.allocation_id
),
invited AS (
    INSERT INTO saas.invitations (
        invitation_id, member_id, subscription_id,
        status, created_at, expires_at, accepted_at
    )
    SELECT
        990003, member_id, subscription_id,
        'accepted', TIMESTAMPTZ '2026-12-02 00:00:00+00', TIMESTAMPTZ '2026-12-02 00:00:00+00' + INTERVAL '7 day', TIMESTAMPTZ '2026-12-02 00:00:00+00'
    FROM eligible
    WHERE EXISTS (SELECT 1 FROM released)
    RETURNING invitation_id, member_id, subscription_id
),
allocated AS (
    INSERT INTO saas.seat_allocation (
        allocation_id, subscription_id, member_id,
        invitation_id, assigned_at
    )
    SELECT
        990003, subscription_id, member_id,
        invitation_id, TIMESTAMPTZ '2026-12-02 00:00:00+00'
    FROM invited
    RETURNING allocation_id
)
SELECT
    CASE
        WHEN EXISTS (SELECT 1 FROM allocated)
        THEN 'SUCCESS'
        ELSE 'REJECTED'
    END AS result,
    (SELECT COUNT(*) FROM released) AS seats_released,
    (SELECT COUNT(*) FROM allocated) AS seats_assigned;
COMMIT;


-- Story 2: Downgrade
BEGIN ISOLATION LEVEL READ COMMITTED;

SELECT subscription_id
FROM saas.subscriptions
WHERE subscription_id = 1710
FOR UPDATE;

WITH eligible AS MATERIALIZED (
    SELECT s.subscription_id, s.number_of_seats, s.version_id, s.status
    FROM saas.subscriptions AS s
    WHERE s.subscription_id = 1710
        AND s.status = 'active'
        AND s.group_id IS NULL
        AND s.starts_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00'
        AND (s.ends_at IS NULL OR s.ends_at > TIMESTAMPTZ '2026-12-02 00:00:00+00')
        AND s.number_of_seats = 15
        AND (SELECT COUNT(*) FROM saas.seat_allocation AS a
             WHERE a.subscription_id = s.subscription_id
                 AND a.released_at IS NULL
                 AND a.allocation_id IN (8607, 8608, 8609, 8610, 8611)) = 5
        AND (
            SELECT COUNT(*)
            FROM saas.seat_allocation AS a
            WHERE a.subscription_id = s.subscription_id
                AND a.released_at IS NULL
        ) - 5 <= 10
        AND (
            SELECT COUNT(DISTINCT rm.user_id)
            FROM saas.seat_allocation AS a
            JOIN saas.membership AS rm ON rm.member_id = a.member_id
            WHERE a.subscription_id = s.subscription_id
                AND a.assigned_at >= TIMESTAMPTZ '2026-12-02 00:00:00+00' - INTERVAL '30 days'
                AND a.assigned_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00' 
        ) <= 30
),
released AS (
    UPDATE saas.seat_allocation AS a
    SET released_at = TIMESTAMPTZ '2026-12-02 00:00:00+00'
    WHERE a.subscription_id = 1710
        AND a.allocation_id IN (8607, 8608, 8609, 8610, 8611)
        AND a.released_at IS NULL
        AND EXISTS (SELECT 1 FROM eligible)
    RETURNING allocation_id
),
changed AS (
    UPDATE saas.subscriptions AS s
    SET number_of_seats = 10, rotation_limits = 30
    FROM eligible AS e
    WHERE s.subscription_id = e.subscription_id
        AND (SELECT COUNT(*) FROM released) = 5
    RETURNING s.subscription_id, e.number_of_seats AS old_seats,
        s.number_of_seats AS new_seats, s.version_id, s.status
),
recorded AS (
    INSERT INTO saas.subscriptions_history (
        history_id, subscription_id, old_seats, new_seats,
        old_version_id, new_version_id, changed_at, effective_from,
        old_status, new_status, change_reason
    )
    SELECT 990001, subscription_id, old_seats, new_seats, version_id, version_id, TIMESTAMPTZ '2026-12-02 00:00:00+00', TIMESTAMPTZ '2026-12-02 00:00:00+00', status, status,
        'Subscription downgrade'
    FROM changed
    RETURNING history_id
)
SELECT
    CASE
        WHEN (SELECT COUNT(*) FROM released) = 5 AND EXISTS (SELECT 1 FROM changed) AND EXISTS (SELECT 1 FROM recorded)
        THEN 'SUCCESS'
        ELSE 'REJECTED'
    END AS result,
    (SELECT COUNT(*) FROM released) AS seats_released,
    (SELECT COUNT(*) FROM changed) AS subscriptions_updated,
    (SELECT COUNT(*) FROM recorded) AS history_records;
COMMIT;


-- Story 3: Upgrade
BEGIN ISOLATION LEVEL READ COMMITTED;

SELECT subscription_id
FROM saas.subscriptions
WHERE subscription_id = 1778
FOR UPDATE;

SELECT member_id
FROM saas.membership
WHERE member_id IN (16991, 16998, 17003, 17009, 17013)
ORDER BY member_id
FOR UPDATE;

WITH old_state AS MATERIALIZED (
    SELECT subscription_id, number_of_seats, version_id, status
    FROM saas.subscriptions
    WHERE subscription_id = 1778
),
eligible AS MATERIALIZED (
    SELECT s.subscription_id, m.member_id
    FROM saas.subscriptions AS s
    JOIN saas.membership AS m
        ON m.organization_id = s.organization_id
    WHERE s.subscription_id = 1778
        AND m.member_id IN (16991, 16998, 17003, 17009, 17013)
        AND s.status = 'active'
        AND s.group_id IS NULL
        AND s.starts_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00'
        AND (s.ends_at IS NULL OR s.ends_at > TIMESTAMPTZ '2026-12-02 00:00:00+00')
        AND m.joined_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00'
        AND m.left_at IS NULL
        AND NOT EXISTS (
            SELECT 1
            FROM saas.seat_allocation AS a
            WHERE a.subscription_id = s.subscription_id
                AND a.member_id IN (SELECT member_id FROM saas.membership WHERE user_id = m.user_id)
                AND a.released_at IS NULL
        )
        AND (
            SELECT COUNT(*)
            FROM saas.seat_allocation AS a
            WHERE a.subscription_id = s.subscription_id
                AND a.released_at IS NULL
        ) + 5 <= 15
        AND (
            SELECT COUNT(*)
            FROM (
                SELECT rm.user_id
                FROM saas.seat_allocation AS a
                JOIN saas.membership AS rm ON rm.member_id = a.member_id
                WHERE a.subscription_id = s.subscription_id
                AND a.assigned_at >= TIMESTAMPTZ '2026-12-02 00:00:00+00' - INTERVAL '30 days'
                AND a.assigned_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00'
                UNION
                SELECT user_id
                FROM saas.membership
                WHERE member_id IN (16991, 16998, 17003, 17009, 17013)
            ) AS recent_users
        ) <= GREATEST(s.rotation_limits, 23)
        AND s.number_of_seats = 10
        AND s.group_id IS NULL
),
changed AS (
    UPDATE saas.subscriptions AS s
    SET number_of_seats = 15,
        rotation_limits = GREATEST(rotation_limits, 23)
    WHERE s.subscription_id = 1778
        AND (SELECT COUNT(*) FROM eligible) = 5
        AND (SELECT COUNT(DISTINCT m.user_id)
             FROM eligible AS e
             JOIN saas.membership AS m ON m.member_id = e.member_id) = 5
    RETURNING s.subscription_id, s.number_of_seats, s.version_id, s.status
),
recorded AS (
    INSERT INTO saas.subscriptions_history (
        history_id, subscription_id, old_seats, new_seats,
        old_version_id, new_version_id, changed_at, effective_from,
        old_status, new_status, change_reason
    )
    SELECT 990002, c.subscription_id, o.number_of_seats, c.number_of_seats,
        o.version_id, c.version_id, TIMESTAMPTZ '2026-12-02 00:00:00+00', TIMESTAMPTZ '2026-12-02 00:00:00+00', o.status, c.status,
        'Subscription upgrade'
    FROM changed AS c
    JOIN old_state AS o ON o.subscription_id = c.subscription_id
    RETURNING subscription_id
),
invited AS (
    INSERT INTO saas.invitations (
        invitation_id, member_id, subscription_id,
        status, created_at, expires_at, accepted_at
    )
    SELECT
        900000 + member_id, member_id, subscription_id,
        'accepted', TIMESTAMPTZ '2026-12-02 00:00:00+00', TIMESTAMPTZ '2026-12-02 00:00:00+00' + INTERVAL '1 day', TIMESTAMPTZ '2026-12-02 00:00:00+00'
    FROM eligible
    WHERE EXISTS (SELECT 1 FROM recorded)
    RETURNING invitation_id, member_id, subscription_id
),
allocated AS (
    INSERT INTO saas.seat_allocation (
        allocation_id, subscription_id, member_id,
        invitation_id, assigned_at
    )
    SELECT
        invitation_id, subscription_id, member_id,
        invitation_id, TIMESTAMPTZ '2026-12-02 00:00:00+00'
    FROM invited
    RETURNING allocation_id
)
SELECT
    CASE
        WHEN (SELECT COUNT(*) FROM allocated) = 5
        THEN 'SUCCESS'
        ELSE 'REJECTED'
    END AS result,
    (SELECT COUNT(*) FROM changed) AS subscriptions_updated,
    (SELECT COUNT(*) FROM recorded) AS history_records,
    (SELECT COUNT(*) FROM invited) AS invitations_created,
    (SELECT COUNT(*) FROM allocated) AS seats_assigned;
COMMIT;

-- Story 4: membership in another organization.
BEGIN;

INSERT INTO saas.membership (member_id, user_id, organization_id, role, joined_at)
SELECT 13000001, u.user_id, o.organization_id, 'employee', TIMESTAMPTZ '2026-12-02 00:00:00+00'
FROM saas.users AS u
CROSS JOIN saas.organizations AS o
WHERE u.user_id = 13877
AND o.organization_id = 266
AND o.active
AND NOT EXISTS (
    SELECT 1
    FROM saas.membership AS m
    WHERE m.user_id = u.user_id
    AND m.organization_id = o.organization_id
    AND m.left_at IS NULL
)
RETURNING member_id, user_id, organization_id;

COMMIT;

-- Story 5: new VIP plan version.
BEGIN;

INSERT INTO saas.plan_version (version_id, description, plan, price_per_seat, period, valid_from)
VALUES (13000001, 'Custom VIP terms', 'VIP', 100, 'monthly', TIMESTAMPTZ '2026-12-02 00:00:00+00')
RETURNING version_id, plan, price_per_seat;

COMMIT;

-- Story 6: payment missed (Cases 3 and 4).
BEGIN ISOLATION LEVEL READ COMMITTED;

SELECT

    subscription_id
FROM saas.subscriptions
WHERE subscription_id = 1854
FOR UPDATE;

WITH paused AS (
    UPDATE saas.subscriptions
    SET
        status = 'paused'
    WHERE subscription_id = 1854
    AND status = 'active'
    RETURNING
    subscription_id,
    version_id,
    number_of_seats),
released AS (
    UPDATE saas.seat_allocation AS a
    SET
        released_at = TIMESTAMPTZ '2026-12-02 00:00:00+00'
    FROM paused AS s
    WHERE a.subscription_id = s.subscription_id
    AND a.released_at IS NULL
    RETURNING
    a.allocation_id),
cancelled_invites AS (
    UPDATE saas.invitations AS i
    SET
        status = 'cancelled'
    FROM paused AS s
    WHERE i.subscription_id = s.subscription_id
    AND i.status = 'pending'
    RETURNING
    i.invitation_id),
history AS (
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
        12000001,
    subscription_id,
    number_of_seats,
    number_of_seats,
    version_id,
    version_id,
    TIMESTAMPTZ '2026-12-02 00:00:00+00',
    TIMESTAMPTZ '2026-12-02 00:00:00+00',
    'active',
    'paused',
    'Payment missed'
    FROM paused
    RETURNING
    history_id)
SELECT
    (
    SELECT
        COUNT(*)
    FROM paused) AS subscriptions_paused,
(
    SELECT
        COUNT(*)
    FROM released) AS seats_released,
(
    SELECT
        COUNT(*)
    FROM history) AS history_records;

COMMIT;

-- Seat assignment (requires request)
-- Split seats can be assigned until the paid period ends.
-- Excess rotation on split is rejected without changing its status.
-- Split cannot be renewed or paused by these operations.
BEGIN ISOLATION LEVEL READ COMMITTED;

SELECT

    s.subscription_id
FROM saas.subscriptions AS s
JOIN request AS r
ON r.subscription_id = s.subscription_id
FOR UPDATE OF s;

SELECT

    m.member_id
FROM saas.membership AS m
JOIN request AS r
ON r.member_id = m.member_id
FOR UPDATE OF m;

WITH eligible AS MATERIALIZED (
    SELECT
        s.*,
    m.member_id,
    m.user_id,
    r.new_id
    FROM request AS r
    JOIN saas.subscriptions AS s
    ON s.subscription_id = r.subscription_id
    JOIN saas.membership AS m
    ON m.member_id = r.member_id
    WHERE s.status IN ('active',
        'split')
    AND s.starts_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00'
    AND (s.ends_at IS NULL
        OR s.ends_at > TIMESTAMPTZ '2026-12-02 00:00:00+00')
    AND m.organization_id = s.organization_id
    AND m.joined_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00'
    AND (m.left_at IS NULL
        OR m.left_at > TIMESTAMPTZ '2026-12-02 00:00:00+00')
    AND NOT EXISTS (
        SELECT
            1
        FROM saas.seat_allocation AS a
        JOIN saas.membership AS x
        ON x.member_id = a.member_id
        WHERE a.subscription_id = s.subscription_id
        AND x.user_id = m.user_id
        AND a.released_at IS NULL)),
recent AS MATERIALIZED (
    SELECT
        DISTINCT
    m.user_id
    FROM saas.seat_allocation AS a
    JOIN saas.membership AS m
    ON m.member_id = a.member_id
    JOIN eligible AS e
    ON e.subscription_id = a.subscription_id
    WHERE a.assigned_at >= TIMESTAMPTZ '2026-12-02 00:00:00+00' - INTERVAL '30 days'
    AND a.assigned_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00'),
checked AS MATERIALIZED (
    SELECT
        e.*,
    (
        SELECT
            COUNT(*)
        FROM recent) + CASE
    WHEN EXISTS (
        SELECT
            1
        FROM recent
        WHERE user_id = e.user_id)
    THEN 0
    ELSE 1
    END AS projected_users
    FROM eligible AS e),
reviewed AS (
    UPDATE saas.subscriptions AS s
    SET
        status = 'under_review'
    FROM checked AS c
    WHERE s.subscription_id = c.subscription_id
    AND c.projected_users > c.rotation_limits
    AND c.status = 'active'
    RETURNING
    s.subscription_id,
    s.version_id,
    s.number_of_seats,
    c.new_id,
    c.status AS old_status),
history AS (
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
        new_id,
    subscription_id,
    number_of_seats,
    number_of_seats,
    version_id,
    version_id,
    TIMESTAMPTZ '2026-12-02 00:00:00+00',
    TIMESTAMPTZ '2026-12-02 00:00:00+00',
    old_status,
    'under_review',
    'Rotation limit exceeded'
    FROM reviewed
    RETURNING
    history_id),
ready AS MATERIALIZED (
    SELECT
        c.*,
        (
            SELECT
                i.invitation_id
            FROM saas.invitations AS i
            WHERE i.member_id = c.member_id
                AND i.subscription_id = c.subscription_id
                AND i.status = 'pending'
                AND i.created_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00'
                AND i.expires_at > TIMESTAMPTZ '2026-12-02 00:00:00+00'
            ORDER BY i.invitation_id
            LIMIT 1
        ) AS pending_id
    FROM checked AS c
    WHERE projected_users <= rotation_limits
        AND (
            SELECT
                COUNT(*)
            FROM saas.seat_allocation AS a
            WHERE a.subscription_id = c.subscription_id
                AND a.released_at IS NULL
        ) < number_of_seats
), accepted AS (
    UPDATE saas.invitations AS i
    SET
        status = 'accepted',
        accepted_at = TIMESTAMPTZ '2026-12-02 00:00:00+00'
    FROM ready AS r
    WHERE i.invitation_id = r.pending_id
    RETURNING
        i.invitation_id,
        i.member_id,
        i.subscription_id
), invited AS (
    INSERT INTO saas.invitations (
        invitation_id,
        member_id,
        subscription_id,
        status,
        created_at,
        expires_at,
        accepted_at
    )
    SELECT
        new_id,
        member_id,
        subscription_id,
        'accepted',
        TIMESTAMPTZ '2026-12-02 00:00:00+00',
        TIMESTAMPTZ '2026-12-03 00:00:00+00',
        TIMESTAMPTZ '2026-12-02 00:00:00+00'
    FROM ready
    WHERE pending_id IS NULL
    RETURNING
        invitation_id,
        member_id,
        subscription_id
), chosen AS (
    SELECT
        *
    FROM accepted
    UNION ALL
    SELECT
        *
    FROM invited
), allocated AS (
    INSERT INTO saas.seat_allocation (allocation_id,
        subscription_id,
        member_id,
        invitation_id,
        assigned_at)
    SELECT
        r.new_id,
    i.subscription_id,
    i.member_id,
    i.invitation_id,
    TIMESTAMPTZ '2026-12-02 00:00:00+00'
    FROM chosen AS i
    JOIN ready AS r
    ON r.member_id = i.member_id
    AND r.subscription_id = i.subscription_id
    RETURNING
    allocation_id)
SELECT
    CASE
WHEN EXISTS (
    SELECT
        1
    FROM reviewed)
THEN 'UNDER_REVIEW'
WHEN EXISTS (
    SELECT
        1
    FROM allocated)
THEN 'SUCCESS'
ELSE 'REJECTED'
END AS result,
(
    SELECT
        COUNT(*)
    FROM allocated) AS seats_assigned,
(
    SELECT
        COUNT(*)
    FROM history) AS history_records;

COMMIT;

-- Story 8: Subscription split (requires split_request and split_members)
BEGIN ISOLATION LEVEL READ COMMITTED;

SELECT

    subscription_id
FROM saas.subscriptions
WHERE subscription_id = 1446
FOR UPDATE;

SELECT

    member_id
FROM saas.membership
WHERE organization_id = 2
ORDER BY member_id
FOR UPDATE;

WITH source AS MATERIALIZED (
    SELECT
        s.*
    FROM saas.subscriptions AS s
    CROSS JOIN split_request AS r
    WHERE s.subscription_id = 1446
    AND s.status = 'active'
    AND s.group_id IS NULL
    AND s.ends_at > TIMESTAMPTZ '2026-12-02 00:00:00+00'
    AND s.starts_at < TIMESTAMPTZ '2026-12-02 00:00:00+00'
    AND r.seats_a > 0
    AND r.seats_b > 0
    AND r.seats_a + r.seats_b <= s.number_of_seats
    AND (
        SELECT
            COUNT(*)
        FROM split_members
        WHERE had_seat
        AND target_org = 12000101) <= r.seats_a
    AND (
        SELECT
            COUNT(*)
        FROM split_members
        WHERE had_seat
        AND target_org = 12000102) <= r.seats_b
    AND NOT EXISTS (
        SELECT
            1
        FROM split_members AS x
        LEFT JOIN saas.membership AS m
        ON m.member_id = x.member_id
        WHERE m.member_id IS NULL
        OR m.organization_id <> s.organization_id
        OR m.left_at IS NOT NULL
        OR x.target_org NOT IN (12000101,
            12000102)
        OR x.had_seat <> EXISTS (
            SELECT
                1
            FROM saas.seat_allocation AS a
            WHERE a.subscription_id = s.subscription_id
            AND a.member_id = x.member_id
            AND a.released_at IS NULL))
    AND NOT EXISTS (
        SELECT 1
        FROM saas.membership AS m
        WHERE m.organization_id = s.organization_id
        AND m.joined_at <= TIMESTAMPTZ '2026-12-02 00:00:00+00'
        AND m.left_at IS NULL
        AND NOT EXISTS (
            SELECT 1
            FROM split_members AS x
            WHERE x.member_id = m.member_id
        )
    )
    AND NOT EXISTS (
        SELECT a.member_id
        FROM saas.seat_allocation AS a
        WHERE a.subscription_id = s.subscription_id
        AND a.released_at IS NULL
        GROUP BY a.member_id
        HAVING COUNT(*) > 1
    )
    AND NOT EXISTS (
        SELECT
            1
        FROM saas.seat_allocation AS a
        WHERE a.subscription_id = s.subscription_id
        AND a.released_at IS NULL
        AND NOT EXISTS (
            SELECT
                1
            FROM split_members AS m
            WHERE m.member_id = a.member_id
            AND m.had_seat))),
closed AS (
    UPDATE saas.subscriptions AS s
    SET
        status = 'cancelled',
    ends_at = TIMESTAMPTZ '2026-12-02 00:00:00+00'
    FROM source AS x
    WHERE s.subscription_id = x.subscription_id
    RETURNING
    s.subscription_id),
orgs AS (
    INSERT INTO saas.organizations (organization_id,
        name,
        contact_email,
        active)
    SELECT
        v.id,
    o.name || v.suffix,
    v.email,
    true
    FROM source AS s
    JOIN saas.organizations AS o
    ON o.organization_id = s.organization_id
    CROSS JOIN (
        VALUES
        (12000101,
            ' A',
            'split-a@example.invalid'),
        (12000102,
            ' B',
            'split-b@example.invalid')) AS v (id,
        suffix,
        email)
    WHERE EXISTS (
        SELECT
            1
        FROM closed)
    RETURNING
    organization_id),
subs AS (
    INSERT INTO saas.subscriptions (subscription_id,
        organization_id,
        version_id,
        number_of_seats,
        rotation_limits,
        starts_at,
        ends_at,
        status)
    SELECT
        o.organization_id,
    o.organization_id,
    s.version_id,
    CASE
    WHEN o.organization_id = 12000101
    THEN r.seats_a
    ELSE r.seats_b
    END,
    3 * CASE
    WHEN o.organization_id = 12000101
    THEN r.seats_a
    ELSE r.seats_b
    END,
    TIMESTAMPTZ '2026-12-02 00:00:00+00',
    s.ends_at,
    'split'
    FROM orgs AS o
    CROSS JOIN source AS s
    CROSS JOIN split_request AS r
    RETURNING
    subscription_id,
    organization_id),
ended_members AS (
    UPDATE saas.membership AS m
    SET
        left_at = TIMESTAMPTZ '2026-12-02 00:00:00+00'
    FROM split_members AS x
    WHERE m.member_id = x.member_id
    AND EXISTS (
        SELECT
            1
        FROM subs)
    RETURNING
    m.member_id,
    m.user_id,
    m.role),
new_members AS (
    INSERT INTO saas.membership (member_id,
        user_id,
        organization_id,
        role,
        joined_at)
    SELECT
        11000000 + m.member_id,
    m.user_id,
    x.target_org,
    m.role,
    TIMESTAMPTZ '2026-12-02 00:00:00+00'
    FROM ended_members AS m
    JOIN split_members AS x
    ON x.member_id = m.member_id
    JOIN orgs AS o
    ON o.organization_id = x.target_org
    RETURNING
    member_id,
    organization_id),
released AS (
    UPDATE saas.seat_allocation AS a
    SET
        released_at = TIMESTAMPTZ '2026-12-02 00:00:00+00'
    WHERE a.subscription_id = 1446
    AND a.released_at IS NULL
    AND EXISTS (
        SELECT
            1
        FROM subs)
    RETURNING
    a.member_id),
cancelled_invites AS (
    UPDATE saas.invitations
    SET
        status = 'cancelled'
    WHERE subscription_id = 1446
    AND status = 'pending'
    AND EXISTS (
        SELECT
            1
        FROM subs)
    RETURNING
    invitation_id),
invited AS (
    INSERT INTO saas.invitations (invitation_id,
        member_id,
        subscription_id,
        status,
        created_at,
        expires_at,
        accepted_at)
    SELECT
        n.member_id,
    n.member_id,
    s.subscription_id,
    'accepted',
    TIMESTAMPTZ '2026-12-02 00:00:00+00',
    TIMESTAMPTZ '2026-12-02 00:00:00+00' + INTERVAL '1 day',
    TIMESTAMPTZ '2026-12-02 00:00:00+00'
    FROM new_members AS n
    JOIN subs AS s
    ON s.organization_id = n.organization_id
    JOIN released AS a
    ON n.member_id = 11000000 + a.member_id
    RETURNING
    invitation_id,
    member_id,
    subscription_id),
allocated AS (
    INSERT INTO saas.seat_allocation (allocation_id,
        subscription_id,
        member_id,
        invitation_id,
        assigned_at)
    SELECT
        invitation_id,
    subscription_id,
    member_id,
    invitation_id,
    TIMESTAMPTZ '2026-12-02 00:00:00+00'
    FROM invited
    RETURNING
    allocation_id),
history AS (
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
    'Split into two organizations'
    FROM source
    UNION ALL
    SELECT
        n.subscription_id,
    n.subscription_id,
    NULL,
    CASE
    WHEN n.organization_id = 12000101
    THEN r.seats_a
    ELSE r.seats_b
    END,
    s.version_id,
    s.version_id,
    TIMESTAMPTZ '2026-12-02 00:00:00+00',
    TIMESTAMPTZ '2026-12-02 00:00:00+00',
    NULL,
    'split',
    'Created by split'
    FROM subs AS n
    CROSS JOIN source AS s
    CROSS JOIN split_request AS r
    RETURNING
    history_id)
SELECT
    CASE
WHEN EXISTS (
    SELECT
        1
    FROM closed)
THEN 'SUCCESS'
ELSE 'REJECTED'
END AS result,
(
    SELECT
        COUNT(*)
    FROM subs) AS new_subscriptions,
(
    SELECT
        COUNT(*)
    FROM released) AS released_seats,
(
    SELECT
        COUNT(*)
    FROM allocated) AS transferred_seats,
(
    SELECT
        COUNT(*)
    FROM history) AS history_records;

COMMIT;

-- Case 11: renewal of a split subscription.
BEGIN ISOLATION LEVEL READ COMMITTED;

SELECT

    subscription_id
FROM saas.subscriptions
WHERE subscription_id = 12000101
FOR UPDATE;

UPDATE saas.subscriptions
SET
    ends_at = ends_at + INTERVAL '1 year'
WHERE subscription_id = 12000101
AND status = 'active'
AND ends_at > TIMESTAMPTZ '2026-12-02 00:00:00+00'
RETURNING
subscription_id,
ends_at;

COMMIT;

