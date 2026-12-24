-- =============================================================================
-- Meko: let signed-in users (and server code) reach the tables added since
-- December 2026.
--
-- Supabase no longer gives new tables the automatic Data API grants that the
-- older tables have, so these tables had Row Level Security policies but no
-- table privilege for the `authenticated` role. Postgres refuses the query
-- before RLS is even checked, which showed up as HTTP 403 / "permission
-- denied for table dtc_catalog" from the mechanic PWA (the mechanic_* views
-- run as the caller) and silently broke the driver app's fuel log reads and
-- writes.
--
-- This grants only what the existing policies allow; the policies still
-- decide which rows each user sees. Signed-out visitors (anon) get nothing.
-- All other writes go through the SECURITY DEFINER functions.
--
-- Additive: grants only, no rows are changed. Safe to run twice.
-- =============================================================================

grant select on
  public.dtc_catalog,
  public.parts_catalog,
  public.verified_fixes,
  public.mechanic_availability,
  public.mechanic_reviews,
  public.service_history,
  public.fuel_logs
to authenticated;

-- Policy "Customers add own fuel logs": the driver app saves trips directly.
grant insert on public.fuel_logs to authenticated;

-- Server-side code (the dtc-explain Edge Function reads and saves AI
-- explanations in dtc_catalog) uses the secret service_role key. It bypasses
-- RLS but still needs table privileges, like it has on the older tables.
grant select, insert, update, delete on
  public.dtc_catalog,
  public.parts_catalog,
  public.verified_fixes,
  public.mechanic_availability,
  public.mechanic_reviews,
  public.service_history,
  public.fuel_logs
to service_role;
