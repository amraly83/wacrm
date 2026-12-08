import { createAdminClient, type SchemaClient } from '@/lib/supabase/schema';
import type { SupabaseClient } from '@supabase/supabase-js';

// Lazy, shared service-role client for the Flows engine.
// Mirrors src/lib/automations/admin-client.ts — same shape so anyone
// reading either file picks up the convention immediately.
let _adminClient: SchemaClient | null = null;

export function supabaseAdmin(): SchemaClient {
  if (!_adminClient) _adminClient = createAdminClient();
  return _adminClient;
}
