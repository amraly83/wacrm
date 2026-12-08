// ============================================================
// The one place the Postgres schema name is resolved.
//
// wacrm normally owns `public`. A self-hosted Supabase that already
// has data in `public` (another app on the same instance) can give
// wacrm a private schema instead -- see schema-isolation/README.md.
// Set SUPABASE_SCHEMA to that name and every client here is scoped
// to it; leave it unset and behaviour is unchanged.
//
// Two rules for callers:
//   1. Get the client from src/lib/supabase/{client,server}.ts or an
//      admin-client, never construct one inline, or the schema will
//      silently default to public for that code path.
//   2. Realtime subscriptions must pass the same schema, which is why
//      this module is safe to import from both server and client.
// ============================================================

import { createClient, type SupabaseClient } from '@supabase/supabase-js';

/**
 * The client type the rest of the app already uses.
 *
 * `SupabaseClient`'s schema type parameter is compile-time only; the
 * schema a request actually targets comes from the `db.schema` option
 * passed at construction. Keeping this alias equal to the default type
 * means the ~60 call sites that expect `SupabaseClient` keep compiling
 * unchanged, while the client is still bound to SUPABASE_SCHEMA at
 * runtime.
 */
export type SchemaClient = SupabaseClient;

/**
 * The schema every wacrm table and function lives in.
 *
 * `public` unless SUPABASE_SCHEMA says otherwise. Validated rather
 * than interpolated blindly: the value reaches Postgres as a schema
 * qualifier on every query, so a typo or an injection attempt should
 * fail loudly at startup rather than produce confusing 404s.
 */
export function resolveSchema(): string {
  const raw = process.env.SUPABASE_SCHEMA?.trim();
  if (!raw || raw === 'public') return 'public';
  if (!/^[a-z_][a-z0-9_]{0,62}$/.test(raw)) {
    throw new Error(
      `SUPABASE_SCHEMA=${JSON.stringify(raw)} is not a valid Postgres schema name`
    );
  }
  return raw;
}

/** Options fragment for supabase-js / supabase-ssr clients. */
export function schemaOptions(): { db: { schema: string } } {
  return { db: { schema: resolveSchema() } };
}

/** Service-role client. Bypasses RLS; callers must scope by account.
 *
 * The explicit `string` schema parameter (default is `'public'`) keeps
 * the return type honest: with the default, returning a client bound to
 * a different schema is a type error. Callers only use the untyped
 * `.from()`, so widening here loses no safety. */
export function createAdminClient(): SchemaClient {
  return createClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.SUPABASE_SERVICE_ROLE_KEY!,
    schemaOptions()
  ) as SchemaClient;
}
