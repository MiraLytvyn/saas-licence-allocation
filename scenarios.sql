---------------------------------SCENARIO 1----------------------------------------------------------
--Очищення даних після роботи
--DELETE FROM saas.seat_allocation      WHERE allocation_id   BETWEEN 30000 AND 40000;
--DELETE FROM saas.subscriptions_history WHERE history_id     BETWEEN 30000 AND 40000;
--DELETE FROM saas.subscriptions        WHERE subscription_id BETWEEN 30000 AND 40000;
--Компанія один, яка мала до цього підписку, але скасувала, оформлює базову підписку на цей рік на 4 місця і ліміт розприділення 8
INSERT INTO saas.subscriptions (subscription_id, organization_id, version_id, number_of_seats,
   rotation_limits, starts_at, status)
VALUES (30010, 1, 3, 4, 8, TIMESTAMPTZ '2026-12-02 12:00:00+00' - INTERVAL '30 days', 'active');

--Двоє працівників вже мають місця на цій підписці, без запрошень
INSERT INTO saas.seat_allocation (allocation_id, subscription_id, member_id, assigned_at)
VALUES (30001, 30010, 2, TIMESTAMPTZ '2026-12-02 12:00:00+00' - INTERVAL '20 days'),
(30002, 30010, 3, TIMESTAMPTZ '2026-12-02 12:00:00+00' - INTERVAL '20 days');

--Початково отримуємо, що куплено 4 місця, використовуються 2 і вільних 2
SELECT s.subscription_id, s.number_of_seats AS bought, COUNT(a.allocation_id) AS used,
	   s.number_of_seats - COUNT(a.allocation_id) AS free_seats
FROM saas.subscriptions AS s
LEFT JOIN saas.seat_allocation AS a ON s.subscription_id=a.subscription_id
WHERE s.subscription_id=30010
GROUP BY s.subscription_id;

--Адміністратор створює запрошення для працівника 3
INSERT INTO saas.invitations (invitation_id, member_id, subscription_id, status, created_at, expires_at)
VALUES (30001, 4, 30010, 'pending', TIMESTAMPTZ '2026-12-02 12:00:00+00', TIMESTAMPTZ '2026-12-02 12:00:00+00' + INTERVAL '7 days');

--Працівник 3 приймає запрошення
UPDATE saas.invitations
SET status='accepted', accepted_at=TIMESTAMPTZ '2026-12-02 12:00:00+00'
WHERE invitation_id=30001;

--Адміністратор виділяє місце за цим прийнятим запрошенням
INSERT INTO saas.seat_allocation (allocation_id, subscription_id, member_id, invitation_id, assigned_at)
VALUES (30003, 30010, 4, 30001, TIMESTAMPTZ '2026-12-02 12:00:00+00')

--Отримуємо, що тепер куплено 4 місця, зайнято 3 та вільне 1
SELECT s.subscription_id, s.number_of_seats AS bought, COUNT(a.allocation_id) AS used,
	   s.number_of_seats - COUNT(a.allocation_id) AS free_seats
FROM saas.subscriptions AS s
LEFT JOIN saas.seat_allocation AS a ON s.subscription_id=a.subscription_id
WHERE s.subscription_id=30010
GROUP BY s.subscription_id;

--Додаткова перевірка
SELECT i.invitation_id, i.status, i.accepted_at, a.allocation_id, a.member_id, a.assigned_at
FROM saas.invitations AS i
JOIN saas.seat_allocation AS a ON a.invitation_id = i.invitation_id
WHERE i.invitation_id=30001

------------------------------------SCENARIO 2---------------------------------------------
--Компанія 5, яка не має підписки, купує Advanced місяць тому на 5 людей із лімітом розприділення 10
INSERT INTO saas.subscriptions (subscription_id, organization_id, version_id, number_of_seats,
   rotation_limits, starts_at, status)
VALUES (30011, 5, 6, 5, 10, TIMESTAMPTZ '2026-12-02 12:00:00+00'-INTERVAL '30 days', 'active');

