-- =============================================================================
-- Fix: register_customer_vehicle failed with
--   "invalid input value for enum connection_type: \"VGATE\""
-- because this database spells the Vgate label of public.connection_type
-- differently. The function now looks the label up (case-insensitively) and
-- falls back to the column default when there is none, so registering the
-- car never fails on the connection type.
--
-- Replaces the function from 20261130190000_register_vehicle_and_error_logs.sql
-- (same signature and behaviour otherwise). Safe to re-run.
-- =============================================================================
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
  v_vgate public.connection_type;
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

  -- The Vgate label exactly as this database's enum spells it (or NULL).
  select e.enumlabel::text::public.connection_type into v_vgate
  from pg_catalog.pg_enum e
  where e.enumtypid = 'public.connection_type'::regtype
    and upper(replace(e.enumlabel, '_', '')) like 'VGATE%'
  order by e.enumsortorder
  limit 1;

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
          connection_type = coalesce(v_vgate, v.connection_type)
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
    if v_vgate is not null then
      insert into public.vehicle (user_id, customer_id, vin, connection_type)
      values (v_user_id, v_customer_id, v_vin, v_vgate)
      returning id into v_vehicle_id;
    else
      insert into public.vehicle (user_id, customer_id, vin)
      values (v_user_id, v_customer_id, v_vin)
      returning id into v_vehicle_id;
    end if;
  end if;

  return v_vehicle_id;
end;
$$;

revoke all on function public.register_customer_vehicle(text) from public, anon;
grant execute on function public.register_customer_vehicle(text) to authenticated;
