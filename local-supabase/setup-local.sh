#!/usr/bin/env bash
# ============================================================
# Local Supabase (PostgREST + GoTrue) on an existing WSL Postgres,
# with no Docker.
#
# WHAT IT GIVES YOU
#   http://localhost:54321/rest/v1   PostgREST -> the app's .from()/.rpc()
#   http://localhost:54321/auth/v1   GoTrue    -> the app's .auth.*
#   one URL for both, so NEXT_PUBLIC_SUPABASE_URL has the same shape as
#   a hosted stack.
#
# WHAT IT DOES NOT DO
#   Storage (.storage.from, 4 call sites) and Realtime (7 files) are
#   absent. Uploads fail and the inbox will not live-update; everything
#   else works. Both need Supabase's own services, i.e. Docker.
#
# SAFETY
#   Creates a dedicated database `wacrm_local`. Touches no other
#   database in the cluster.
#
# USAGE
#   ./local-supabase/setup-local.sh            # provision + start
#   ./local-supabase/setup-local.sh --reset    # drop and rebuild
#   ./local-supabase/setup-local.sh --stop     # stop the services
# ============================================================
set -euo pipefail

DB=wacrm_local
PROXY_PORT=54321   # what the app talks to
REST_PORT=54320    # internal
AUTH_PORT=9999     # internal
JWT_SECRET="${JWT_SECRET:-super-secret-jwt-token-with-at-least-32-characters-long}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
RUN="${WACRM_LOCAL_HOME:-/opt/wacrm-local}"
BIN="$RUN/bin"

psql_su() { sudo -u postgres psql -v ON_ERROR_STOP=1 -q "$@"; }
# Same server, explicit unix socket so it works as any OS user.
PGURL="postgresql:///$DB?host=/var/run/postgresql"
stop_all() {
  pkill -f "$RUN/proxy.mjs" 2>/dev/null || true
  pkill -f "$BIN/postgrest" 2>/dev/null || true
  pkill -f "$BIN/gotrue" 2>/dev/null || true
}

case "${1:-}" in
  --stop)   stop_all; echo "stopped"; exit 0 ;;
  --reset)
    stop_all
    psql_su -c "DROP DATABASE IF EXISTS $DB WITH (FORCE);"
    echo "dropped $DB" ;;
esac

[[ -x "$BIN/postgrest" ]] || { echo "missing $BIN/postgrest" >&2; exit 1; }
[[ -x "$BIN/gotrue" ]]    || { echo "missing $BIN/gotrue" >&2; exit 1; }

# ------------------------------------------------------------
# 1. Database + roles
#
# GoTrue needs anon / authenticated / service_role / supabase_auth_admin.
# PostgREST connects as `authenticator`, which has no privileges of its
# own and SET ROLE's into one of them per request.
# ------------------------------------------------------------
echo "== database and roles"
psql_su -tAc "SELECT 1 FROM pg_database WHERE datname='$DB'" | grep -q 1 \
  || psql_su -c "CREATE DATABASE $DB;"

psql_su -d "$DB" <<'SQL'
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN
    CREATE ROLE anon NOLOGIN NOINHERIT;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN
    CREATE ROLE authenticated NOLOGIN NOINHERIT;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN
    CREATE ROLE service_role NOLOGIN NOINHERIT BYPASSRLS;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticator') THEN
    CREATE ROLE authenticator LOGIN NOINHERIT PASSWORD 'postgres';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='supabase_auth_admin') THEN
    CREATE ROLE supabase_auth_admin LOGIN NOINHERIT PASSWORD 'postgres';
  END IF;
END $$;
SQL

psql_su -d "$DB" -c "GRANT anon, authenticated, service_role TO authenticator;"
psql_su -c "GRANT ALL ON DATABASE $DB TO supabase_auth_admin;"

# ------------------------------------------------------------
# 2. auth schema
#
# GoTrue owns the auth schema and runs its own migrations into it at
# startup. We only create the schema and hand it over; pre-creating the
# tables would make those migrations fail ("must be owner of table
# users"). The auth.uid()/auth.role() helpers GoTrue creates read the
# same request GUCs PostgREST sets, which is what the 137 RLS policies
# depend on.
# ------------------------------------------------------------
echo "== auth schema"
psql_su -d "$DB" <<'SQL'
CREATE SCHEMA IF NOT EXISTS auth AUTHORIZATION supabase_auth_admin;
GRANT USAGE ON SCHEMA auth TO anon, authenticated, service_role;
GRANT ALL ON SCHEMA auth TO supabase_auth_admin;
SQL

