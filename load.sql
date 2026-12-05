--------------------------------------------
--users


BEGIN;
DROP TABLE IF EXISTS input_users;
CREATE TEMP TABLE input_users (LIKE saas.users);

\copy input_users FROM '/data/users.csv' WITH (FORMAT csv, HEADER true)

INSERT INTO saas.users
SELECT DISTINCT ON (email) *
FROM input_users
WHERE full_name IS NOT NULL
  AND email IS NOT NULL
ORDER BY email, user_id;

COMMIT;
SELECT * FROM saas.users;


--------------------------------------------
--organizations


BEGIN;
DROP TABLE IF EXISTS input_organizations;
CREATE TEMP TABLE input_organizations (
    organization_id integer,
    name text,
    contact_email text,
    active boolean
);

\copy input_organizations FROM '/data/organizations.csv' WITH (FORMAT csv, HEADER true)

INSERT INTO saas.organizations
SELECT DISTINCT ON (contact_email)
    organization_id, name, contact_email, active
FROM input_organizations
WHERE name IS NOT NULL
  AND name <> ''
  AND contact_email IS NOT NULL
  AND contact_email <> ''
ORDER BY contact_email, organization_id;

COMMIT;
SELECT * FROM saas.organizations;



--------------------------------------------
--membership


BEGIN;
DROP TABLE IF EXISTS input_membership;
CREATE TEMP TABLE input_membership (LIKE saas.membership);

\copy input_membership FROM '/data/membership.csv' WITH (FORMAT csv, HEADER true)

INSERT INTO saas.membership
SELECT * FROM input_membership
WHERE user_id IN (SELECT user_id FROM saas.users)
  AND organization_id IN (SELECT organization_id FROM saas.organizations)
  AND (left_at IS NULL OR left_at >= joined_at);

COMMIT;
SELECT * FROM saas.membership;


--------------------------------------------
--plan_versions

BEGIN;
DROP TABLE IF EXISTS input_plan_version;
CREATE TEMP TABLE input_plan_version (LIKE saas.plan_version);

\copy input_plan_version FROM '/data/plan_version.csv' WITH (FORMAT csv, HEADER true)

INSERT INTO saas.plan_version
SELECT * FROM input_plan_version
WHERE price_per_seat > 0
  AND plan IN ('Standard', 'Advanced', 'Premium', 'VIP')
  AND (valid_till IS NULL OR valid_till > valid_from);

COMMIT;
SELECT * FROM saas.plan_version;


--------------------------------------------
--group_subscriptions

BEGIN;
DROP TABLE IF EXISTS input_group_subscriptions;
CREATE TEMP TABLE input_group_subscriptions (LIKE saas.group_subscriptions);

\copy input_group_subscriptions FROM '/data/group_subscriptions.csv' WITH (FORMAT csv, HEADER true)

INSERT INTO saas.group_subscriptions
SELECT * FROM input_group_subscriptions
WHERE organization_id IN (SELECT organization_id FROM saas.organizations)
  AND version_id IN (SELECT version_id FROM saas.plan_version)
  AND number_of_seats > 0
  AND (ends_at IS NULL OR ends_at > starts_at)
  AND status IN ('active', 'paused', 'upcoming', 'split', 'under_review', 'cancelled', 'expired');

COMMIT;
SELECT * FROM saas.group_subscriptions;


--------------------------------------------
--subscriptions

BEGIN;
DROP TABLE IF EXISTS input_subscriptions;
CREATE TEMP TABLE input_subscriptions (LIKE saas.subscriptions);

\copy input_subscriptions (subscription_id, organization_id, version_id, group_id, number_of_seats, rotation_limits, starts_at, ends_at, status) FROM '/data/subscriptions.csv' WITH (FORMAT csv, HEADER true)

INSERT INTO saas.subscriptions
SELECT * FROM input_subscriptions
WHERE organization_id IN (SELECT organization_id FROM saas.organizations)
  AND version_id IN (SELECT version_id FROM saas.plan_version)
  AND (group_id IS NULL OR group_id IN (SELECT group_id FROM saas.group_subscriptions))
  AND number_of_seats > 0
  AND rotation_limits BETWEEN number_of_seats * 1.5 AND number_of_seats * 3
  AND (ends_at IS NULL OR ends_at > starts_at)
  AND status IN ('active', 'paused', 'upcoming', 'split', 'under_review', 'cancelled', 'expired');

COMMIT;
SELECT * FROM saas.subscriptions;

--------------------------------------------
--invitations


BEGIN;
DROP TABLE IF EXISTS input_invitations;
CREATE TEMP TABLE input_invitations (LIKE saas.invitations);

\copy input_invitations FROM '/data/invitations.csv' WITH (FORMAT csv, HEADER true)

INSERT INTO saas.invitations
SELECT * FROM input_invitations
WHERE member_id IN (SELECT member_id FROM saas.membership)
  AND subscription_id IN (SELECT subscription_id FROM saas.subscriptions)
  AND status IN ('pending', 'accepted', 'expired', 'cancelled')
  AND expires_at > created_at;

COMMIT;
SELECT * FROM saas.invitations;


--------------------------------------------
--seat_allocations


BEGIN;
DROP TABLE IF EXISTS input_seat_allocation;
CREATE TEMP TABLE input_seat_allocation (LIKE saas.seat_allocation);

\copy input_seat_allocation (allocation_id, member_id, subscription_id, invitation_id, assigned_at, released_at) FROM '/data/seat_allocation.csv' WITH (FORMAT csv, HEADER true)

INSERT INTO saas.seat_allocation
SELECT * FROM input_seat_allocation
WHERE member_id IN (SELECT member_id FROM saas.membership)
  AND subscription_id IN (SELECT subscription_id FROM saas.subscriptions)
  AND (invitation_id IS NULL OR invitation_id IN (SELECT invitation_id FROM saas.invitations))
  AND (released_at IS NULL OR released_at >= assigned_at);

COMMIT;
SELECT * FROM saas.seat_allocation;

--------------------------------------------
--subscriptions_history


BEGIN;
DROP TABLE IF EXISTS input_subscriptions_history;
CREATE TEMP TABLE input_subscriptions_history (LIKE saas.subscriptions_history);

\copy input_subscriptions_history FROM '/data/subscriptions_history.csv' WITH (FORMAT csv, HEADER true)

INSERT INTO saas.subscriptions_history
SELECT * FROM input_subscriptions_history
WHERE ((subscription_id IN (SELECT subscription_id FROM saas.subscriptions) AND group_id IS NULL)
    OR (group_id IN (SELECT group_id FROM saas.group_subscriptions) AND subscription_id IS NULL))
  AND old_version_id IN (SELECT version_id FROM saas.plan_version)
  AND new_version_id IN (SELECT version_id FROM saas.plan_version)
  AND (old_seats IS NULL OR old_seats > 0)
  AND (new_seats IS NULL OR new_seats > 0);

COMMIT;
SELECT * FROM saas.subscriptions_history;
