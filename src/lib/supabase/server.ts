import { createServerClient } from '@supabase/ssr';
import { cookies } from 'next/headers';
import { schemaOptions, type SchemaClient } from './schema';

export async function createClient(): Promise<SchemaClient> {
  const cookieStore = await cookies();

  return createServerClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    {
      // The schema option is runtime-only; the cast narrows the static
      // type back to the app-wide alias (see schema.ts).
      db: schemaOptions().db,
      cookies: {
        getAll() {
          return cookieStore.getAll();
        },
        setAll(cookiesToSet) {
          try {
            cookiesToSet.forEach(({ name, value, options }) =>
              cookieStore.set(name, value, options)
            );
          } catch {
            // The `setAll` method was called from a Server Component.
            // This can be ignored if you have middleware refreshing sessions.
          }
        },
      },
    }
  ) as SchemaClient;
}
