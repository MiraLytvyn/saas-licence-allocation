------Business Questions

--Q1 Місячна виручка з активних підписок за кожним планом
SELECT p.plan, COUNT(*) AS subscriptions,
	   SUM(s.number_of_seats) AS seats,
	   ROUND(SUM(CASE WHEN p.period='annually'
	   			THEN s.number_of_seats * p.price_per_seat/12.0
				ELSE s.number_of_seats * p.price_per_seat
				END), 2) AS monthly_revenue
FROM saas.subscriptions AS s
JOIN saas.plan_version AS p
ON s.version_id=p.version_id
WHERE s.status = 'active'
GROUP BY p.plan
ORDER BY monthly_revenue DESC;

--Q2 Які компанії займають найбільше місць і приносять найбільшу виручку
SELECT o.organization_id, o.name AS organization,
	   COUNT(DISTINCT s.subscription_id) AS subscriptions,
	   COUNT(a.allocation_id) AS seats,
	   ROUND(SUM(CASE WHEN p.period='annually'
	   			THEN s.number_of_seats * p.price_per_seat/12.0
				ELSE s.number_of_seats * p.price_per_seat
				END), 2) AS monthly_revenue
FROM saas.organizations AS o
JOIN saas.subscriptions AS s ON o.organization_id=s.organization_id AND s.status='active'
JOIN saas.seat_allocation AS a ON s.subscription_id=a.subscription_id AND released_at IS NULL
JOIN saas.plan_version AS p ON s.version_id=p.version_id
GROUP BY  o.organization_id, o.name
ORDER BY monthly_revenue DESC
LIMIT 30;

--Q3 За скільки місць заплатили, але вони не використовуються?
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
ORDER BY cost_of_underusing_monthly DESC;

--Q4 Як розподілена активна групова підписка між дочірніми компаніями?
SELECT g.group_id, o.name AS parent_company, g.number_of_seats AS group_seats,
	   COUNT(s.subscription_id) AS subsidiary_subscriptions,
	   SUM(s.number_of_seats) AS distributed,
	   g.number_of_seats - SUM(s.number_of_seats) AS remaining
FROM saas.group_subscriptions AS g
JOIN saas.organizations AS o ON o.organization_id = g.organization_id
JOIN saas.subscriptions AS s ON s.group_id = g.group_id AND s.status = 'active'
WHERE g.status = 'active'
GROUP BY g.group_id, o.name, g.number_of_seats
ORDER BY remaining;

--Q5 Які підписки наближаються до ліміту їхнього розприділення?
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
ORDER BY percentage_of_limit DESC;

--Q6 Яка середня тривалість днів утримання місця людиною за планом?
SELECT p.plan, COUNT(*) AS released_seats,
	   MIN(CAST(a.released_at AS DATE)-CAST(a.assigned_at AS DATE)) AS min_days,
	   MAX(CAST(a.released_at AS DATE)-CAST(a.assigned_at AS DATE)) AS max_days,
	   ROUND(AVG(CAST(a.released_at AS DATE)-CAST(a.assigned_at AS DATE)), 1) AS avg_days
FROM saas.seat_allocation AS a
JOIN saas.subscriptions AS s ON s.subscription_id = a.subscription_id
JOIN saas.plan_version AS p ON p.version_id = s.version_id
WHERE a.released_at IS NOT NULL
GROUP BY p.plan
ORDER BY avg_days;

--Q7 Яка частка запрошень на місце стає ‘accepted’ за кожним планом?
SELECT p.plan, COUNT(*) AS total_invitations,
	   SUM(CASE WHEN i.status='accepted' THEN 1 ELSE 0 END) AS accepted,
	   SUM(CASE WHEN i.status='pending' THEN 1 ELSE 0 END) AS pending,
	   SUM(CASE WHEN i.status='expired' THEN 1 ELSE 0 END) AS expired,
	   ROUND(100.0*SUM(CASE WHEN i.status='accepted' THEN 1 ELSE 0 END)/COUNT(*)) AS percentage_of_accepted
FROM saas.invitations AS i
JOIN saas.subscriptions AS s ON s.subscription_id = i.subscription_id
JOIN saas.plan_version AS p ON p.version_id = s.version_id
GROUP BY p.plan
ORDER BY percentage_of_accepted DESC;

--Q8 Історія змін кількості місць
SELECT h.history_id,h.subscription_id, o.organization_id, o.name AS organization, p.version_id, p.plan, h.old_seats, h.new_seats,
	   h.new_seats-h.old_seats AS change, h.changed_at, h.change_reason
FROM saas.subscriptions_history AS h
JOIN saas.subscriptions AS s ON s.subscription_id = h.subscription_id
JOIN saas.organizations AS o ON o.organization_id = s.organization_id
JOIN saas.plan_version AS p ON p.version_id = h.new_version_id
ORDER BY h.changed_at DESC;


