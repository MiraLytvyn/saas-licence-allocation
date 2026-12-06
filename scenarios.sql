---------------------------------SCENARIO 1----------------------------------------------------------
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






------------------------------------SCENARIO 3---------------------------------------------