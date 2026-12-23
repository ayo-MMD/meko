// Request handler for the dtc-explain Edge Function (see index.ts).
import { createClient, type SupabaseClient } from 'npm:@supabase/supabase-js@2';

import {
  buildOpenAiRequest,
  type CatalogEntry,
  MAX_CODES,
  normalizeCodes,
  parseCatalogEntry,
} from './logic.ts';

const OPENAI_URL = 'https://api.openai.com/v1/chat/completions';
const OPENAI_TIMEOUT_MS = 45_000;

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers':
    'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}

/** New-style key (`{"default": "..."}` JSON) or the legacy variable. */
function apiKey(jsonVariable: string, legacyVariable: string): string | undefined {
  const raw = Deno.env.get(jsonVariable);
  if (raw) {
    try {
      const keys = JSON.parse(raw);
      if (typeof keys?.default === 'string' && keys.default) return keys.default;
    } catch {
      // fall through to the legacy variable
    }
  }
  return Deno.env.get(legacyVariable) || undefined;
}

/** Same table the app logs to; messages never contain personal data. */
async function logError(admin: SupabaseClient, message: string): Promise<void> {
  console.error(message);
  try {
    await admin.from('error_logs').insert({ log: `dtc-explain failed: ${message}` });
  } catch {
    // logging must never break the request
  }
}

async function askOpenAi(
  code: string,
  openAiKey: string,
  model: string,
): Promise<CatalogEntry> {
  const response = await fetch(OPENAI_URL, {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${openAiKey}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify(buildOpenAiRequest(code, model)),
    signal: AbortSignal.timeout(OPENAI_TIMEOUT_MS),
  });
  const body = await response.json().catch(() => null);
  if (!response.ok) {
    const reason = body?.error?.message ?? `HTTP ${response.status}`;
    throw new Error(`OpenAI ${response.status}: ${reason}`);
  }
  const message = body?.choices?.[0]?.message;
  if (message?.refusal) throw new Error(`OpenAI refused: ${message.refusal}`);
  if (typeof message?.content !== 'string') {
    throw new Error('OpenAI returned no content');
  }
  return parseCatalogEntry(message.content);
}

export async function handleRequest(req: Request): Promise<Response> {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  if (req.method !== 'POST') return json({ error: 'Use POST' }, 405);

  const url = Deno.env.get('SUPABASE_URL');
  const publishableKey = apiKey('SUPABASE_PUBLISHABLE_KEYS', 'SUPABASE_ANON_KEY');
  const secretKey = apiKey('SUPABASE_SECRET_KEYS', 'SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !publishableKey || !secretKey) {
    console.error('dtc-explain: Supabase URL or keys are not available');
    return json({ error: 'Server is not configured' }, 500);
  }

  // Only signed-in Meko customers may trigger (paid) AI lookups.
  const authorization = req.headers.get('Authorization') ?? '';
  if (!authorization.startsWith('Bearer ')) {
    return json({ error: 'Sign in first' }, 401);
  }
  const caller = createClient(url, publishableKey, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: customerUserId, error: callerError } = await caller.rpc(
    'current_customer_user_id',
  );
  if (callerError || !customerUserId) {
    return json({ error: 'Not signed in as a Meko customer' }, 403);
  }

  let payload: unknown;
  try {
    payload = await req.json();
  } catch {
    return json({ error: 'Body must be JSON: {"codes": [...]}' }, 400);
  }
  const codes = normalizeCodes((payload as { codes?: unknown })?.codes);
  if (codes.length > MAX_CODES) {
    return json({ error: `At most ${MAX_CODES} codes per request` }, 400);
  }
  if (codes.length === 0) return json({ created: [], existing: [], failed: [] });

  const admin = createClient(url, secretKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const { data: known, error: knownError } = await admin
    .from('dtc_catalog')
    .select('code')
    .in('code', codes);
  if (knownError) {
    await logError(admin, `reading dtc_catalog: ${knownError.message}`);
    return json({ error: 'Could not read the fault catalogue' }, 500);
  }
  const existing = new Set((known ?? []).map((row: { code: string }) => row.code));
  const missing = codes.filter((code) => !existing.has(code));
  if (missing.length === 0) {
    return json({ created: [], existing: [...existing].sort(), failed: [] });
  }

  const openAiKey = Deno.env.get('OPENAI_API_KEY');
  if (!openAiKey) {
    await logError(admin, 'OPENAI_API_KEY is not set in Edge Function secrets');
    return json(
      { error: 'AI lookups are not configured', created: [], existing: [...existing].sort(), failed: missing },
      503,
    );
  }
  const model = Deno.env.get('OPENAI_MODEL') || 'gpt-5-mini';

  const answers = await Promise.allSettled(
    missing.map((code) => askOpenAi(code, openAiKey, model)),
  );

  const created: string[] = [];
  const failed: string[] = [];
  for (let i = 0; i < missing.length; i++) {
    const code = missing[i];
    const answer = answers[i];
    if (answer.status === 'rejected') {
      failed.push(code);
      await logError(admin, `${code}: ${answer.reason?.message ?? answer.reason}`);
      continue;
    }
    // ignoreDuplicates: a row added meanwhile (by hand or a parallel request)
    // is kept as it is.
    const { error } = await admin
      .from('dtc_catalog')
      .upsert(
        { code, ...answer.value, source: 'ai_generated' },
        { onConflict: 'code', ignoreDuplicates: true },
      );
    if (error) {
      failed.push(code);
      await logError(admin, `${code}: saving to dtc_catalog: ${error.message}`);
    } else {
      created.push(code);
    }
  }

  return json({ created, existing: [...existing].sort(), failed });
}
