-- Meko: data access for the Mechanic PWA (FlutterFlow).
--
-- Additive only: new columns (with defaults), one new table, read policies,
-- views and functions. No existing row is updated or deleted and nothing is
-- dropped. Safe to run more than once (paste the whole file into the SQL
-- Editor).
--
-- How the PWA uses it
--   * Sign-in: Supabase Auth email + password. A mechanic is the
--     public.mechanic row whose public."user".email matches the signed-in
--     email (current_mechanic_id()). Create the login under Authentication ->
--     Users -> Add user with that same email, and keep "Confirm email" on.
--   * Reads: the views below (one row per card), scoped to the signed-in
--     mechanic by row-level security, plus service_history,
--     mechanic_availability, parts_catalog and dtc_catalog.
--   * Writes: the mechanic_* functions (FlutterFlow "Supabase RPC" actions).
--     Every function checks the caller is the mechanic who owns the row.

-- 1. Who is signed in --------------------------------------------------------------

-- The signed-in mechanic (by verified email), or null.
create or replace function public.current_mechanic_id()
returns uuid
language sql
stable
security definer
set search_path = public
as $$
  select m.id
  from public.mechanic m
  join public."user" u on u.id = m.user_id
  where lower(u.email) = lower(auth.jwt() ->> 'email')
  order by m.created_at
  limit 1
$$;

-- Whether a vehicle belongs to one of the signed-in mechanic's customers.
create or replace function public.mechanic_owns_vehicle(p_vehicle_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.vehicle v
    join public.customer c on c.id = v.customer_id
    where v.id = p_vehicle_id
      and c.mechanic_id = public.current_mechanic_id()
  )
$$;

-- Whether a user row is one of the signed-in mechanic's customers.
create or replace function public.mechanic_has_customer_user(p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.customer c
    where c.user_id = p_user_id
      and c.mechanic_id = public.current_mechanic_id()
  )
$$;

-- 2. New columns -------------------------------------------------------------------

-- Customer code shown on cards ("#CID-1001"). Display only: drivers still
-- join with their (separate) username. Existing customers get a code too.
create sequence if not exists public.customer_code_seq start with 1001;

alter table public.customer
  add column if not exists customer_code text not null
    default ('CID-' || nextval('public.customer_code_seq'));

create unique index if not exists customer_customer_code_key
  on public.customer (customer_code);

-- Job number shown on the job sheet ("#JB0101").
create sequence if not exists public.job_number_seq start with 101;

create or replace function public.next_job_number()
returns text
language sql
volatile
set search_path = public
as $$
  select 'JB' || lpad(n::text, greatest(4, length(n::text)), '0')
  from (select nextval('public.job_number_seq') as n) s
$$;

alter table public.appointment
  add column if not exists job_number text not null default public.next_job_number(),
  add column if not exists job_progress text,
  add column if not exists started_at timestamptz,
  add column if not exists completed_at timestamptz;

create unique index if not exists appointment_job_number_key
  on public.appointment (job_number);

comment on column public.appointment.job_progress is
  'While status = active_job: in_progress, waiting_for_parts, customer_delay or weather_delay.';

