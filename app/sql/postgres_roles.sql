-- Run as a PostgreSQL superuser before starting the app against campus.
--   psql -h <db-host> -U postgres -d campus -v admin_pw=... -v rw_pw=... -v ro_pw=... -f postgres_roles.sql
-- Supply passwords from your secret manager. Existing roles keep their passwords.

\set ON_ERROR_STOP on
BEGIN;

-- Enforce a password policy on the server too (PostgreSQL has no built-in
-- length rule: use the passwordcheck module, or check before you set it).
SET LOCAL password_encryption = 'scram-sha-256';

SELECT format('CREATE ROLE %I LOGIN PASSWORD %L %s', name, password, options)
FROM (VALUES
    ('admin', :'admin_pw', 'CREATEROLE'),
    ('app_rw', :'rw_pw', 'CONNECTION LIMIT 50'),
    ('app_ro', :'ro_pw', 'CONNECTION LIMIT 10')
) AS roles(name, password, options)
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = roles.name)
\gexec

REVOKE ALL ON DATABASE campus FROM PUBLIC;
GRANT CONNECT ON DATABASE campus TO admin, app_rw, app_ro;

-- PostgreSQL 15+ no longer lets PUBLIC create objects in "public".
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
GRANT USAGE, CREATE ON SCHEMA public TO admin;
GRANT USAGE ON SCHEMA public TO app_rw, app_ro;

-- Match the Item model so the app can start with the restricted role.
SET LOCAL ROLE admin;
CREATE TABLE IF NOT EXISTS public.items (
    id SERIAL PRIMARY KEY,
    title VARCHAR(200) NOT NULL,
    description TEXT NOT NULL,
    created_at TIMESTAMP WITHOUT TIME ZONE NOT NULL,
    attachment_key VARCHAR(300),
    attachment_name VARCHAR(200),
    attachment_type VARCHAR(100)
);
RESET ROLE;

-- Adopt a table and its serial sequence created by the old template.
ALTER TABLE public.items OWNER TO admin;
REVOKE CREATE ON SCHEMA public FROM app_rw;
REVOKE CREATE ON DATABASE campus FROM app_rw;

DO $$
BEGIN
    IF has_schema_privilege('app_rw', 'public', 'CREATE')
        OR has_database_privilege('app_rw', 'campus', 'CREATE') THEN
        RAISE EXCEPTION 'app_rw still has CREATE through ownership, elevated privileges or role membership';
    END IF;
END;
$$;

GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO app_rw;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO app_rw;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO app_ro;

-- Future migrations create objects as admin.
ALTER DEFAULT PRIVILEGES FOR ROLE admin IN SCHEMA public
    GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO app_rw;
ALTER DEFAULT PRIVILEGES FOR ROLE admin IN SCHEMA public
    GRANT USAGE, SELECT ON SEQUENCES TO app_rw;
ALTER DEFAULT PRIVILEGES FOR ROLE admin IN SCHEMA public GRANT SELECT ON TABLES TO app_ro;

COMMIT;