--Місця підписки надаються 4 працівникам компанії
INSERT INTO saas.seat_allocation (allocation_id, subscription_id, member_id, assigned_at)
VALUES (30011, 30011, 402, TIMESTAMPTZ '2026-12-02 12:00:00+00'-INTERVAL '30 days'),
       (30012, 30011, 403, TIMESTAMPTZ '2026-12-02 12:00:00+00'-INTERVAL '30 days'),
	   (30013, 30011, 404, TIMESTAMPTZ '2026-12-02 12:00:00+00'-INTERVAL '30 days'),
	   (30014, 30011, 405, TIMESTAMPTZ '2026-12-02 12:00:00+00'-INTERVAL '30 days');

--Початкова перевірка, що показує status 'active', куплених місць 5, зайнятих місць 4 та вільних 1
SELECT s.subscription_id, s.status, s.number_of_seats AS bought, COUNT(a.allocation_id) AS used,
	   s.number_of_seats - COUNT(a.allocation_id) AS free_seats
FROM saas.subscriptions AS s
LEFT JOIN saas.seat_allocation AS a ON s.subscription_id=a.subscription_id
WHERE s.subscription_id=30011
GROUP BY s.subscription_id;

--З файлу transactions.sql вставляється код, для позначення неоплати підписки компанією 5
BEGIN ISOLATION LEVEL READ COMMITTED;

SELECT subscription_id
FROM saas.subscriptions
WHERE subscription_id = 30011
FOR UPDATE;

WITH paused AS (
    UPDATE saas.subscriptions
    SET status = 'paused'
    WHERE subscription_id = 30011
    AND status = 'active'
    RETURNING
    subscription_id,
    version_id,
    number_of_seats),
released AS (
    UPDATE saas.seat_allocation AS a
    SET released_at = TIMESTAMPTZ '2026-12-06 00:00:00+00'
    FROM paused AS s
    WHERE a.subscription_id = s.subscription_id
    AND a.released_at IS NULL
    RETURNING
    a.allocation_id),
cancelled_invites AS (
    UPDATE saas.invitations AS i
    SET status = 'cancelled'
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
    TIMESTAMPTZ '2026-12-06 00:00:00+00',
    TIMESTAMPTZ '2026-12-06 00:00:00+00',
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

--Перевірка: очікується status 'paused', зайнятих місць 0, новий 1 рядок в історії
SELECT s.subscription_id, s.status, COUNT(a.allocation_id) AS used,
	   (SELECT COUNT(*) FROM saas.subscriptions_history WHERE s.subscription_id=30011 AND new_status='paused')
FROM saas.subscriptions AS s
LEFT JOIN saas.seat_allocation AS a ON s.subscription_id=a.subscription_id AND a.released_at IS NULL
WHERE s.subscription_id=30011
GROUP BY s.subscription_id;

--Запит адміністратора на призначення місця новому працівнику(код з transactions.sql)
DROP TABLE IF EXISTS request;
CREATE TEMP TABLE request(subscription_id integer, member_id integer, new_id integer);
INSERT INTO request VALUES(30011, 406, 30100);

BEGIN ISOLATION LEVEL READ COMMITTED;

SELECT s.subscription_id
FROM saas.subscriptions AS s
JOIN request AS r
ON r.subscription_id = s.subscription_id
FOR UPDATE OF s;

SELECT m.member_id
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
    AND s.starts_at <= TIMESTAMPTZ '2026-12-06 00:00:00+00'
    AND (s.ends_at IS NULL
        OR s.ends_at > TIMESTAMPTZ '2026-12-06 00:00:00+00')
    AND m.organization_id = s.organization_id
    AND m.joined_at <= TIMESTAMPTZ '2026-12-06 00:00:00+00'
    AND (m.left_at IS NULL
        OR m.left_at > TIMESTAMPTZ '2026-12-06 00:00:00+00')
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
    WHERE a.assigned_at >= TIMESTAMPTZ '2026-12-06 00:00:00+00' - INTERVAL '30 days'
    AND a.assigned_at <= TIMESTAMPTZ '2026-12-06 00:00:00+00'),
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
    TIMESTAMPTZ '2026-12-06 00:00:00+00',
    TIMESTAMPTZ '2026-12-06 00:00:00+00',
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
                AND i.created_at <= TIMESTAMPTZ '2026-12-06 00:00:00+00'
                AND i.expires_at > TIMESTAMPTZ '2026-12-06 00:00:00+00'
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
        accepted_at = TIMESTAMPTZ '2026-12-06 00:00:00+00'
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
        TIMESTAMPTZ '2026-12-06 00:00:00+00',
        TIMESTAMPTZ '2026-12-07 00:00:00+00',
        TIMESTAMPTZ '2026-12-06 00:00:00+00'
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
    TIMESTAMPTZ '2026-12-06 00:00:00+00'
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

