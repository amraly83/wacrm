import { createBrowserClient } from '@supabase/ssr';
import { schemaOptions, type SchemaClient } from './schema';

// Singleton instance — one client shared across the whole browser session.
// Creating multiple clients causes auth-lock contention ("Lock was released
// because another request stole it") and intermittent fetch failures.
//
// The `string` schema parameter (default `'public'`) lets this hold a
// client bound to SUPABASE_SCHEMA, which may not be public.
let browserClient: SchemaClient | undefined;

export function createClient(): SchemaClient {
  if (browserClient) return browserClient;

  browserClient = createBrowserClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    schemaOptions()
  ) as SchemaClient;

  return browserClient;
}
