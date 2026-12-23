// deno test --allow-env supabase/functions/dtc-explain/handler_test.ts
//
// Exercises the whole handler with Supabase REST and OpenAI faked at the
// fetch level, so it runs without network access or keys.
import { assertEquals } from 'jsr:@std/assert@1';

import { handleRequest } from './handler.ts';

const SUPABASE_URL = 'https://project.supabase.co';

interface Call {
  method: string;
  url: URL;
  headers: Headers;
  body: unknown;
}

interface FakeOptions {
  customer?: string | null;
  catalog?: string[];
  openAi?: (code: string) => Response;
}

function aiAnswer(title: string): Response {
  return Response.json({
    choices: [{
      message: {
        content: JSON.stringify({
          short_title: title,
          severity: 'MEDIUM',
          explanation: 'Plain-English explanation.',
          symptoms: ['Warning light'],
          consequences_if_ignored: ['Worse damage'],
          cost_fix_now_min: 80,
          cost_fix_now_max: 160,
          cost_if_ignored_min: 300,
          cost_if_ignored_max: 750,
        }),
      },
    }],
  });
}

/** Replaces global fetch for one test; returns the recorded calls. */
function fakeBackend(options: FakeOptions = {}): { calls: Call[]; restore: () => void } {
  const calls: Call[] = [];
  const original = globalThis.fetch;
  globalThis.fetch = (async (input: Request | URL | string, init?: RequestInit) => {
    const request = new Request(input, init);
    const url = new URL(request.url);
    const text = await request.text();
    const body = text ? JSON.parse(text) : null;
    calls.push({ method: request.method, url, headers: request.headers, body });

    if (url.hostname === 'api.openai.com') {
      const code = /fault code: (\w+)/.exec(body.messages[1].content)![1];
      return (options.openAi ?? ((c: string) => aiAnswer(`Title for ${c}`)))(code);
    }
    if (url.pathname === '/rest/v1/rpc/current_customer_user_id') {
      return Response.json(options.customer === undefined ? 'user-1' : options.customer);
    }
    if (url.pathname === '/rest/v1/dtc_catalog' && request.method === 'GET') {
      return Response.json((options.catalog ?? []).map((code) => ({ code })));
    }
    if (url.pathname === '/rest/v1/dtc_catalog' && request.method === 'POST') {
      return new Response(null, { status: 201 });
    }
    if (url.pathname === '/rest/v1/error_logs') {
      return new Response(null, { status: 201 });
    }
    return new Response('unexpected', { status: 500 });
  }) as typeof fetch;
  return { calls, restore: () => (globalThis.fetch = original) };
}

function setEnv(openAiKey: string | null = 'sk-test') {
  Deno.env.set('SUPABASE_URL', SUPABASE_URL);
  Deno.env.set('SUPABASE_PUBLISHABLE_KEYS', JSON.stringify({ default: 'sb_publishable_test' }));
  Deno.env.set('SUPABASE_SECRET_KEYS', JSON.stringify({ default: 'sb_secret_test' }));
  if (openAiKey) Deno.env.set('OPENAI_API_KEY', openAiKey);
  else Deno.env.delete('OPENAI_API_KEY');
  Deno.env.delete('OPENAI_MODEL');
}

function post(body: unknown, authorization: string | null = 'Bearer user-jwt'): Request {
  const headers = new Headers({ 'Content-Type': 'application/json' });
  if (authorization) headers.set('Authorization', authorization);
  return new Request('http://localhost/dtc-explain', {
    method: 'POST',
    headers,
    body: JSON.stringify(body),
  });
}

const openAiCalls = (calls: Call[]) => calls.filter((c) => c.url.hostname === 'api.openai.com');
const saves = (calls: Call[]) =>
  calls.filter((c) => c.url.pathname === '/rest/v1/dtc_catalog' && c.method === 'POST');
const errorLogs = (calls: Call[]) => calls.filter((c) => c.url.pathname === '/rest/v1/error_logs');

Deno.test('rejects callers without a session', async () => {
  setEnv();
  const fake = fakeBackend();
  try {
    const response = await handleRequest(post({ codes: ['P0171'] }, null));
    assertEquals(response.status, 401);
    assertEquals(fake.calls.length, 0);
  } finally {
    fake.restore();
  }
});

