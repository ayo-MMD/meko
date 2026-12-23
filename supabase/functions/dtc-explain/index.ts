// dtc-explain: fills Meko's fault catalogue (dtc_catalog) for codes it does
// not know yet, by asking OpenAI once per code.
//
// Called by the driver app after record_fault_scan() reports "missing" codes.
// The OpenAI key lives in this function's secrets (OPENAI_API_KEY), never in
// the app. Codes already in the catalogue (hand-added or generated earlier)
// are never sent to OpenAI again. Optional secret: OPENAI_MODEL (default
// gpt-5-mini).
//
// Request:  POST { "codes": ["P0171", ...] }   (signed-in Meko customer)
// Response: { "created": [...], "existing": [...], "failed": [...] }
//
// Deploy with JWT verification off (the handler checks the caller itself, so
// it also works with the new publishable keys):
//   supabase functions deploy dtc-explain --no-verify-jwt
import { handleRequest } from './handler.ts';

Deno.serve(handleRequest);
