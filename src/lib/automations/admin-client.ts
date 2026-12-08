import { createAdminClient, type SchemaClient } from '@/lib/supabase/schema';
import type { SupabaseClient } from '@supabase/supabase-js';

// Lazy, shared service-role client for automation engine work.
// Mirrors the pattern used by the webhook handler
// (src/app/api/whatsapp/webhook/route.ts).
let _adminClient: SchemaClient | null = null;

export function supabaseAdmin(): SchemaClient {
  if (!_adminClient) _adminClient = createAdminClient();
  return _adminClient;
}
