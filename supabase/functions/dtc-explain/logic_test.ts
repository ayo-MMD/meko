// deno test supabase/functions/dtc-explain/logic_test.ts
import {
  assertEquals,
  assertThrows,
} from 'jsr:@std/assert@1';

import {
  buildOpenAiRequest,
  ENTRY_SCHEMA,
  isManufacturerSpecific,
  normalizeCodes,
  parseCatalogEntry,
} from './logic.ts';

Deno.test('normalizeCodes keeps valid codes, upper-cased, unique, sorted', () => {
  assertEquals(
    normalizeCodes([' p0171', 'P0420', 'P0171', 'junk', 42, 'P9999', 'u0100']),
    ['P0171', 'P0420', 'U0100'],
  );
  assertEquals(normalizeCodes('P0171'), []);
  assertEquals(normalizeCodes(undefined), []);
});

Deno.test('manufacturer-specific codes are flagged', () => {
  assertEquals(isManufacturerSpecific('P0171'), false);
  assertEquals(isManufacturerSpecific('P2096'), false);
  assertEquals(isManufacturerSpecific('P1135'), true);
  assertEquals(isManufacturerSpecific('P3400'), true);
  assertEquals(isManufacturerSpecific('B1000'), true);
  assertEquals(isManufacturerSpecific('U0100'), false);
});

Deno.test('request uses strict structured output; reasoning effort only for reasoning models', () => {
  const request = buildOpenAiRequest('P1135', 'gpt-5-mini');
  assertEquals(request.model, 'gpt-5-mini');
  assertEquals(request.reasoning_effort, 'low');
  const format = request.response_format as {
    json_schema: { strict: boolean; schema: unknown };
  };
  assertEquals(format.json_schema.strict, true);
  assertEquals(format.json_schema.schema, ENTRY_SCHEMA);
  const messages = request.messages as { content: string }[];
  assertEquals(messages[1].content, 'OBD-II fault code: P1135. This is a manufacturer-specific code.');

  assertEquals(buildOpenAiRequest('P0171', 'gpt-4o-mini').reasoning_effort, undefined);
});

Deno.test('every schema property is required (strict mode rule)', () => {
  assertEquals(
    [...ENTRY_SCHEMA.required].sort(),
    Object.keys(ENTRY_SCHEMA.properties).sort(),
  );
});

Deno.test('parseCatalogEntry tidies a good answer', () => {
  const entry = parseCatalogEntry(JSON.stringify({
    short_title: '  System too lean   (Bank 1) ',
    severity: 'high',
    explanation: 'Too much air.',
    symptoms: ['Rough idle', '', 7, 'Hesitation'],
    consequences_if_ignored: ['Damaged spark plugs'],
    cost_fix_now_min: 160.4,
    cost_fix_now_max: 80,
    cost_if_ignored_min: 300,
    cost_if_ignored_max: -5,
  }));
  assertEquals(entry.short_title, 'System too lean (Bank 1)');
  assertEquals(entry.severity, 'HIGH');
  assertEquals(entry.symptoms, ['Rough idle', 'Hesitation']);
  assertEquals([entry.cost_fix_now_min, entry.cost_fix_now_max], [80, 160], 'swapped and rounded');
  assertEquals([entry.cost_if_ignored_min, entry.cost_if_ignored_max], [300, null], 'negative dropped');
});

Deno.test('parseCatalogEntry rejects unusable answers', () => {
  assertThrows(() => parseCatalogEntry('not json'), Error, 'not valid JSON');
  assertThrows(() => parseCatalogEntry('[]'), Error, 'not a JSON object');
  assertThrows(
    () => parseCatalogEntry(JSON.stringify({ short_title: 'x', severity: 'URGENT', explanation: 'y' })),
    Error,
    'unknown severity',
  );
  assertThrows(
    () => parseCatalogEntry(JSON.stringify({ short_title: ' ', severity: 'LOW', explanation: 'y' })),
    Error,
    'missing short_title',
  );
});