--Як результат, очікується 0 нових рядків в таблиці seat_allocation та 0 зайнятих місць, що означає, що через неоплату підписки місце новому працівнику було успішно не надане
SELECT (SELECT COUNT(*) FROM saas.seat_allocation WHERE allocation_id = 30100) AS new_rows,
       (SELECT COUNT(*) FROM saas.seat_allocation WHERE allocation_id = 30011 AND released_at IS NULL) AS used;


------------------------------------SCENARIO 3---------------------------------------------
--Компанія 7 купила місяць тому від останньої дати підписку на 10 місць із ротацією 30
INSERT INTO saas.subscriptions (subscription_id, organization_id, version_id, number_of_seats,
   rotation_limits, starts_at, status)
VALUES (30012, 7, 6, 10, 30, TIMESTAMPTZ '2026-12-02 12:00:00+00'-INTERVAL '30 days', 'active');
--За місяць 30 унікальних працівників отримали місце на підписку
INSERT INTO saas.seat_allocation
  (allocation_id, subscription_id, member_id, assigned_at, released_at)
SELECT 31000 + member_id, 30012, member_id,
       TIMESTAMPTZ '2026-11-02 12:00:00+00' + (member_id - 602) * INTERVAL '20 hours',
       TIMESTAMPTZ '2026-11-02 12:00:00+00' + (member_id - 602) * INTERVAL '20 hours' + INTERVAL '1 day'
FROM saas.membership
WHERE organization_id = 7
AND role = 'employee'
AND left_at IS NULL
ORDER BY member_id
LIMIT 30;

--Спочатку очікуємо статус 'active', 30 унікальних працівників
SELECT s.status, s.number_of_seats, s.rotation_limits, COUNT(DISTINCT a.member_id) AS unique_workers
FROM saas.subscriptions AS s
JOIN saas.seat_allocation AS a ON a.subscription_id = s.subscription_id
WHERE s.subscription_id = 30012
AND a.assigned_at >= TIMESTAMPTZ '2026-11-02 12:00:00+00'
GROUP BY s.status, s.number_of_seats, s.rotation_limits;
--Спочатку очікуємо, що 0 місць є зайнятими
SELECT COUNT(*) AS occupied
FROM saas.seat_allocation
WHERE subscription_id = 30012
AND released_at IS NULL;

--Запит адміністратора на призначення місця 31 унікальному працівнику
DROP TABLE IF EXISTS request;
CREATE TEMP TABLE request (subscription_id integer, member_id integer, new_id integer);
INSERT INTO request
SELECT 30012, member_id, 30101
FROM saas.membership
WHERE organization_id = 7
AND role = 'employee'
AND left_at IS NULL
ORDER BY member_id
LIMIT 1 OFFSET 30;

BEGIN ISOLATION LEVEL READ COMMITTED;

SELECT s.subscription_id
FROM saas.subscriptions AS s
JOIN request AS r
ON r.subscription_id = s.subscription_id
FOR UPDATE OF s;