Deno.test('rejects signed-in users who are not Meko customers', async () => {
  setEnv();
  const fake = fakeBackend({ customer: null });
  try {
    const response = await handleRequest(post({ codes: ['P0171'] }));
    assertEquals(response.status, 403);
    assertEquals(fake.calls[0].headers.get('Authorization'), 'Bearer user-jwt', 'checked as the caller');
    assertEquals(openAiCalls(fake.calls).length, 0);
  } finally {
    fake.restore();
  }
});

Deno.test('catalogued codes never reach OpenAI', async () => {
  setEnv();
  const fake = fakeBackend({ catalog: ['P0171', 'P0420'] });
  try {
    const response = await handleRequest(post({ codes: ['p0420', 'P0171'] }));
    assertEquals(response.status, 200);
    assertEquals(await response.json(), { created: [], existing: ['P0171', 'P0420'], failed: [] });
    assertEquals(openAiCalls(fake.calls).length, 0);
    assertEquals(saves(fake.calls).length, 0);
  } finally {
    fake.restore();
  }
});

Deno.test('missing codes are explained once and saved as ai_generated', async () => {
  setEnv();
  const fake = fakeBackend({ catalog: ['P0420'] });
  try {
    const response = await handleRequest(post({ codes: ['P0420', 'P0136', 'P0156'] }));
    assertEquals(await response.json(), {
      created: ['P0136', 'P0156'],
      existing: ['P0420'],
      failed: [],
    });

    const ai = openAiCalls(fake.calls);
    assertEquals(ai.length, 2);
    assertEquals(ai[0].headers.get('Authorization'), 'Bearer sk-test');
    assertEquals((ai[0].body as { model: string }).model, 'gpt-5-mini');

    const saved = saves(fake.calls);
    assertEquals(saved.length, 2);
    const row = saved[0].body as Record<string, unknown>;
    assertEquals(row.code, 'P0136');
    assertEquals(row.source, 'ai_generated');
    assertEquals(row.short_title, 'Title for P0136');
    assertEquals(row.cost_fix_now_max, 160);
    assertEquals(saved[0].url.searchParams.get('on_conflict'), 'code');
    assertEquals(saved[0].headers.get('apikey'), 'sb_secret_test', 'saved with the secret key');
    assertEquals(
      (saved[0].headers.get('Prefer') ?? '').includes('resolution=ignore-duplicates'),
      true,
      'never overwrites a row added meanwhile',
    );
  } finally {
    fake.restore();
  }
});

Deno.test('an OpenAI failure is logged and reported per code', async () => {
  setEnv();
  const fake = fakeBackend({
    openAi: (code) =>
      code === 'P0156'
        ? Response.json({ error: { message: 'Rate limit reached' } }, { status: 429 })
        : aiAnswer('ok'),
  });
  try {
    const response = await handleRequest(post({ codes: ['P0136', 'P0156'] }));
    assertEquals(await response.json(), { created: ['P0136'], existing: [], failed: ['P0156'] });
    const logs = errorLogs(fake.calls);
    assertEquals(logs.length, 1);
    assertEquals(
      (logs[0].body as { log: string }).log,
      'dtc-explain failed: P0156: OpenAI 429: Rate limit reached',
    );
  } finally {
    fake.restore();
  }
});

Deno.test('without OPENAI_API_KEY nothing is generated and it says why', async () => {
  setEnv(null);
  const fake = fakeBackend();
  try {
    const response = await handleRequest(post({ codes: ['P0136'] }));
    assertEquals(response.status, 503);
    assertEquals((await response.json()).failed, ['P0136']);
    assertEquals(openAiCalls(fake.calls).length, 0);
    assertEquals(errorLogs(fake.calls).length, 1);
  } finally {
    fake.restore();
  }
});

Deno.test('limits how many codes one request may ask about', async () => {
  setEnv();
  const fake = fakeBackend();
  try {
    const codes = Array.from({ length: 11 }, (_, i) => `P01${String(i).padStart(2, '0')}`);
    const response = await handleRequest(post({ codes }));
    assertEquals(response.status, 400);
    assertEquals(openAiCalls(fake.calls).length, 0);
  } finally {
    fake.restore();
  }
});
