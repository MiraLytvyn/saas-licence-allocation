--Порядок операцій/запитів
TIMESTAMPTZ '2026-12-02 12:00:00+00'
--1.Додати працівника до організації
INSERT INTO saas.membership (member_id, user_id, organization_id, role, joined_at)
VALUES (900001, 1, 1, 'employee', TIMESTAMPTZ '2026-12-02 12:00:00+00');

--2. Створити нову підписку, якщо вона ще не існує
INSERT INTO saas.subscriptions(subscription_id, organization_id, version_id, number_of_seats,
   rotation_limits, starts_at, status)
VALUES (900010, 1, 1, 10, 20, TIMESTAMPTZ '2026-12-02 12:00:00+00', 'active');

--3.Створити запрошення на місце для працівника
INSERT INTO saas.invitations (invitation_id, member_id, subscription_id, status, created_at, expires_at)
VALUES (900001, 900001, 900010, 'pending', TIMESTAMPTZ '2026-12-02 12:00:00+00', TIMESTAMPTZ '2026-12-02 12:00:00+00' + INTERVAL '7 days');

--4. Працівник приймає запрошення
UPDATE saas.invitations
SET status = 'accepted', accepted_at = TIMESTAMPTZ '2026-12-02 12:00:00+00'
WHERE invitation_id = 900001;

--5. Звільнення місця, якщо працівник покидає підписку
UPDATE saas.seat_allocation
SET released_at = TIMESTAMPTZ '2026-12-02 12:00:00+00'
WHERE allocation_id = 900001;

--6. Записати історію змін в історію підписок
INSERT INTO saas.subscriptions_history(history_id, subscription_id, old_seats, new_seats,
   old_version_id, new_version_id, changed_at, effective_from,
   old_status, new_status, change_reason)
VALUES(900001, 900010, 10, 15, 1, 1, TIMESTAMPTZ '2026-12-02 12:00:00+00', TIMESTAMPTZ '2026-12-02 12:00:00+00',
   'active', 'active', 'Increase in seats for subscription');

--7. Створення нової версії плану
INSERT INTO saas.plan_version(version_id, description, plan, price_per_seat, period, valid_from)
VALUES (900001, 'VIP with Extended Features', 'VIP', 25.00, 'month', TIMESTAMPTZ '2026-12-02 12:00:00+00');