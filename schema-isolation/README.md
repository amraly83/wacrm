# Running wacrm alongside another app on one Supabase

wacrm assumes it owns the `public` schema — 37 tables, 87 functions, and
213 schema-qualified references in its migrations. On a self-hosted
Supabase that already holds another app's data, applying those migrations
to `public` either collides with existing tables or silently no-ops,
because every `CREATE` is `IF NOT EXISTS`. The usual symptom is columns
that "don't exist" (`42703: column profiles.email does not exist`) even
though the table is there.

This directory gives wacrm a schema of its own. Nothing in `public` is
read, written, or dropped.

## What it does

`replay-into-schema.sh` applies all 58 migrations into a new schema,
rewriting exactly two bindings:

| Pattern | Occurrences | Becomes |
| --- | --- | --- |
| `public.` | 213 (30 files) | `<schema>.` |
| `search_path = public` | 53 | `search_path = <schema>` |

References to `auth.*` and `storage.*` are untouched — those are separate
schemas that Supabase provisions. The script refuses to run against an
existing schema or against `public`, so a typo cannot write into a
populated one.

**Verified locally** against Postgres 16 with a pre-existing
`public.profiles` holding data: all 58 migrations applied, the `public`
row survived, and `wacrm.profiles` came out with its own `email` column.
`public` ended with 0 tables, `wacrm` with 37 tables and 87 functions.

## Step 1 — create the schema

On the machine that can reach Postgres:

```bash
./schema-isolation/replay-into-schema.sh "$DATABASE_URL" wacrm
```

`DATABASE_URL` is the direct Postgres connection string (port 5432), not
the REST URL. The script prints one line per migration and stops on the
first error.

## Step 2 — expose the schema to the API

Two settings in your Supabase stack's `.env` / compose file:

**PostgREST** — the API only serves schemas it is told about. Add the new
schema to the exposed list; keep `public` if your other app still needs
it:

```dotenv
PGRST_DB_SCHEMAS=public,wacrm
```

**Realtime** — same idea for change subscriptions:

```dotenv
# supabase/.env or docker-compose.yml, depending on your stack
REALTIME_SCHEMAS=public,wacrm
```

Then restart those two services (`docker compose up -d rest realtime`).
If you add tables to `wacrm` later, they need `ALTER PUBLICATION
supabase_realtime ADD TABLE wacrm.<table>` to get change events — the
migrations already do this for the tables they create.

## Step 3 — point the app at it

```dotenv
SUPABASE_SCHEMA=wacrm
```

That is the only app-side setting. With it unset, wacrm uses `public`
exactly as before, so an existing single-app deployment is unaffected.

## Permissions

The script grants `USAGE` on the new schema to `anon`, `authenticated`
and `service_role`. If your PostgREST authenticator role is named
differently, grant it manually:

```sql
GRANT USAGE ON SCHEMA wacrm TO <role>;
```

## Why not a second Supabase project?

That also works and is less machinery if you can spare the containers.
Pick this approach when you want one database to back both apps — shared
connection pool, single backup, no second set of keys. Pick a second
project when the two apps should be able to diverge in Postgres version
or extension set.

## Known limits

- The migrations are replayed, not renumbered, so the rewritten copies
  are **not** kept in the repo. Re-running the script after pulling new
  migrations means dropping and recreating the schema — safe only while
  wacrm's schema holds no data you care about.
- `supabase/ci/verify-schema.sql` asserts against `public`. It will fail
  on a schema-isolated install; that is expected, and the replay script's
  own table-count assertion replaces it for this setup.
- Storage buckets are created database-side, but the objects live in the
  `storage` schema regardless of `SUPABASE_SCHEMA`, so media works the
  same either way.