-- "Active" badge on the Vehicles page and the Active vehicles count.
alter table public.vehicle
  add column if not exists status text not null default 'active';

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'appointment_job_progress_check'
                 and conrelid = 'public.appointment'::regclass) then
    alter table public.appointment add constraint appointment_job_progress_check
      check (job_progress is null
             or job_progress in ('in_progress', 'waiting_for_parts', 'customer_delay', 'weather_delay'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'vehicle_status_check'
                 and conrelid = 'public.vehicle'::regclass) then
    alter table public.vehicle add constraint vehicle_status_check
      check (status in ('active', 'inactive'));
  end if;
end;
$$;

-- 3. service_history ---------------------------------------------------------------
create table if not exists public.service_history (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  vehicle_id uuid not null references public.vehicle (id),
  mechanic_id uuid references public.mechanic (id),
  appointment_id uuid references public.appointment (id),
  service_date date not null default ((now() at time zone 'Europe/London')::date),
  description text not null,
  constraint service_history_description check (btrim(description) <> '' and char_length(description) <= 300)
);

comment on table public.service_history is
  'Service ledger per car (vehicle page). Added by job close-out or by hand in the Mechanic PWA.';

create index if not exists service_history_vehicle_idx
  on public.service_history (vehicle_id, service_date desc);

alter table public.service_history enable row level security;

drop policy if exists "Mechanics read their customers' service history" on public.service_history;
create policy "Mechanics read their customers' service history"
  on public.service_history
  for select
  to authenticated
  using (public.mechanic_owns_vehicle(vehicle_id));

drop policy if exists "Customers read own service history" on public.service_history;
create policy "Customers read own service history"
  on public.service_history
  for select
  to authenticated
  using (public.customer_owns_vehicle(vehicle_id));

-- 4. Read policies for mechanics ------------------------------------------------------
-- Alongside the existing customer policies (either one lets a row through).

drop policy if exists "Mechanics read own row" on public.mechanic;
create policy "Mechanics read own row"
  on public.mechanic for select to authenticated
  using (id = public.current_mechanic_id());

drop policy if exists "Mechanics read own and their customers' user rows" on public."user";
create policy "Mechanics read own and their customers' user rows"
  on public."user" for select to authenticated
  using (
    public.mechanic_has_customer_user(id)
    or id = (select m.user_id from public.mechanic m where m.id = public.current_mechanic_id())
  );

drop policy if exists "Mechanics read their customers" on public.customer;
create policy "Mechanics read their customers"
  on public.customer for select to authenticated
  using (mechanic_id = public.current_mechanic_id());

drop policy if exists "Mechanics read their customers' vehicles" on public.vehicle;
create policy "Mechanics read their customers' vehicles"
  on public.vehicle for select to authenticated
  using (public.mechanic_owns_vehicle(id));

drop policy if exists "Mechanics read their customers' faults" on public.notification;
create policy "Mechanics read their customers' faults"
  on public.notification for select to authenticated
  using (public.mechanic_owns_vehicle(vehicle_id));

drop policy if exists "Mechanics read own appointments" on public.appointment;
create policy "Mechanics read own appointments"
  on public.appointment for select to authenticated
  using (mechanic_id = public.current_mechanic_id());

drop policy if exists "Mechanics read own settings" on public.mechanic_settings;
create policy "Mechanics read own settings"
  on public.mechanic_settings for select to authenticated
  using (mechanic_id = public.current_mechanic_id());

drop policy if exists "Mechanics read own hours" on public.mechanic_availability;
create policy "Mechanics read own hours"
  on public.mechanic_availability for select to authenticated
  using (mechanic_id = public.current_mechanic_id());

drop policy if exists "Mechanics read own reviews" on public.mechanic_reviews;
create policy "Mechanics read own reviews"
  on public.mechanic_reviews for select to authenticated
  using (mechanic_id = public.current_mechanic_id());

drop policy if exists "Mechanics read own verified fixes" on public.verified_fixes;
create policy "Mechanics read own verified fixes"
  on public.verified_fixes for select to authenticated
  using (mechanic_id = public.current_mechanic_id());

-- 5. Views (one row per card; rows limited to the signed-in mechanic) ------------------

-- Vehicles page, vehicle page, Add vehicle result.
create or replace view public.mechanic_vehicles
with (security_invoker = true) as
select
  v.id as vehicle_id,
  c.id as customer_id,
  c.customer_code,
  c.username as customer_username,
  u.fullname as customer_name,
  u.phone_number::text as customer_phone,
  u.email::text as customer_email,
  (u.status::text = 'ACTIVE') as customer_joined,
  coalesce(nullif(concat_ws(' ', nullif(btrim(v.make), ''), nullif(btrim(v.model), ''), v.year::text), ''),
           nullif(btrim(v.name), ''),
           'Vehicle') as vehicle_name,
  v.make,
  v.model,
  v.year,
  v.transmission,
  v.fuel_type,
  v.engine_size,
  v.registration,
  v.vin,
  v.image_url,
  v.status,
  v.last_synced_at,
  v.created_at,
  (select count(distinct public.normalize_dtc(n.code, n.raw_code))
   from public.notification n
   where n.vehicle_id = v.id
     and n.resolved_at is null
     and coalesce(n.status::text, 'PENDING') <> 'RESOLVED')::integer as open_faults
from public.vehicle v
join public.customer c on c.id = v.customer_id
join public."user" u on u.id = c.user_id
where c.mechanic_id = public.current_mechanic_id();

-- Home "Live Diagnostics" and the Appointments "Unbooked jobs" tab: open
-- faults, one per car and code.
create or replace view public.mechanic_faults
with (security_invoker = true) as
select distinct on (n.vehicle_id, public.normalize_dtc(n.code, n.raw_code))
  n.id as notification_id,
  n.vehicle_id,
  public.normalize_dtc(n.code, n.raw_code) as code,
  coalesce(d.short_title,
           case when public.normalize_dtc(n.code, n.raw_code) <> upper(btrim(n.code)) then n.code end)
    as title,
  n.severity::text as severity,
  public.severity_rank(n.severity::text) as severity_rank,
  coalesce(n.status::text, 'PENDING') as booking_status,
  case coalesce(n.status::text, 'PENDING') when 'BOOKED' then 'Booked' else 'Unbooked' end as booking_label,
  n.created_at as detected_at,
  mv.customer_id,
  mv.customer_code,
  mv.customer_name,
  mv.vehicle_name,
  mv.registration
from public.notification n
join public.mechanic_vehicles mv on mv.vehicle_id = n.vehicle_id
left join public.dtc_catalog d on d.code = public.normalize_dtc(n.code, n.raw_code)
where n.resolved_at is null
  and coalesce(n.status::text, 'PENDING') <> 'RESOLVED'
order by n.vehicle_id, public.normalize_dtc(n.code, n.raw_code), n.created_at desc;

-- Appointments (booked / past), Jobs (active / past), appointment page, job sheet.
create or replace view public.mechanic_appointments
with (security_invoker = true) as
select
  a.id as appointment_id,
  a.job_number,
  a.status,
  a.job_progress,
  case a.status
    when 'upcoming' then 'Booked'
    when 'active_job' then case a.job_progress
      when 'waiting_for_parts' then 'Waiting for parts'
      when 'customer_delay' then 'Customer delays'
      when 'weather_delay' then 'Weather problems'
      else 'In progress' end
    when 'completed' then 'Completed'
    when 'cancelled' then 'Cancelled'
  end as status_label,
  a.scheduled_date,
  a.started_at,
  a.completed_at,
  a.title,
  a.location_type,
  a.location_address,
  a.notification_id,
  case when n.id is not null then public.normalize_dtc(n.code, n.raw_code) end as fault_code,
  mv.vehicle_id,
  mv.customer_id,
  mv.customer_code,
  mv.customer_name,
  mv.customer_phone,
  mv.customer_email,
  mv.vehicle_name,
  mv.make,
  mv.model,
  mv.year,
  mv.transmission,
  mv.fuel_type,
  mv.engine_size,
  mv.registration,
  mv.vin,
  (select r.rating from public.mechanic_reviews r where r.appointment_id = a.id limit 1) as review_rating,
  a.created_at
from public.appointment a
join public.mechanic_vehicles mv on mv.vehicle_id = a.vehicle_id
left join public.notification n on n.id = a.notification_id
where a.mechanic_id = public.current_mechanic_id();

-- Home KPI tiles, counted live (nothing stored).
create or replace view public.mechanic_dashboard_stats
with (security_invoker = true) as
select
  public.current_mechanic_id() as mechanic_id,
  (select count(*) from public.mechanic_vehicles v where v.status = 'active')::integer as active_vehicles,
  (select count(*) from public.mechanic_appointments a where a.status = 'upcoming')::integer as booked_jobs,
  (select count(*) from public.mechanic_faults f where f.booking_status = 'PENDING')::integer as unbooked_jobs,
  (select count(*) from public.mechanic_appointments a where a.status = 'active_job')::integer as open_jobs;

-- The signed-in mechanic's workshop: Settings page, and a check after sign-in
-- (no row = not a mechanic account).
create or replace view public.my_workshop
with (security_invoker = true) as
select
  m.id as mechanic_id,
  m.referral_id::text as garage_id,
  coalesce(nullif(btrim(s.brand_name), ''), u.fullname) as brand_name,
  u.fullname as owner_name,
  u.email::text as email,
  u.phone_number::text as phone,
  u.address,
  nullif(btrim(s.logo), '') as logo_url,
  s.primary_color::text as primary_color,
  s.website_url,
  s.labour_rate_gbp,
  (s.id is not null) as has_settings,
  (select round(avg(r.rating)::numeric, 1) from public.mechanic_reviews r where r.mechanic_id = m.id) as average_rating,
  (select count(*) from public.mechanic_reviews r where r.mechanic_id = m.id)::integer as total_reviews
from public.mechanic m
join public."user" u on u.id = m.user_id
left join public.mechanic_settings s on s.mechanic_id = m.id
where m.id = public.current_mechanic_id();

revoke all on public.mechanic_vehicles, public.mechanic_faults, public.mechanic_appointments,
  public.mechanic_dashboard_stats, public.my_workshop from anon;
revoke insert, update, delete, truncate on public.mechanic_vehicles, public.mechanic_faults,
  public.mechanic_appointments, public.mechanic_dashboard_stats, public.my_workshop from authenticated;
grant select on public.mechanic_vehicles, public.mechanic_faults, public.mechanic_appointments,
  public.mechanic_dashboard_stats, public.my_workshop to authenticated;

-- 6. Writes (FlutterFlow "Supabase RPC" actions) ---------------------------------------
-- Errors carry a short hint (e.g. 'email_in_use') for the PWA to show a message.

-- Add vehicle page: creates the customer (if new) and the car. The driver
-- then joins in the Meko app with garage_id + username.
create or replace function public.mechanic_add_vehicle(
  p_customer_name text,
  p_customer_email text,
  p_customer_phone text default null,
  p_make text default null,
  p_model text default null,
  p_year integer default null,
  p_transmission text default null,
  p_fuel_type text default null,
  p_engine_size text default null,
  p_registration text default null,
  p_vin text default null
)
returns table (
  vehicle_id uuid,
  customer_id uuid,
  customer_code text,
  username text,
  garage_id text,
  new_customer boolean
)
language plpgsql
security definer
set search_path = public
as $$
#variable_conflict use_column
declare
  v_mechanic_id uuid := public.current_mechanic_id();
  v_email text := lower(btrim(coalesce(p_customer_email, '')));
  v_name text := nullif(btrim(regexp_replace(coalesce(p_customer_name, ''), '\s+', ' ', 'g')), '');
  v_phone text := nullif(regexp_replace(coalesce(p_customer_phone, ''), '[^0-9+]', '', 'g'), '');
  v_make text := nullif(btrim(p_make), '');
  v_model text := nullif(btrim(p_model), '');
  v_reg text := nullif(upper(btrim(regexp_replace(coalesce(p_registration, ''), '\s+', ' ', 'g'))), '');
  v_vin text := nullif(upper(regexp_replace(coalesce(p_vin, ''), '\s', '', 'g')), '');
  v_user_id uuid;
  v_customer_id uuid;
  v_customer_code text;
  v_username text;
  v_vehicle_id uuid;
  v_new boolean := false;
  v_constraint text;
begin
  if v_mechanic_id is null then
    raise exception 'Not signed in as a Meko mechanic' using errcode = '42501';
  end if;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'Enter a valid email address' using errcode = '22023', hint = 'email_invalid';
  end if;
  if v_vin is not null and v_vin !~ '^[A-HJ-NPR-Z0-9]{17}$' then
    raise exception 'A VIN has 17 letters and numbers (no I, O or Q)' using errcode = '22023', hint = 'vin_invalid';
  end if;
  if p_year is not null and (p_year < 1950 or p_year > extract(year from now())::integer + 1) then
    raise exception 'Enter a valid year' using errcode = '22023', hint = 'year_invalid';
  end if;
  if coalesce(v_make, v_model, v_reg, v_vin) is null then
    raise exception 'Enter the car''s make, model, registration or VIN' using errcode = '22023',
      hint = 'vehicle_details_required';
  end if;

  select u.id into v_user_id from public."user" u where lower(u.email) = v_email;

  if v_user_id is not null then
    select c.id, c.customer_code, c.username
    into v_customer_id, v_customer_code, v_username
    from public.customer c
    where c.user_id = v_user_id and c.mechanic_id = v_mechanic_id;

    if v_customer_id is null then
      raise exception 'This email is already used by another Meko account' using errcode = 'P0001',
        hint = 'email_in_use';
    end if;
  else
    if v_name is null then
      raise exception 'Enter the customer''s name' using errcode = '22023', hint = 'name_required';
    end if;

    begin
      -- password: unused (drivers sign in by email link); random so it can never match.
      insert into public."user" (email, fullname, phone_number, password)
      values (v_email, left(v_name, 120), v_phone, gen_random_uuid()::text)
      returning id into v_user_id;
    exception when unique_violation then
      get stacked diagnostics v_constraint = constraint_name;
      if v_constraint = 'user_phone_number_key' then
        raise exception 'This phone number is already used by another Meko account' using errcode = 'P0001',
          hint = 'phone_in_use';
      end if;
      raise exception 'This email is already used by another Meko account' using errcode = 'P0001',
        hint = 'email_in_use';
    end;

    -- Username the driver types to join: 11 characters, hard to guess.
    loop
      v_username := substr(replace(gen_random_uuid()::text, '-', ''), 1, 5) || '-'
                    || substr(replace(gen_random_uuid()::text, '-', ''), 1, 5);
      exit when not exists (select 1 from public.customer c where c.username = v_username);
    end loop;

    insert into public.customer (mechanic_id, user_id, username)
    values (v_mechanic_id, v_user_id, v_username)
    returning id, public.customer.customer_code into v_customer_id, v_customer_code;
    v_new := true;
  end if;

  if v_vin is not null and exists (
    select 1 from public.vehicle v
    join public.customer c on c.id = v.customer_id
    where upper(v.vin) = v_vin and c.mechanic_id = v_mechanic_id
  ) then
    raise exception 'A car with this VIN is already on your list' using errcode = 'P0001',
      hint = 'vehicle_exists';
  end if;

  insert into public.vehicle (
    user_id, customer_id, name, model, make, year, transmission, fuel_type,
    engine_size, registration, vin
  )
  values (
    v_user_id, v_customer_id, nullif(concat_ws(' ', v_make, v_model), ''), v_model, v_make, p_year,
    nullif(btrim(p_transmission), ''), nullif(btrim(p_fuel_type), ''), nullif(btrim(p_engine_size), ''),
    v_reg, v_vin
  )
  returning id into v_vehicle_id;

  return query
  select v_vehicle_id, v_customer_id, v_customer_code, v_username,
         (select m.referral_id::text from public.mechanic m where m.id = v_mechanic_id), v_new;
end;
$$;

-- Vehicles page: mark a car active / inactive.
create or replace function public.mechanic_set_vehicle_status(p_vehicle_id uuid, p_status text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_status not in ('active', 'inactive') then
    raise exception 'Status must be active or inactive' using errcode = '22023';
  end if;
  if not public.mechanic_owns_vehicle(p_vehicle_id) then
    raise exception 'Vehicle not found' using errcode = '42501';
  end if;
  update public.vehicle set status = p_status where id = p_vehicle_id;
end;
$$;

-- Job sheet "Update status": In progress / Waiting for parts / Customer
-- delay / Weather delay. An upcoming appointment becomes an active job.
-- (Completed goes through mechanic_complete_job.)
create or replace function public.mechanic_update_job(p_appointment_id uuid, p_progress text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_progress not in ('in_progress', 'waiting_for_parts', 'customer_delay', 'weather_delay') then
    raise exception 'Unknown job status: %', p_progress using errcode = '22023';
  end if;

  update public.appointment a
  set status = 'active_job',
      job_progress = p_progress,
      started_at = coalesce(a.started_at, now())
  where a.id = p_appointment_id
    and a.mechanic_id = public.current_mechanic_id()
    and a.status in ('upcoming', 'active_job');

  if not found then
    raise exception 'This job is closed or not yours' using errcode = 'P0001', hint = 'job_closed';
  end if;
end;
$$;

-- Job sheet close-out: completes the job, records what was done
-- (verified_fixes, for repair stats), resolves the fault if cleared and adds
-- a service history entry. Returns the service history id.
create or replace function public.mechanic_complete_job(
  p_appointment_id uuid,
  p_parts_used text[] default '{}',
  p_actual_cost_gbp numeric default null,
  p_labour_minutes integer default null,
  p_fault_cleared boolean default true,
  p_second_trip_needed boolean default false,
  p_notes text default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  a public.appointment%rowtype;
  v_cleared boolean := coalesce(p_fault_cleared, true);
  v_parts text[] := '{}';
  v_name text;
  v_match text;
  v_code text;
  v_description text;
  v_history_id uuid;
begin
  select * into a
  from public.appointment ap
  where ap.id = p_appointment_id
    and ap.mechanic_id = public.current_mechanic_id()
  for update;

  if not found or a.status not in ('upcoming', 'active_job') then
    raise exception 'This job is closed or not yours' using errcode = 'P0001', hint = 'job_closed';
  end if;
  if p_actual_cost_gbp is not null and (p_actual_cost_gbp < 0 or p_actual_cost_gbp > 100000) then
    raise exception 'Enter a valid cost' using errcode = '22023', hint = 'cost_invalid';
  end if;
  if p_labour_minutes is not null and (p_labour_minutes < 0 or p_labour_minutes > 10000) then
    raise exception 'Enter a valid labour time' using errcode = '22023', hint = 'labour_invalid';
  end if;

  -- Parts by parts_catalog name (spelling corrected, repeats removed).
  foreach v_name in array coalesce(p_parts_used, '{}') loop
    v_name := btrim(regexp_replace(v_name, '\s+', ' ', 'g'));
    continue when v_name is null or v_name = '';
    select p.name into v_match from public.parts_catalog p where lower(p.name) = lower(v_name);
    if v_match is null then
      raise exception 'Unknown part "%"', v_name using errcode = '23503', hint = 'unknown_part';
    end if;
    if not v_match = any (v_parts) then
      v_parts := v_parts || v_match;
    end if;
  end loop;

  update public.appointment
  set status = 'completed',
      completed_at = now(),
      started_at = coalesce(started_at, now()),
      job_progress = null
  where id = a.id;

  if a.notification_id is not null then
    select public.normalize_dtc(n.code, n.raw_code) into v_code
    from public.notification n where n.id = a.notification_id;

    if v_cleared then
      update public.notification
      set status = 'RESOLVED', resolved_at = coalesce(resolved_at, now())
      where id = a.notification_id;
    else
      -- Still faulty: back to unbooked so it can be booked again.
      update public.notification n
      set status = 'PENDING'
      where n.id = a.notification_id
        and n.status::text = 'BOOKED'
        and not exists (
          select 1 from public.appointment o
          where o.notification_id = a.notification_id
            and o.status in ('upcoming', 'active_job')
        );
    end if;

    if exists (select 1 from public.dtc_catalog d where d.code = v_code) then
      insert into public.verified_fixes (
        dtc_code, vehicle_id, mechanic_id, appointment_id, parts_used,
        actual_cost_gbp, labour_minutes, fault_cleared, second_trip_needed
      )
      values (
        v_code, a.vehicle_id, a.mechanic_id, a.id, v_parts,
        p_actual_cost_gbp, p_labour_minutes, v_cleared, coalesce(p_second_trip_needed, false)
      );
    end if;
  end if;

  v_description := coalesce(nullif(btrim(p_notes), ''), nullif(btrim(a.title), ''), 'Workshop visit');
  if cardinality(v_parts) > 0 then
    v_description := v_description || ' (parts: ' || array_to_string(v_parts, ', ') || ')';
  end if;

  insert into public.service_history (vehicle_id, mechanic_id, appointment_id, description)
  values (a.vehicle_id, a.mechanic_id, a.id, left(v_description, 300))
  returning id into v_history_id;

  return v_history_id;
end;
$$;

-- Vehicle page: add a service history entry by hand (e.g. an MOT).
create or replace function public.mechanic_add_service_record(
  p_vehicle_id uuid,
  p_description text,
  p_service_date date default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id uuid;
  v_today date := (now() at time zone 'Europe/London')::date;
begin
  if not public.mechanic_owns_vehicle(p_vehicle_id) then
    raise exception 'Vehicle not found' using errcode = '42501';
  end if;
  if nullif(btrim(p_description), '') is null then
    raise exception 'Describe the work done' using errcode = '22023', hint = 'description_required';
  end if;
  if p_service_date is not null and p_service_date > v_today then
    raise exception 'The date can''t be in the future' using errcode = '22023', hint = 'date_invalid';
  end if;

  insert into public.service_history (vehicle_id, mechanic_id, service_date, description)
  values (p_vehicle_id, public.current_mechanic_id(), coalesce(p_service_date, v_today),
          left(btrim(p_description), 300))
  returning id into v_id;
  return v_id;
end;
$$;

-- Settings: branding and labour rate. The workshop's settings row (with its
-- billing details) is created by Meko; this only edits it.
create or replace function public.mechanic_save_settings(
  p_brand_name text default null,
  p_logo_url text default null,
  p_primary_color text default null,
  p_website_url text default null,
  p_labour_rate_gbp numeric default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_color text := nullif(upper(btrim(p_primary_color)), '');
  v_site text := nullif(btrim(p_website_url), '');
  v_logo text := nullif(btrim(p_logo_url), '');
begin
  if public.current_mechanic_id() is null then
    raise exception 'Not signed in as a Meko mechanic' using errcode = '42501';
  end if;
  if v_color is not null and v_color !~ '^#[0-9A-F]{6}$' then
    raise exception 'Colour must look like #6E1010' using errcode = '22023', hint = 'color_invalid';
  end if;
  if v_site is not null and v_site !~* '^https?://[^\s]+$' then
    v_site := 'https://' || v_site;
  end if;
  if v_logo is not null and v_logo !~* '^https://[^\s]+$' then
    raise exception 'The logo must be an https:// link' using errcode = '22023', hint = 'logo_invalid';
  end if;
  if p_labour_rate_gbp is not null and (p_labour_rate_gbp < 0 or p_labour_rate_gbp > 1000) then
    raise exception 'Enter an hourly rate between £0 and £1,000' using errcode = '22023', hint = 'rate_invalid';
  end if;

  update public.mechanic_settings s
  set brand_name = left(nullif(btrim(p_brand_name), ''), 80),
      logo = coalesce(v_logo, s.logo),
      primary_color = v_color,
      website_url = left(v_site, 200),
      labour_rate_gbp = round(p_labour_rate_gbp, 2)
  where s.mechanic_id = public.current_mechanic_id();

  if not found then
    raise exception 'Your workshop settings haven''t been set up yet. Contact Meko.' using errcode = 'P0001',
      hint = 'settings_missing';
  end if;
end;
$$;

-- Settings: opening hours for one weekday (1 = Monday ... 7 = Sunday).
-- Null start/end = closed that day. Replaces that day's hours.
create or replace function public.mechanic_set_opening_hours(
  p_weekday integer,
  p_start_time time default null,
  p_end_time time default null,
  p_slot_minutes integer default 60
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_mechanic_id uuid := public.current_mechanic_id();
begin
  if v_mechanic_id is null then
    raise exception 'Not signed in as a Meko mechanic' using errcode = '42501';
  end if;
  if p_weekday is null or p_weekday not between 1 and 7 then
    raise exception 'Weekday must be 1 (Monday) to 7 (Sunday)' using errcode = '22023';
  end if;
  if (p_start_time is null) <> (p_end_time is null)
     or (p_start_time is not null and p_end_time <= p_start_time) then
    raise exception 'Closing time must be after opening time' using errcode = '22023', hint = 'hours_invalid';
  end if;
  if coalesce(p_slot_minutes, 60) not between 15 and 480 then
    raise exception 'Appointment length must be 15 minutes to 8 hours' using errcode = '22023', hint = 'slot_invalid';
  end if;

  delete from public.mechanic_availability
  where mechanic_id = v_mechanic_id and weekday = p_weekday;

  if p_start_time is not null then
    insert into public.mechanic_availability (mechanic_id, weekday, start_time, end_time, slot_minutes)
    values (v_mechanic_id, p_weekday, p_start_time, p_end_time, coalesce(p_slot_minutes, 60));
  end if;
end;
$$;

-- 7. Function permissions -------------------------------------------------------------
revoke all on function public.current_mechanic_id() from public, anon;
revoke all on function public.mechanic_owns_vehicle(uuid) from public, anon;
revoke all on function public.mechanic_has_customer_user(uuid) from public, anon;
revoke all on function public.next_job_number() from public, anon, authenticated;
revoke all on function public.mechanic_add_vehicle(text, text, text, text, text, integer, text, text, text, text, text) from public, anon;
revoke all on function public.mechanic_set_vehicle_status(uuid, text) from public, anon;
revoke all on function public.mechanic_update_job(uuid, text) from public, anon;
revoke all on function public.mechanic_complete_job(uuid, text[], numeric, integer, boolean, boolean, text) from public, anon;
revoke all on function public.mechanic_add_service_record(uuid, text, date) from public, anon;
revoke all on function public.mechanic_save_settings(text, text, text, text, numeric) from public, anon;
revoke all on function public.mechanic_set_opening_hours(integer, time, time, integer) from public, anon;

grant execute on function public.current_mechanic_id() to authenticated;
grant execute on function public.mechanic_owns_vehicle(uuid) to authenticated;
grant execute on function public.mechanic_has_customer_user(uuid) to authenticated;
grant execute on function public.mechanic_add_vehicle(text, text, text, text, text, integer, text, text, text, text, text) to authenticated;
grant execute on function public.mechanic_set_vehicle_status(uuid, text) to authenticated;
grant execute on function public.mechanic_update_job(uuid, text) to authenticated;
grant execute on function public.mechanic_complete_job(uuid, text[], numeric, integer, boolean, boolean, text) to authenticated;
grant execute on function public.mechanic_add_service_record(uuid, text, date) to authenticated;
grant execute on function public.mechanic_save_settings(text, text, text, text, numeric) to authenticated;
grant execute on function public.mechanic_set_opening_hours(integer, time, time, integer) to authenticated;