SELECT m.member_id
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
    AND s.starts_at <= TIMESTAMPTZ '2026-12-02 12:00:00+00'
    AND (s.ends_at IS NULL
        OR s.ends_at > TIMESTAMPTZ '2026-12-02 12:00:00+00')
    AND m.organization_id = s.organization_id
    AND m.joined_at <= TIMESTAMPTZ '2026-12-02 12:00:00+00'
    AND (m.left_at IS NULL
        OR m.left_at > TIMESTAMPTZ '2026-12-02 12:00:00+00')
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
    WHERE a.assigned_at >= TIMESTAMPTZ '2026-12-02 12:00:00+00' - INTERVAL '30 days'
    AND a.assigned_at <= TIMESTAMPTZ '2026-12-02 12:00:00+00'),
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
    TIMESTAMPTZ '2026-12-02 12:00:00+00',
    TIMESTAMPTZ '2026-12-02 12:00:00+00',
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
                AND i.created_at <= TIMESTAMPTZ '2026-12-02 12:00:00+00'
                AND i.expires_at > TIMESTAMPTZ '2026-12-02 12:00:00+00'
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
        accepted_at = TIMESTAMPTZ '2026-12-02 12:00:00+00'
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
        TIMESTAMPTZ '2026-12-02 12:00:00+00',
        TIMESTAMPTZ '2026-12-03 12:00:00+00',
        TIMESTAMPTZ '2026-12-03 12:00:00+00'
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
    TIMESTAMPTZ '2026-12-02 12:00:00+00'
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

--Фінальний результат: очікуємо статус 'under_review', призначення місця немає і новий рядок в історії
SELECT s.status,
       (SELECT COUNT(*) FROM saas.seat_allocation WHERE allocation_id = 30101) AS new_row,
       (SELECT COUNT(*) FROM saas.subscriptions_history
        WHERE history_id = 30101 AND new_status = 'under_review') AS history_rows
FROM saas.subscriptions AS s
WHERE s.subscription_id = 30012;

---------------------------------------------SCENARIO 4-------------------------------------------
--Початково для підписки 1710 очікується статус 'active', 15 місць, ліміт 45 ротацій та 14 місць зайнятих
SELECT s.subscription_id, s.status, s.number_of_seats, s.rotation_limits,
       COUNT(a.allocation_id) AS occupied
FROM saas.subscriptions AS s
LEFT JOIN saas.seat_allocation AS a
ON a.subscription_id = s.subscription_id AND a.released_at IS NULL
WHERE s.subscription_id = 1710
GROUP BY s.subscription_id, s.status, s.number_of_seats, s.rotation_limits;

--Спроба самостійно оновити дані, очікується, що вона буде невдалою
UPDATE saas.subscriptions AS s
SET number_of_seats = 15, rotation_limits = 45
WHERE s.subscription_id = 1710
AND s.status = 'active'
AND (SELECT COUNT(*) FROM saas.seat_allocation AS a
     WHERE a.subscription_id = s.subscription_id
     AND a.released_at IS NULL) <= 10;

--Адміністратор звільняє 5 місць, тож стає 10 місць та 30 ротацій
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
        AND s.starts_at <= TIMESTAMPTZ '2026-12-02 12:00:00+00'
        AND (s.ends_at IS NULL OR s.ends_at > TIMESTAMPTZ '2026-12-02 12:00:00+00')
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
                AND a.assigned_at >= TIMESTAMPTZ '2026-12-02 12:00:00+00' - INTERVAL '30 days'
                AND a.assigned_at <= TIMESTAMPTZ '2026-12-02 12:00:00+00'
        ) <= 30
),
released AS (
    UPDATE saas.seat_allocation AS a
    SET released_at = TIMESTAMPTZ '2026-12-02 12:00:00+00'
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

--Фінальна перевірка, очікується 10 місць, ліміт ротацій 30
SELECT s.subscription_id, s.status, s.number_of_seats, s.rotation_limits,
       COUNT(a.allocation_id) AS occupied
FROM saas.subscriptions AS s
LEFT JOIN saas.seat_allocation AS a
ON a.subscription_id = s.subscription_id AND a.released_at IS NULL
WHERE s.subscription_id = 1710
GROUP BY s.subscription_id, s.status, s.number_of_seats, s.rotation_limits;
--В історії очікується зміна місць з 15 до 10
SELECT history_id, old_seats, new_seats, change_reason
FROM saas.subscriptions_history WHERE history_id = 990001;

