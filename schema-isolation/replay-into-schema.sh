#!/usr/bin/env bash
# ============================================================
# Replay every wacrm migration into a schema other than `public`.
#
# WHY THIS EXISTS
# A self-hosted Supabase may already own its `public` schema (another
# app, a template scaffold, years of data). wacrm creates ~37 tables and
# assumes it owns `public`, so applying its migrations there either
# collides or -- worse -- silently does nothing, because every CREATE is
# IF NOT EXISTS. This script gives wacrm a private schema instead, so the
# two apps never share a table and no existing row is touched.
#
# WHAT IT REWRITES
# The migrations bind to one schema name in exactly two forms (verified:
# no `IN SCHEMA` clauses, no quoted 'public'):
#   1. `public.` qualifiers   -- 213 occurrences across 30 files
#   2. `search_path = public` -- 53 occurrences (SECURITY DEFINER helpers)
# Both are renamed to the target schema. auth.* and storage.* references
# are left alone: those live in their own schemas.
#
# USAGE
#   ./schema-isolation/replay-into-schema.sh <psql-connection> [schema]
#
#   ./schema-isolation/replay-into-schema.sh "postgresql://postgres@localhost/postgres"
#   ./schema-isolation/replay-into-schema.sh "$DATABASE_URL" wacrm
#
# The target schema must NOT already exist; the script refuses rather
# than risk writing into a populated schema. It stops on the first file
# Postgres rejects.
# ============================================================
set -euo pipefail

CONN="${1:?usage: replay-into-schema.sh <psql-connection> [schema]}"
SCHEMA="${2:-wacrm}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MIGRATIONS="$(cd "$HERE/../supabase/migrations" && pwd)"

if [[ ! "$SCHEMA" =~ ^[a-z_][a-z0-9_]*$ ]]; then
  echo "refusing: '$SCHEMA' is not a safe schema name" >&2
  exit 1
fi
if [[ "$SCHEMA" == "public" ]]; then
  echo "refusing: this script exists to avoid writing to public" >&2
  exit 1
fi

psql_run() { psql "$CONN" -v ON_ERROR_STOP=1 -q "$@"; }

exists="$(psql "$CONN" -tAc "SELECT 1 FROM information_schema.schemata WHERE schema_name = '$SCHEMA'")"
if [[ "$exists" == "1" ]]; then
  echo "refusing: schema '$SCHEMA' already exists; drop it first or pick another name" >&2
  exit 1
fi

echo "== creating schema $SCHEMA"
psql_run <<SQL
CREATE SCHEMA $SCHEMA;
GRANT ALL ON SCHEMA $SCHEMA TO postgres;
GRANT USAGE ON SCHEMA $SCHEMA TO anon, authenticated, service_role;
SQL

# Every session must see the target schema before auth/storage, so an
# unqualified reference resolves to wacrm's table rather than a
# same-named one elsewhere. auth.* and storage.* stay qualified.
export PGOPTIONS="-c search_path=$SCHEMA,auth,storage,extensions"

# Extensions are database-wide, not per-schema, so they are created once
# here rather than being rewritten per file.
echo "== extensions"
psql_run <<'SQL'
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS vector;
SQL

failed=0
total=0
for f in $(ls "$MIGRATIONS"/*.sql | sort); do
  total=$((total + 1))
  name="$(basename "$f")"
  printf '  %-52s ' "$name"
  # \b prevents rewriting a hypothetical `foo.public.bar`; the two
  # patterns are the only schema bindings these files contain.
  #
  # The last substitution is not cosmetic. Migrations 001 and 017 do
  # `DROP TRIGGER ... ON auth.users` / `DROP FUNCTION ... handle_new_user`
  # and recreate them. `auth.users` is shared by every app in the
  # database, so replaying that verbatim would delete another app's
  # signup trigger. Prefixing the trigger name scopes it to wacrm and
  # leaves theirs untouched.
  if sed -E "
        s/\\bpublic\\./${SCHEMA}./g
        s/search_path *= *public/search_path = ${SCHEMA}/g
        s/\\bon_auth_user_created\\b/${SCHEMA}_on_auth_user_created/g
      " "$f" \
       | psql "$CONN" -v ON_ERROR_STOP=1 -q 2>/tmp/wacrm-mig-err.$$; then
    echo ok
  else
    echo FAILED
    sed "s/^/    /" /tmp/wacrm-mig-err.$$ >&2
    failed=$((failed + 1))
    rm -f /tmp/wacrm-mig-err.$$
    break
  fi
done
rm -f /tmp/wacrm-mig-err.$$

if [[ "$failed" -ne 0 ]]; then
  echo "stopped at the first failing file (see above)" >&2
  exit 1
fi

echo "== applied $total files into $SCHEMA"

# Assert the outcome rather than trusting "no errors": every DDL
# statement is IF NOT EXISTS-guarded, so a rename mistake here would
# complete successfully while creating nothing.
psql_run <<SQL
DO \$\$
DECLARE n int;
BEGIN
  SELECT count(*) INTO n
    FROM information_schema.tables
   WHERE table_schema = '$SCHEMA';
  IF n < 37 THEN
    RAISE EXCEPTION 'expected >= 37 tables in $SCHEMA, found %', n;
  END IF;
END
\$\$;
SQL
echo "== schema $SCHEMA has >= 37 tables"
echo
echo "Next: expose it to PostgREST (see schema-isolation/README.md)."
