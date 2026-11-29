-- =============================================================================
-- Meko: let a customer signed in via Magic Link read ONLY their own profile,
-- customer record(s) and vehicles.
--
-- How it fits together
--   1. The app calls verify_and_activate_customer(garage_id, username) and
--      gets the customer's email (unchanged).
--   2. The app emails a Magic Link to that address (supabase.auth.signInWithOtp).
--   3. Opening the link signs the customer in; their JWT carries a VERIFIED
--      email claim.
--   4. The policies below match that claim to public."user".email, so the
--      customer can read their own rows and nothing else.
--
-- Run once in Supabase -> SQL Editor (or `supabase db push`). Safe to re-run.
--
-- BEFORE RUNNING
--   * Authentication -> Sign In / Providers -> Email: keep "Confirm email" ON.
--     These policies trust the JWT email claim; with confirmation off,
--     someone could sign up with a customer's address and read their data.
--   * Check RLS is enabled on these tables (all rows should be `true`):
--
--       select relname, relrowsecurity
--       from pg_class
--       where relnamespace = 'public'::regnamespace
--         and relname in ('user', 'customer', 'vehicle', 'notification');
--
--     If any is `false`, its data is currently readable by anyone with the
--     public key. Enable it with `alter table public.<name> enable row level
--     security;` only after confirming nothing else (e.g. the mechanic web
--     app) relies on unrestricted access.
-- =============================================================================

-- The public."user" id belonging to the signed-in customer (by verified email).
-- SECURITY DEFINER so policies can resolve it without recursive RLS checks.
create or replace function public.current_customer_user_id()
returns uuid
language sql
stable
security definer
set search_path = public
as $$
  select u.id
  from public."user" u
  where lower(u.email) = lower(auth.jwt() ->> 'email')
  limit 1
$$;

revoke all on function public.current_customer_user_id() from public, anon;
grant execute on function public.current_customer_user_id() to authenticated;

-- user: own row only -----------------------------------------------------------
drop policy if exists "Customers read own user row" on public."user";
create policy "Customers read own user row"
  on public."user"
  for select
  to authenticated
  using (id = public.current_customer_user_id());

-- customer: own customer record(s) only ----------------------------------------
drop policy if exists "Customers read own customer rows" on public.customer;
create policy "Customers read own customer rows"
  on public.customer
  for select
  to authenticated
  using (user_id = public.current_customer_user_id());

-- vehicle: vehicles linked to the customer's user or customer record ----------
drop policy if exists "Customers read own vehicles" on public.vehicle;
create policy "Customers read own vehicles"
  on public.vehicle
  for select
  to authenticated
  using (
    user_id = public.current_customer_user_id()
    or customer_id in (
      select c.id
      from public.customer c
      where c.user_id = public.current_customer_user_id()
    )
  );

-- notification: notifications for the customer's own vehicles ------------------
-- Lets the app skip fault codes that already have an unresolved notification,
-- so repeat scans don't send duplicates to the Make.com scenario.
-- (The scenario inserts rows with its own server-side key.)
drop policy if exists "Customers read own vehicle notifications" on public.notification;
create policy "Customers read own vehicle notifications"
  on public.notification
  for select
  to authenticated
  using (
    vehicle_id in (
      select v.id
      from public.vehicle v
      where v.user_id = public.current_customer_user_id()
         or v.customer_id in (
           select c.id
           from public.customer c
           where c.user_id = public.current_customer_user_id()
         )
    )
  );
