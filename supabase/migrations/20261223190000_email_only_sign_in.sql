-- =============================================================================
-- Meko: drivers sign in with their email alone.
--
-- Before: the app sent garage ID + username to verify_and_activate_customer,
-- which returned the customer's email address to the caller and marked them
-- ACTIVE. Anyone holding the app's public key could therefore look up a
-- customer's email and flip their "joined" status without signing in.
--
-- After: the driver types their own email and the app sends the Magic Link
-- straight to it. Only the owner of that inbox can sign in, and the database
-- never reveals an address. Once signed in, the app calls
-- activate_my_customer_account(), which marks THAT customer (found from the
-- verified email in their session) as ACTIVE.
--
-- verify_and_activate_customer is kept (nothing is dropped) but can no longer
-- be called from the apps. Install the new driver app build BEFORE running
-- this, because older builds still sign in through that function.
--
-- Additive: no rows are changed by running this file. Safe to run twice.
-- =============================================================================

-- Called by the driver app right after a Magic Link sign-in.
-- Returns true when the session belongs to a Meko customer (and marks them
-- ACTIVE if they weren't already), false when no customer uses that email.
create or replace function public.activate_my_customer_account()
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_user_id uuid := public.current_customer_user_id();
begin
  -- Only customers: a mechanic's own login has a user row but no customer row.
  if v_user_id is null
     or not exists (select 1 from public.customer c where c.user_id = v_user_id) then
    return false;
  end if;

  update public."user"
  set status = 'ACTIVE'
  where id = v_user_id
    and status is distinct from 'ACTIVE';

  return true;
end;
$$;

revoke all on function public.activate_my_customer_account() from public, anon;
grant execute on function public.activate_my_customer_account() to authenticated;

-- Close the old lookup. It was created in the dashboard, so only touch it if
-- it exists (keeps this file runnable on a fresh database too).
do $$
begin
  if to_regprocedure('public.verify_and_activate_customer(text, text)') is not null then
    revoke execute on function public.verify_and_activate_customer(text, text)
      from public, anon, authenticated;
  end if;
end;
$$;
