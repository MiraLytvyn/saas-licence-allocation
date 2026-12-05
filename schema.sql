DROP SCHEMA IF EXISTS saas CASCADE;
CREATE SCHEMA saas;

CREATE TABLE saas.users (
    user_id integer PRIMARY KEY,
    full_name text NOT NULL,
    email text NOT NULL CONSTRAINT users_email_uk UNIQUE
);
CREATE TABLE saas.organizations (
    organization_id integer PRIMARY KEY,
	name text NOT NULL,
    contact_email text NOT NULL CONSTRAINT organizations_contact_email_uk UNIQUE,
	active boolean NOT NULL DEFAULT false
);
CREATE TABLE saas.membership (
    member_id integer PRIMARY KEY,
    user_id integer NOT NULL CONSTRAINT member_user_fk 
	REFERENCES saas.users (user_id),
	organization_id integer NOT NULL CONSTRAINT member_organization_fk 
	REFERENCES saas.organizations (organization_id),
	role text NOT NULL,
	joined_at timestamptz NOT NULL,
	left_at timestamptz CONSTRAINT member_left_check CHECK (left_at >= joined_at)
);
CREATE TABLE saas.plan_version (
    version_id integer PRIMARY KEY,
	description text NOT NULL,
	plan text NOT NULL CONSTRAINT version_plan 
	CHECK (plan IN ('Standard', 'Advanced', 'Premium', 'VIP')), 
	price_per_seat numeric NOT NULL CONSTRAINT version_price_chk CHECK (price_per_seat>0),
	period text NOT NULL,
	valid_from timestamptz NOT NULL,
	valid_till timestamptz CHECK (valid_till > valid_from)
);
CREATE TABLE saas.group_subscriptions (
	group_id integer PRIMARY KEY,
	organization_id integer NOT NULL CONSTRAINT group_organization_fk 
	REFERENCES saas.organizations (organization_id),
	version_id integer NOT NULL CONSTRAINT group_version_fk 
	REFERENCES saas.plan_version (version_id),
	number_of_seats integer NOT NULL CONSTRAINT group_seats_chk CHECK (number_of_seats>0),
	starts_at timestamptz NOT NULL,
	ends_at timestamptz CONSTRAINT group_end_check CHECK (ends_at > starts_at),
	status text NOT NULL CONSTRAINT group_status 
	CHECK (status IN ('active', 'paused', 'upcoming', 'split',
	'under_review', 'cancelled', 'expired'))
);
CREATE TABLE saas.subscriptions (
	subscription_id integer PRIMARY KEY,
	organization_id integer NOT NULL CONSTRAINT subscription_organization_fk 
	REFERENCES saas.organizations (organization_id),
	group_id integer CONSTRAINT subscription_group_fk 
	REFERENCES saas.group_subscriptions (group_id),
	version_id integer NOT NULL CONSTRAINT subscription_version_fk 
	REFERENCES saas.plan_version (version_id),
	number_of_seats integer NOT NULL CONSTRAINT subscription_seats_chk CHECK (number_of_seats>0),
	rotation_limits integer NOT NULL CONSTRAINT subscription_limits_chk 
	CHECK (rotation_limits BETWEEN number_of_seats*1.5 AND number_of_seats*3),
	starts_at timestamptz NOT NULL,
	ends_at timestamptz CONSTRAINT subscription_end_check CHECK (ends_at > starts_at),
	status text NOT NULL CONSTRAINT subscription_status 
	CHECK (status IN ('active', 'paused', 'upcoming', 'split',
	'under_review', 'cancelled', 'expired'))
);
CREATE TABLE saas.invitations (
    invitation_id integer PRIMARY KEY,
    member_id integer NOT NULL CONSTRAINT invitation_member_fk
    REFERENCES saas.membership (member_id),
    subscription_id integer NOT NULL CONSTRAINT invitation_subscription_fk
    REFERENCES saas.subscriptions (subscription_id),
    status text NOT NULL CONSTRAINT invitation_status_chk
    CHECK (status IN ('pending', 'accepted', 'expired', 'cancelled')),
    created_at timestamptz NOT NULL,
    expires_at timestamptz NOT NULL CONSTRAINT invitation_expiry_chk
    CHECK (expires_at > created_at),
    accepted_at timestamptz
);
CREATE TABLE saas.subscriptions_history (
    history_id integer PRIMARY KEY,
    subscription_id integer CONSTRAINT history_subscription_fk
    REFERENCES saas.subscriptions (subscription_id),
    group_id integer CONSTRAINT history_group_fk
    REFERENCES saas.group_subscriptions (group_id),
    old_seats integer CONSTRAINT history_old_seats_chk CHECK (old_seats > 0),
    new_seats integer CONSTRAINT history_new_seats_chk CHECK (new_seats > 0),
	old_version_id integer NOT NULL CONSTRAINT history_old_version_fk
    REFERENCES saas.plan_version (version_id),
	new_version_id integer NOT NULL CONSTRAINT history_new_version_fk
    REFERENCES saas.plan_version (version_id),
    changed_at timestamptz NOT NULL,
    effective_from timestamptz NOT NULL,
    old_status text,
    new_status text,
    change_reason text NOT NULL,
    CONSTRAINT history_target_xor_chk 
	CHECK ((subscription_id IS NOT NULL AND group_id IS NULL)
        OR
        (subscription_id IS NULL AND group_id IS NOT NULL))
);
CREATE TABLE saas.seat_allocation (
    allocation_id integer PRIMARY KEY,
    subscription_id integer NOT NULL CONSTRAINT allocation_subscription_fk
    REFERENCES saas.subscriptions (subscription_id),
    member_id integer NOT NULL CONSTRAINT allocation_member_fk
    REFERENCES saas.membership (member_id),
    invitation_id integer UNIQUE CONSTRAINT allocation_invitation_fk
    REFERENCES saas.invitations (invitation_id),
    assigned_at timestamptz NOT NULL,
    released_at timestamptz CONSTRAINT allocation_release_check
    CHECK (released_at IS NULL OR released_at >= assigned_at)
);