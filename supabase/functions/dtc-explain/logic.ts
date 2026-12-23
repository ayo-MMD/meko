// Pure helpers for the dtc-explain Edge Function (no I/O, unit-tested in
// logic_test.ts).

/** Most codes one request may ask about. */
export const MAX_CODES = 10;

const DTC_PATTERN = /^[PCBU][0-3][0-9A-F]{3}$/;

/** Upper-cased, trimmed, valid OBD-II codes, de-duplicated and sorted. */
export function normalizeCodes(input: unknown): string[] {
  if (!Array.isArray(input)) return [];
  const codes = new Set<string>();
  for (const value of input) {
    if (typeof value !== 'string') continue;
    const code = value.trim().toUpperCase();
    if (DTC_PATTERN.test(code)) codes.add(code);
  }
  return [...codes].sort();
}

/**
 * Manufacturer-specific codes (P1xxx, P3xxx, B1/B2, C1/C2, U1/U2) mean
 * different things on different makes.
 */
export function isManufacturerSpecific(code: string): boolean {
  const system = code[0];
  const digit = code[1];
  if (system === 'P') return digit === '1' || digit === '3';
  return digit === '1' || digit === '2';
}

export const SYSTEM_PROMPT = `You write entries for Meko's catalogue of OBD-II fault codes. Drivers in the UK read them in the Meko app after their car reports a code.

Write for a driver with no mechanical knowledge: plain English, British spelling, no jargon (explain any technical word you must use), calm and factual.

Fields:
- short_title: what the code means, at most 60 characters, e.g. "System too lean (Bank 1)".
- severity: HIGH if continuing to drive is unsafe or likely to cause serious damage soon; MEDIUM if it should be fixed within a few weeks; LOW if it is minor or mainly affects emissions.
- explanation: 2 to 4 sentences on what is wrong and the most common causes.
- symptoms: 2 to 5 short things the driver may notice.
- consequences_if_ignored: 2 to 4 short things that can happen if they keep driving without fixing it.
- cost_fix_now_min / cost_fix_now_max: typical total price in GBP (parts, labour and VAT) at a UK independent garage for the most likely repair, in whole pounds.
- cost_if_ignored_min / cost_if_ignored_max: typical total price in GBP of the likely damage if it is ignored, in whole pounds; at least the fix-now range.

The code is generic across cars unless the user says it is manufacturer-specific; in that case give the usual meaning and say that the exact meaning depends on the manufacturer. Never invent false precision; give ranges.`;

/** JSON Schema for OpenAI Structured Outputs (strict mode). */
export const ENTRY_SCHEMA = {
  type: 'object',
  additionalProperties: false,
  required: [
    'short_title',
    'severity',
    'explanation',
    'symptoms',
    'consequences_if_ignored',
    'cost_fix_now_min',
    'cost_fix_now_max',
    'cost_if_ignored_min',
    'cost_if_ignored_max',
  ],
  properties: {
    short_title: { type: 'string' },
    severity: { type: 'string', enum: ['HIGH', 'MEDIUM', 'LOW'] },
    explanation: { type: 'string' },
    symptoms: { type: 'array', items: { type: 'string' } },
    consequences_if_ignored: { type: 'array', items: { type: 'string' } },
    cost_fix_now_min: { type: 'number' },
    cost_fix_now_max: { type: 'number' },
    cost_if_ignored_min: { type: 'number' },
    cost_if_ignored_max: { type: 'number' },
  },
} as const;

/** Chat Completions request body for one code. */
export function buildOpenAiRequest(
  code: string,
  model: string,
): Record<string, unknown> {
  const note = isManufacturerSpecific(code)
    ? ' This is a manufacturer-specific code.'
    : '';
  const request: Record<string, unknown> = {
    model,
    messages: [
      { role: 'system', content: SYSTEM_PROMPT },
      { role: 'user', content: `OBD-II fault code: ${code}.${note}` },
    ],
    response_format: {
      type: 'json_schema',
      json_schema: {
        name: 'dtc_catalog_entry',
        strict: true,
        schema: ENTRY_SCHEMA,
      },
    },
  };
  // Reasoning models: keep answers quick and cheap.
  if (/^(gpt-5|o\d)/.test(model)) request.reasoning_effort = 'low';
  return request;
}

export interface CatalogEntry {
  short_title: string;
  severity: 'HIGH' | 'MEDIUM' | 'LOW';
  explanation: string;
  symptoms: string[];
  consequences_if_ignored: string[];
  cost_fix_now_min: number | null;
  cost_fix_now_max: number | null;
  cost_if_ignored_min: number | null;
  cost_if_ignored_max: number | null;
}

function text(value: unknown, field: string, maxLength: number): string {
  if (typeof value !== 'string' || value.trim() === '') {
    throw new Error(`AI answer is missing ${field}`);
  }
  const trimmed = value.trim().replace(/\s+/g, ' ');
  return trimmed.length > maxLength
    ? `${trimmed.slice(0, maxLength - 1).trimEnd()}…`
    : trimmed;
}

function list(value: unknown, maxItems: number): string[] {
  if (!Array.isArray(value)) return [];
  return value
    .filter((item): item is string => typeof item === 'string')
    .map((item) => item.trim().replace(/\s+/g, ' '))
    .filter((item) => item.length > 0)
    .map((item) => (item.length > 200 ? `${item.slice(0, 199)}…` : item))
    .slice(0, maxItems);
}

function pounds(value: unknown): number | null {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) {
    return null;
  }
  return Math.min(Math.round(value), 100000);
}

function range(min: unknown, max: unknown): [number | null, number | null] {
  const low = pounds(min);
  const high = pounds(max);
  if (low !== null && high !== null && low > high) return [high, low];
  return [low, high];
}

/** Validates and tidies the model's JSON into a catalogue row. */
export function parseCatalogEntry(content: string): CatalogEntry {
  let raw: Record<string, unknown>;
  try {
    raw = JSON.parse(content);
  } catch {
    throw new Error('AI answer is not valid JSON');
  }
  if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error('AI answer is not a JSON object');
  }

  const severity = String(raw.severity ?? '').toUpperCase();
  if (severity !== 'HIGH' && severity !== 'MEDIUM' && severity !== 'LOW') {
    throw new Error(`AI answer has an unknown severity: ${raw.severity}`);
  }

  const [fixMin, fixMax] = range(raw.cost_fix_now_min, raw.cost_fix_now_max);
  const [ignoredMin, ignoredMax] = range(
    raw.cost_if_ignored_min,
    raw.cost_if_ignored_max,
  );

  return {
    short_title: text(raw.short_title, 'short_title', 80),
    severity,
    explanation: text(raw.explanation, 'explanation', 1200),
    symptoms: list(raw.symptoms, 6),
    consequences_if_ignored: list(raw.consequences_if_ignored, 6),
    cost_fix_now_min: fixMin,
    cost_fix_now_max: fixMax,
    cost_if_ignored_min: ignoredMin,
    cost_if_ignored_max: ignoredMax,
  };
}