# Remove the tables this script used to create, so GoTrue can own them.
# Only relevant for databases provisioned by an earlier run of this
# script; a fresh database has none of them.
psql_su -d "$DB" <<'SQL'
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM pg_tables WHERE schemaname='auth' AND tableowner <> 'supabase_auth_admin') THEN
    DROP TABLE IF EXISTS auth.refresh_tokens, auth.instances, auth.users CASCADE;
  END IF;
END $$;
SQL

echo "== supabase_realtime publication"
psql_su -d "$DB" <<'SQL'
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime') THEN
    CREATE PUBLICATION supabase_realtime;
  END IF;
END $$;
SQL

# ------------------------------------------------------------
# Storage schema
#
# Supabase provisions this; migrations 008/016/023 insert bucket rows
# into it. There is no Storage server here, so uploads still fail at
# runtime, but the DDL applies and the app boots. The shape mirrors the
# columns those migrations actually touch.
# ------------------------------------------------------------
echo "== storage schema"
psql_su -d "$DB" <<'SQL'
CREATE SCHEMA IF NOT EXISTS storage;
GRANT USAGE ON SCHEMA storage TO anon, authenticated, service_role;

CREATE TABLE IF NOT EXISTS storage.buckets (
  id                 text PRIMARY KEY,
  name               text NOT NULL,
  owner              uuid,
  created_at         timestamptz DEFAULT now(),
  updated_at         timestamptz DEFAULT now(),
  public             boolean DEFAULT false,
  avif_autodetection boolean DEFAULT false,
  file_size_limit    bigint,
  allowed_mime_types text[],
  owner_id           text
);

CREATE TABLE IF NOT EXISTS storage.objects (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  bucket_id        text REFERENCES storage.buckets(id),
  name             text,
  owner            uuid,
  created_at       timestamptz DEFAULT now(),
  updated_at       timestamptz DEFAULT now(),
  last_accessed_at timestamptz DEFAULT now(),
  metadata         jsonb,
  path_tokens      text[] GENERATED ALWAYS AS (string_to_array(name, '/')) STORED,
  version          text,
  owner_id         text,
  user_metadata    jsonb
);

CREATE OR REPLACE FUNCTION storage.foldername(name text)
RETURNS text[] LANGUAGE sql IMMUTABLE AS $$
  SELECT string_to_array(name, '/')::text[]
$$;

GRANT ALL ON ALL TABLES IN SCHEMA storage TO anon, authenticated, service_role;
GRANT ALL ON ALL SEQUENCES IN SCHEMA storage TO anon, authenticated, service_role;
SQL

# ------------------------------------------------------------
# 3. Start GoTrue BEFORE the migrations.
#
# Migration 001 creates a trigger on auth.users, so that table must
# exist first. GoTrue owns the auth schema and creates it during its own
# startup migrations; nothing here pre-creates auth tables.
# ------------------------------------------------------------
echo "== start gotrue (owns the auth schema)"
cat > "$RUN/gotrue.env" <<EOF
GOTRUE_API_HOST=0.0.0.0
PORT=$AUTH_PORT
API_EXTERNAL_URL=http://localhost:$AUTH_PORT
GOTRUE_DB_DRIVER=postgres
DATABASE_URL=postgresql://supabase_auth_admin:postgres@localhost:5432/$DB?search_path=auth
GOTRUE_SITE_URL=http://localhost:3000
GOTRUE_URI_ALLOW_LIST=http://localhost:3000,http://localhost:3000/**
GOTRUE_DISABLE_SIGNUP=false
GOTRUE_JWT_SECRET=$JWT_SECRET
GOTRUE_JWT_EXP=3600
GOTRUE_JWT_AUD=authenticated
# This is what puts "role": "authenticated" into the JWT. Without it the
# claim is empty and PostgREST tries SET ROLE '' -> "role does not exist".
# (No backticks in this heredoc: it is unquoted, so bash would run them.)
GOTRUE_JWT_DEFAULT_GROUP_NAME=authenticated
GOTRUE_JWT_ADMIN_GROUP_NAME=service_role
GOTRUE_EXTERNAL_EMAIL_ENABLED=true
GOTRUE_MAILER_AUTOCONFIRM=true
GOTRUE_LOG_LEVEL=warn
EOF

