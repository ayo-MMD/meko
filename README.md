# Meko

Vehicle telemetry, diagnostic scanning, and real-time sensor monitoring via OBD2/BLE — built with Flutter.

## Architecture

```
lib/
├── main.dart                        # Entry point (dotenv + Supabase init)
├── app.dart                         # Root MaterialApp (Material 3)
├── core/                            # Configuration & shared foundations
│   ├── constants.dart               # BLE timeouts, table names
│   ├── env_config.dart              # .env key definitions
│   └── exceptions.dart              # Base MekoException class
├── models/                          # Data models (telemetry, DB entities)
├── services/                        # External integrations
│   ├── bluetooth_service.dart       # Vgate iCar Pro BLE engine
│   ├── error_log_service.dart       # Supabase error_logs writer
│   ├── fault_service.dart           # Fault catalogue lookup (cache first, AI on a miss)
│   ├── appointment_service.dart     # Mechanic, free slots, bookings, reviews
│   ├── fuel_log_service.dart        # Trip MPG (fuel_logs)
│   ├── supabase_service.dart        # Supabase SDK initialiser
│   └── vehicle_session.dart         # OBD link, scans, live data, reconnect
├── providers/                       # State management / business logic
├── routing/                         # Navigation configuration
├── ui/                              # Shared UI components
│   ├── theme/meko_theme.dart        # Light/dark theme definitions
│   └── widgets/                     # Reusable widget library
├── utils/                           # Helpers, formatters, extensions
└── views/                           # Feature screens (one dir per screen)

assets/
└── mockups/                         # UI design screenshots (user-provided)
```

## Getting Started

1. Copy `.env.example` to `.env` and fill in your real credentials.
2. Run `flutter pub get` to install dependencies.
3. Run `flutter run` to launch the app.

## Environment Variables

| Variable | Description |
|---|---|
| `SUPABASE_URL` | Your Supabase project URL |
| `SUPABASE_ANON_KEY` | Supabase anonymous/public key |

## Fault explanations (Supabase)

Scanned codes are looked up in the `dtc_catalog` table first. Only codes that
aren't there yet are sent to the `dtc-explain` Edge Function, which asks
OpenAI once and saves the answer (`source = 'ai_generated'`), so each code
costs one AI call ever. Add or correct rows by hand in the Table Editor
(`source` defaults to `seed_reference`).

- Schema: `supabase/migrations/20261221130000_fault_catalog_appointments_fuel.sql`
- Function: `supabase/functions/dtc-explain` — deploy with
  `supabase functions deploy dtc-explain --no-verify-jwt`
- Secret: set `OPENAI_API_KEY` (and optionally `OPENAI_MODEL`) under
  Edge Functions → Secrets in the Supabase dashboard. It never goes in `.env`.

### Reference library (CSV)

`supabase/seed/dtc_catalog.csv` holds Meko's own explanations: code, meaning,
symptoms, consequences and severity. It has no short title, costs or likely
parts, so those stay empty and the apps show the meaning in place of a title
and hide the cost tiles. After editing the CSV, regenerate the migration and
run it in the SQL Editor:

```sh
python3 tool/dtc_catalog_csv_to_sql.py supabase/seed/dtc_catalog.csv \
  > supabase/migrations/<timestamp>_dtc_catalog_reference_seed.sql
```

Blank cells (or `null`, `N/A`, `-`) are allowed: a code without a meaning is
skipped so `dtc-explain` can still explain it, a missing severity becomes
Medium, and missing lists stay empty. The migration only updates
`seed_reference` rows, so it never overwrites AI- or mechanic-written entries.

### Estimated cost to fix now

Worked out by the server each time faults load (never stored), in this order:

1. `dtc_catalog.cost_fix_now_min/max` typed in by hand (any source except
   `ai_generated`);
2. otherwise the code's `likely_parts` priced from `parts_catalog` plus the
   driver's mechanic's `mechanic_settings.labour_rate_gbp`:
   low = Σ `price_low_gbp` + rate × Σ `fitting_hours`, high = Σ `price_high_gbp`
   + rate × Σ `fitting_hours`;
3. otherwise the AI's estimate.

`likely_parts` must use `parts_catalog` names (case is ignored); unknown names
are rejected, a renamed part is renamed in every code that lists it, and a part
in use can't be deleted. Schema:
`supabase/migrations/20261223120000_parts_catalog_cost_estimate.sql`.

## Tech Stack

| Category | Package | Purpose |
|---|---|---|
| Framework | Flutter (Dart) | Cross-platform UI |
| Backend | `supabase_flutter` | Auth (Magic Link) & DB |
| Bluetooth | `flutter_blue_plus` ^1.32.0 | BLE communication |
| Environment | `flutter_dotenv` | .env variable management |
| Links | `url_launcher` | Call / email / website / directions |
| Permissions | `permission_handler` | Runtime BLE permissions |
