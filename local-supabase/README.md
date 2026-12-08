# Local Supabase without Docker (PostgREST + GoTrue + WSL Postgres)

Runs the app against a local database when Docker isn't available and
the hosted Supabase is off-limits.

## What works

| Feature                                        | Local                        |
| ---------------------------------------------- | ---------------------------- |
| Signup / login / sessions                      | yes (GoTrue)                 |
| Every `.from()` / `.rpc()` query, RLS enforced | yes (PostgREST)              |
| Contacts, pipelines, broadcasts, inbox reads   | yes                          |
| File uploads (avatars, media)                  | **no** — no Storage service  |
| Live inbox updates (`postgres_changes`)        | **no** — no Realtime service |

Uploads and live updates degrade; nothing throws. Everything else is
the real code path.

## Verified end to end

```
signup:   200
profiles: 200 [{"email": "e2e-…@test.local", "account_role": "owner"}]
accounts: 200 [{"id": "376f…", "name": "e2e-…@test.local"}]
```

That exercises GoTrue issuing a JWT, PostgREST verifying it, `auth.uid()`
resolving inside the RLS policies, and the `handle_new_user` trigger
creating the account and owner profile.

## Run it

```bash
# one time: fetch the two binaries into /opt/wacrm-local/bin
#   postgrest v12  https://github.com/PostgREST/postgrest/releases
#   gotrue         https://github.com/supabase/auth/releases  (amd64.tar.xz)

sudo bash local-supabase/setup-local.sh            # provision + start
sudo bash local-supabase/setup-local.sh --stop     # stop
sudo bash local-supabase/setup-local.sh --reset    # drop wacrm_local, rebuild
```

Then `.env.local`:

```dotenv
NEXT_PUBLIC_SUPABASE_URL=http://localhost:54321
NEXT_PUBLIC_SUPABASE_ANON_KEY=<any non-empty string>
SUPABASE_SERVICE_ROLE_KEY=<any non-empty string>
```

The anon/service keys are not checked locally — PostgREST is configured
with `db-anon-role = anon` and the app's JWTs come from GoTrue. Keep
`SUPABASE_SCHEMA` unset: the local database is dedicated, so `public` is
correct.

## What the script sets up

- Database `wacrm_local`, role `authenticator` (PostgREST) and
  `supabase_auth_admin` (GoTrue), plus `anon` / `authenticated` /
  `service_role`.
- `auth` schema — **GoTrue creates and owns it** via its own startup
  migrations. The script only creates the schema and waits for
  `auth.users` before running wacrm's migrations, because 001 needs it.
- `storage` schema — minimal `buckets` / `objects` so migrations
  008/016/023 apply. No Storage server serves it.
- `supabase_realtime` publication — exists so migrations apply; nothing
  listens.
- All 58 migrations into `public`, in order.

## Five things that are not obvious

Each of these cost a debugging cycle; they are the difference between
"starts" and "works":

| Setting                                        | Why                                                                                                                                        |
| ---------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| `GOTRUE_JWT_DEFAULT_GROUP_NAME=authenticated`  | Without it the JWT's `role` claim is empty and PostgREST runs `SET ROLE ''` → `role "" does not exist`.                                    |
| `jwt-role-claim-key = ".role"`                 | GoTrue signs the role at the JWT top level; PostgREST's default reads it from inside a claims map.                                         |
| `?search_path=auth` on GoTrue's `DATABASE_URL` | GoTrue expects `users` to resolve to `auth.users`.                                                                                         |
| Proxy strips `/auth/v1` and `/rest/v1`         | Hosted Supabase's Kong does this; GoTrue serves `/health`, PostgREST serves `/profiles`.                                                   |
| Proxy answers CORS preflight                   | GoTrue's `OPTIONS` is a bare 204 with no `Access-Control-Allow-Origin`; the browser blocks signup and the app reports **Failed to fetch**. |

The CORS one is invisible from the terminal: `curl` sends no `Origin`, so
`smoke-test.py` passed while the browser failed. The proxy now terminates
`OPTIONS` (reflecting the request's origin and headers) and replaces the
`Access-Control-*` headers on forwarded responses, which is what Kong's
cors plugin does for a hosted stack.

## Ports

| Port  | Process     | Purpose                             |
| ----- | ----------- | ----------------------------------- |
| 54321 | `proxy.py`  | what the app talks to, one base URL |
| 9999  | `gotrue`    | auth                                |
| 54320 | `postgrest` | REST                                |

Logs: `/opt/wacrm-local/{gotrue,postgrest,proxy}.log`.

## Health check

```bash
python3 local-supabase/smoke-test.py
```

Three lines, expecting `200` on each.
