-- =============================================================================
-- Meko: register the connected car for the signed-in customer, and let the
-- app write to error_logs.
--
-- Requires 20261129130000_customer_magic_link_rls.sql
-- (public.current_customer_user_id()).
--
-- Run once in Supabase -> SQL Editor. Safe to re-run.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. register_customer_vehicle(p_vin)
--
-- Called by the app after connecting to the Vgate, with the VIN it read from
-- the car (Mode 09 PID 02), or NULL when the car doesn't report one.
-- Returns the vehicle id to use for fault notifications:
--   a. the customer's vehicle with this VIN, if any;
--   b. otherwise the customer's oldest vehicle that has no VIN yet (e.g. one
--      the garage created), which is claimed for this VIN;
--   c. without a VIN: the customer's oldest vehicle, if any;
--   d. otherwise a new vehicle (connection_type VGATE).
--
-- SECURITY DEFINER so customers don't need INSERT/UPDATE rights on vehicle;
-- it only ever touches vehicles of the caller (resolved from the verified
-- JWT email), so a customer can't create or modify anyone else's vehicle.
-- If the customer belongs to several garages, the vehicle is linked to their
-- oldest customer record.
-- -----------------------------------------------------------------------------
create or replace function public.register_customer_vehicle(p_vin text default null)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_user_id uuid := public.current_customer_user_id();
  v_customer_id uuid;
  v_vin text := nullif(upper(btrim(p_vin)), '');
  v_vehicle_id uuid;
begin
  if v_user_id is null then
    raise exception 'Not signed in as a Meko customer' using errcode = '42501';
  end if;

  if v_vin is not null and v_vin !~ '^[A-HJ-NPR-Z0-9]{17}$' then
    raise exception 'Invalid VIN: %', v_vin using errcode = '22023';
  end if;

  select c.id into v_customer_id
  from public.customer c
  where c.user_id = v_user_id
  order by c.created_at
  limit 1;

  if v_customer_id is null then
    raise exception 'No customer record for this user' using errcode = 'P0002';
  end if;

  if v_vin is not null then
    -- a. Same VIN already on record for this customer.
    select v.id into v_vehicle_id
    from public.vehicle v
    where (v.user_id = v_user_id or v.customer_id = v_customer_id)
      and upper(v.vin) = v_vin
    order by v.created_at
    limit 1;

    -- b. Claim a vehicle the garage created without a VIN.
    if v_vehicle_id is null then
      update public.vehicle v
      set vin = v_vin,
          connection_type = 'VGATE'
      where v.id = (
        select v2.id
        from public.vehicle v2
        where (v2.user_id = v_user_id or v2.customer_id = v_customer_id)
          and v2.vin is null
        order by v2.created_at
        limit 1
      )
      returning v.id into v_vehicle_id;
    end if;
  else
    -- c. No VIN from the car: use the customer's existing vehicle.
    select v.id into v_vehicle_id
    from public.vehicle v
    where v.user_id = v_user_id or v.customer_id = v_customer_id
    order by v.created_at
    limit 1;
  end if;

  -- d. Nothing on record: register the car.
  if v_vehicle_id is null then
    insert into public.vehicle (user_id, customer_id, vin, connection_type)
    values (v_user_id, v_customer_id, v_vin, 'VGATE')
    returning id into v_vehicle_id;
  end if;

  return v_vehicle_id;
end;
$$;

revoke all on function public.register_customer_vehicle(text) from public, anon;
grant execute on function public.register_customer_vehicle(text) to authenticated;

-- -----------------------------------------------------------------------------
-- 2. error_logs: the app may WRITE log rows, but never read them.
--
-- Without an INSERT policy every ErrorLogService.log() call from the app was
-- rejected silently (it never throws), so no app errors were ever recorded.
-- -----------------------------------------------------------------------------
alter table public.error_logs enable row level security;

drop policy if exists "App can write error logs" on public.error_logs;
create policy "App can write error logs"
  on public.error_logs
  for insert
  to anon, authenticated
  with check (true);