pkill -f "$BIN/gotrue" 2>/dev/null || true; sleep 1
(cd "$RUN" && set -a && . ./gotrue.env && set +a && exec "$BIN/gotrue" >> gotrue.log 2>&1) &
echo "   gotrue    :$AUTH_PORT"

echo -n "   waiting for auth.users "
for _ in $(seq 1 30); do
  if psql_su -d "$DB" -tAc "SELECT to_regclass('auth.users')" | grep -q users; then
    echo "ready"; break
  fi
  echo -n "."
  sleep 1
done
psql_su -d "$DB" -tAc "SELECT to_regclass('auth.users')" | grep -q users || {
  echo; echo "GoTrue did not create auth.users; see $RUN/gotrue.log" >&2; tail -3 "$RUN/gotrue.log" >&2; exit 1;
}

# ------------------------------------------------------------
# 4. wacrm schema - same files as the hosted path, so local and
#    production exercise identical DDL.
# ------------------------------------------------------------
echo "== wacrm migrations"
if psql_su -d "$DB" -tAc "SELECT 1 FROM information_schema.tables WHERE table_schema='public' AND table_name='profiles'" | grep -q 1; then
  echo "   already applied, skipping"
else
  # This database is dedicated to wacrm, so `public` is the correct
  # target. The replay script deliberately refuses `public` (it exists to
  # protect a shared one), so apply the raw migrations here. Skip the
  # generated 00/99 bookkeeping files - this database needs neither the
  # schema creation nor the PostgREST role plumbing.
  for f in $(ls "$REPO"/supabase/migrations/*.sql | sort); do
    printf '   %-46s ' "$(basename "$f")"
    if sudo -u postgres psql "$PGURL" -v ON_ERROR_STOP=1 -q -f "$f" 2>/tmp/mig.err; then
      echo ok
    else
      echo FAILED; head -5 /tmp/mig.err; exit 1
    fi
  done
fi

psql_su -d "$DB" <<'SQL'
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;
GRANT ALL ON ALL TABLES IN SCHEMA public TO anon, authenticated, service_role;
GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO anon, authenticated, service_role;
GRANT ALL ON ALL FUNCTIONS IN SCHEMA public TO anon, authenticated, service_role;
SQL

# ------------------------------------------------------------
# 5. Start PostgREST
# ------------------------------------------------------------
cat > "$RUN/postgrest.conf" <<EOF
db-uri = "postgresql://authenticator:postgres@localhost:5432/$DB"
db-schemas = "public"
db-anon-role = "anon"
jwt-secret = "$JWT_SECRET"
# GoTrue signs the Postgres role at the JWT top level ("role":"authenticated"),
# not inside a claims object. PostgREST's default lookup reads .role from
# the claims map, finds nothing, and tries to SET ROLE '' - "role does
# not exist". This points it at the top-level claim.
jwt-role-claim-key = ".role"
server-host = "0.0.0.0"
server-port = $REST_PORT
EOF

pkill -f "$BIN/postgrest" 2>/dev/null || true; sleep 1
"$BIN/postgrest" "$RUN/postgrest.conf" > "$RUN/postgrest.log" 2>&1 &
echo "   postgrest :$REST_PORT"

# ------------------------------------------------------------
# 5. One port for both
#
# The app derives every URL from a single base URL. Hosted Supabase puts
# rest + auth behind Kong on one port; this is the no-Docker equivalent.
# python3 rather than node: WSL has no node, and this must not depend on
# the Windows install.
# ------------------------------------------------------------
cat > "$RUN/proxy.py" <<'EOF'
import os, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import urllib.request, urllib.error

PROXY_PORT = int(os.environ.get("PROXY_PORT", "54321"))
ROUTES = [
    ("/auth/v1", int(os.environ.get("AUTH_PORT", "9999"))),
    ("/rest/v1", int(os.environ.get("REST_PORT", "54320"))),
]
HOP = {"connection", "keep-alive", "transfer-encoding", "upgrade", "host",
       "content-length", "date", "server"}
# CORS headers are owned by this proxy, not copied from upstream: GoTrue
# answers OPTIONS with a bare 204 (no Access-Control-Allow-Origin) and
# PostgREST allows only a narrow header list. Hosted Supabase is saved by
# Kong's cors plugin sitting in front of both; without it the browser
# blocks preflight and supabase-js reports "Failed to fetch".
CORS_HEADERS = ("authorization, x-client-info, apikey, content-type, "
                "x-supabase-api-version, accept-profile, content-profile, "
                "prefer, range, x-upsert")
CORS_METHODS = "GET, POST, PATCH, PUT, DELETE, OPTIONS, HEAD"

class Proxy(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def _send_cors(self):
        origin = self.headers.get("origin")
        if not origin:
            return
        self.send_header("access-control-allow-origin", origin)
        self.send_header("access-control-allow-credentials", "true")
        self.send_header("vary", "Origin")

    def _preflight(self):
        self.send_response(204)
        self._send_cors()
        self.send_header("access-control-allow-methods", CORS_METHODS)
        requested = self.headers.get("access-control-request-headers")
        self.send_header("access-control-allow-headers", requested or CORS_HEADERS)
        self.send_header("access-control-max-age", "86400")
        self.send_header("content-length", "0")
        self.end_headers()

    def _forward(self):
        if self.command == "OPTIONS":
            self._preflight(); return

        target = next((p for pre, p in ROUTES if self.path.startswith(pre)), None)
        if target is None:
            self.send_response(404); self.send_header("content-type", "application/json")
            self.send_header("content-length", "17"); self.end_headers()
            self.wfile.write(b'{"error":"no route"}'); return

        length = int(self.headers.get("content-length") or 0)
        body = self.rfile.read(length) if length else None
        headers = {k: v for k, v in self.headers.items() if k.lower() not in HOP}
        # Strip the /auth/v1 or /rest/v1 prefix: hosted Supabase's Kong
        # does the same. GoTrue serves /health, not /auth/v1/health, and
        # PostgREST serves /profiles, not /rest/v1/profiles.
        stripped = self.path
        for pre, _ in ROUTES:
            if stripped.startswith(pre):
                stripped = stripped[len(pre):] or "/"
                break
        req = urllib.request.Request(
            f"http://127.0.0.1:{target}{stripped}", data=body, headers=headers,
            method=self.command,
        )
        try:
            with urllib.request.urlopen(req) as r:
                status, rheaders, payload = r.status, r.headers, r.read()
        except urllib.error.HTTPError as e:
            status, rheaders, payload = e.code, e.headers, e.read()
        except Exception as e:  # noqa: BLE001 - surface upstream failure verbatim
            payload = str(e).encode(); status, rheaders = 502, {}

        self.send_response(status)
        for k, v in (rheaders.items() if hasattr(rheaders, "items") else []):
            # Drop upstream CORS: it is either missing (GoTrue) or too
            # narrow (PostgREST). Replacing beats sending duplicates,
            # which browsers treat as an error.
            if k.lower() not in HOP and not k.lower().startswith("access-control-"):
                self.send_header(k, v)
        self._send_cors()
        self.send_header("content-length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    do_GET = do_POST = do_PATCH = do_PUT = do_DELETE = do_HEAD = do_OPTIONS = _forward
    def log_message(self, *a): pass

ThreadingHTTPServer(("0.0.0.0", PROXY_PORT), Proxy).serve_forever()
EOF

pkill -f "$RUN/proxy.py" 2>/dev/null || true; sleep 1
(PROXY_PORT=$PROXY_PORT AUTH_PORT=$AUTH_PORT REST_PORT=$REST_PORT \
  nohup python3 "$RUN/proxy.py" > "$RUN/proxy.log" 2>&1 &)
echo "   proxy     :$PROXY_PORT"

sleep 3
echo
echo "== health"
curl -s -o /dev/null -w "GET /rest/v1/          -> %{http_code}\n" "http://localhost:$PROXY_PORT/rest/v1/"
curl -s -o /dev/null -w "GET /auth/v1/health    -> %{http_code}\n" "http://localhost:$PROXY_PORT/auth/v1/health"
echo
echo "logs: $RUN/gotrue.log  $RUN/postgrest.log  $RUN/proxy.log"
