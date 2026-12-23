-- =============================================================================
-- Meko: self-populating fault catalogue, appointment booking, mechanic opening
-- hours, reviews and fuel-economy logs (Driver app; the Mechanic PWA reuses
-- the same tables).
--
-- ADDITIVE ONLY. This migration adds an enum value, columns, tables,
-- indexes, functions and RLS policies. It never updates, deletes or retypes
-- existing data, and it drops nothing. Safe to re-run.
--
-- How it maps the two spec documents onto the existing schema
--   mechanics      -> mechanic + mechanic_settings (+ the mechanic's "user" row
--                     for address / phone / email)
--   profiles       -> "user" + customer
--   vehicles       -> vehicle            (new optional spec columns)
--   fault_alerts   -> notification       (new is_read; status gains BOOKED)
--   appointments   -> appointment        (new status, fault link, location)
--   dtc_catalog, verified_fixes, mechanic_availability, mechanic_reviews,
--   fuel_logs      -> new tables
--
-- Fault lookup (cache first, AI only on a miss)
--   1. The app calls record_fault_scan(vehicle, codes). Codes already in
--      dtc_catalog become notification rows straight away (no AI cost) and
--      lookup_count goes up.
--   2. Codes not in the catalogue come back as "missing"; the app asks the
--      dtc-explain Edge Function, which calls OpenAI once per code and saves
--      the answer with source = 'ai_generated'. The app then calls
--      record_fault_scan again.
--   Rows added by hand (Table Editor / CSV import) default to
--   source = 'seed_reference' and are used as-is.
--
-- Older notification rows written by the Make.com scenario keep their layout
-- (fault code in raw_code, AI text in code); normalize_dtc() reads both.
-- =============================================================================

-- 0. Fault booking state ------------------------------------------------------
-- PENDING (unbooked) -> BOOKED (appointment made) -> RESOLVED.
-- The new label is only referenced as text or inside plpgsql bodies below, so
-- this works in the same transaction as the rest of the script.
alter type public.notification_status add value if not exists 'BOOKED' after 'PENDING';

-- 1. Helpers ------------------------------------------------------------------

-- The signed-in customer's customer row (customer.user_id is unique).
create or replace function public.current_customer_id()
returns uuid
language sql
stable
security definer
set search_path = public
as $$
  select c.id
  from public.customer c
  where c.user_id = public.current_customer_user_id()
  limit 1
$$;

-- Whether the signed-in customer owns the vehicle (same rule as the existing
-- "Customers read own vehicles" policy).
create or replace function public.customer_owns_vehicle(p_vehicle_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.vehicle v
    where v.id = p_vehicle_id
      and (v.user_id = public.current_customer_user_id()
           or v.customer_id = public.current_customer_id())
  )
$$;

-- The fault code of a notification row. Make.com rows stored the code in
-- raw_code and the AI description in code; app rows store the code in both.
create or replace function public.normalize_dtc(p_code text, p_raw_code text)
returns text
language sql
immutable
set search_path = public
as $$
  select case
    when upper(btrim(p_raw_code)) ~ '^[PCBU][0-3][0-9A-F]{3}$'
     and upper(btrim(p_code)) !~ '^[PCBU][0-3][0-9A-F]{3}$'
      then upper(btrim(p_raw_code))
    else upper(btrim(p_code))
  end
$$;

-- Sort order for severities (the enum's own order is HIGH, LOW, MEDIUM, CRITICAL).
create or replace function public.severity_rank(p_severity text)
returns integer
language sql
immutable
set search_path = public
as $$
  select case upper(p_severity)
    when 'CRITICAL' then 0 when 'HIGH' then 1 when 'MEDIUM' then 2
    when 'LOW' then 3 else 4
  end
$$;

-- 2. vehicle: optional spec columns (filled by the mechanic later) ------------
alter table public.vehicle
  add column if not exists make text,
  add column if not exists year integer,
  add column if not exists registration text,
  add column if not exists transmission text,
  add column if not exists fuel_type text,
  add column if not exists engine_size text,
  add column if not exists image_url text,
  add column if not exists last_synced_at timestamptz;

comment on column public.vehicle.last_synced_at is
  'Last time the driver app scanned this car (shown as "Last synced" in Settings).';

-- 3. notification: read state --------------------------------------------------
alter table public.notification
  add column if not exists is_read boolean not null default false;

create index if not exists notification_vehicle_created_idx
  on public.notification (vehicle_id, created_at desc);

-- 4. dtc_catalog ---------------------------------------------------------------
create table if not exists public.dtc_catalog (
  code text primary key,
  short_title text not null,
  severity public.notification_severity not null default 'MEDIUM',
  explanation text not null,
  symptoms text[] not null default '{}',
  consequences_if_ignored text[] not null default '{}',
  cost_fix_now_min numeric(10, 2),
  cost_fix_now_max numeric(10, 2),
  cost_if_ignored_min numeric(10, 2),
  cost_if_ignored_max numeric(10, 2),
  source text not null default 'seed_reference',
  lookup_count integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint dtc_catalog_code_format check (code ~ '^[PCBU][0-3][0-9A-F]{3}$'),
  constraint dtc_catalog_source check (source in ('seed_reference', 'ai_generated', 'mechanic_verified')),
  constraint dtc_catalog_fix_now_range check (cost_fix_now_min is null or cost_fix_now_max is null or cost_fix_now_min <= cost_fix_now_max),
  constraint dtc_catalog_if_ignored_range check (cost_if_ignored_min is null or cost_if_ignored_max is null or cost_if_ignored_min <= cost_if_ignored_max)
);

comment on table public.dtc_catalog is
  'Plain-English explanation per OBD-II code. Filled by hand (seed_reference), by the dtc-explain Edge Function on first scan (ai_generated) or by mechanics (mechanic_verified); reused for every later scan.';
comment on column public.dtc_catalog.lookup_count is
  'How many new faults this entry has served (an ai_generated entry saved lookup_count - 1 AI calls).';
comment on column public.dtc_catalog.cost_fix_now_min is 'GBP';
comment on column public.dtc_catalog.cost_if_ignored_min is 'GBP';

-- Upper-case codes typed by hand and keep updated_at for content changes only
-- (not for lookup_count bumps).
create or replace function public.dtc_catalog_before_write()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  new.code := upper(btrim(new.code));
  if tg_op = 'UPDATE' then
    if (new.short_title, new.severity, new.explanation, new.symptoms,
        new.consequences_if_ignored, new.cost_fix_now_min, new.cost_fix_now_max,
        new.cost_if_ignored_min, new.cost_if_ignored_max, new.source)
       is distinct from
       (old.short_title, old.severity, old.explanation, old.symptoms,
        old.consequences_if_ignored, old.cost_fix_now_min, old.cost_fix_now_max,
        old.cost_if_ignored_min, old.cost_if_ignored_max, old.source) then
      new.updated_at := now();
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists dtc_catalog_before_write on public.dtc_catalog;
create trigger dtc_catalog_before_write
  before insert or update on public.dtc_catalog
  for each row execute function public.dtc_catalog_before_write();

alter table public.dtc_catalog enable row level security;

drop policy if exists "Signed-in users read the fault catalogue" on public.dtc_catalog;
create policy "Signed-in users read the fault catalogue"
  on public.dtc_catalog
  for select
  to authenticated
  using (true);
-- Writes: Dashboard (hand-added rows) and the dtc-explain Edge Function
-- (secret key) only.

-- 5. verified_fixes (written by the Mechanic PWA close-out) --------------------
create table if not exists public.verified_fixes (
  id uuid primary key default gen_random_uuid(),
  dtc_code text not null references public.dtc_catalog (code) on update cascade,
  vehicle_id uuid not null references public.vehicle (id),
  mechanic_id uuid not null references public.mechanic (id),
  appointment_id uuid references public.appointment (id),
  part_replaced text,
  actual_cost_gbp numeric(10, 2),
  labour_minutes integer,
  fault_cleared boolean,
  second_trip_needed boolean,
  completed_at timestamptz not null default now(),
  constraint verified_fixes_cost check (actual_cost_gbp is null or actual_cost_gbp >= 0),
  constraint verified_fixes_labour check (labour_minutes is null or labour_minutes >= 0)
);

create index if not exists verified_fixes_dtc_idx on public.verified_fixes (dtc_code);

alter table public.verified_fixes enable row level security;
-- Policies for the Mechanic PWA are added with the PWA work. Drivers only see
-- aggregates through dtc_repair_stats().

-- 6. mechanic_settings: Repair Partner page details ----------------------------
-- Address, phone and email come from the mechanic's "user" row.
alter table public.mechanic_settings
  add column if not exists brand_name text,
  add column if not exists website_url text;

-- 7. mechanic_availability: weekly opening hours (set in the PWA) --------------
create table if not exists public.mechanic_availability (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  mechanic_id uuid not null references public.mechanic (id),
  weekday smallint not null,
  start_time time not null,
  end_time time not null,
  slot_minutes integer not null default 60,
  constraint mechanic_availability_weekday check (weekday between 1 and 7),
  constraint mechanic_availability_order check (end_time > start_time),
  constraint mechanic_availability_slot check (slot_minutes between 15 and 480)
);

comment on table public.mechanic_availability is
  'Recurring opening hours, workshop local time (Europe/London). weekday: 1 = Monday ... 7 = Sunday. Several rows per day are allowed (e.g. around lunch).';

create index if not exists mechanic_availability_mechanic_idx
  on public.mechanic_availability (mechanic_id, weekday);

alter table public.mechanic_availability enable row level security;

drop policy if exists "Customers read their mechanic's hours" on public.mechanic_availability;
create policy "Customers read their mechanic's hours"
  on public.mechanic_availability
  for select
  to authenticated
  using (
    mechanic_id = (
      select c.mechanic_id from public.customer c
      where c.id = public.current_customer_id()
    )
  );

-- 8. appointment: status, fault link, title, location -------------------------
alter table public.appointment
  add column if not exists status text not null default 'upcoming',
  add column if not exists notification_id uuid references public.notification (id),
  add column if not exists title text,
  add column if not exists location_type text not null default 'workshop',
  add column if not exists location_address text;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'appointment_status_check'
                 and conrelid = 'public.appointment'::regclass) then
    alter table public.appointment add constraint appointment_status_check
      check (status in ('upcoming', 'active_job', 'completed', 'cancelled'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'appointment_location_type_check'
                 and conrelid = 'public.appointment'::regclass) then
    alter table public.appointment add constraint appointment_location_type_check
      check (location_type in ('workshop', 'driver'));
  end if;
end;
$$;

-- One live booking per mechanic per start time (blocks double booking even
-- when two drivers press "Book" at the same moment).
create unique index if not exists appointment_mechanic_slot_uniq
  on public.appointment (mechanic_id, scheduled_date)
  where status in ('upcoming', 'active_job');

create index if not exists appointment_customer_idx
  on public.appointment (customer_id, scheduled_date desc);

drop policy if exists "Customers read own appointments" on public.appointment;
create policy "Customers read own appointments"
  on public.appointment
  for select
  to authenticated
  using (customer_id = public.current_customer_id());
-- Booking, cancelling and rating go through the functions below.

-- 9. mechanic_reviews ------------------------------------------------------------
create table if not exists public.mechanic_reviews (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  mechanic_id uuid not null references public.mechanic (id),
  customer_id uuid not null references public.customer (id),
  appointment_id uuid references public.appointment (id),
  rating smallint not null,
  comment text,
  constraint mechanic_reviews_rating check (rating between 1 and 5),
  constraint mechanic_reviews_comment check (comment is null or char_length(comment) <= 1000)
);

create unique index if not exists mechanic_reviews_appointment_uniq
  on public.mechanic_reviews (appointment_id)
  where appointment_id is not null;

create index if not exists mechanic_reviews_mechanic_idx
  on public.mechanic_reviews (mechanic_id);

alter table public.mechanic_reviews enable row level security;

drop policy if exists "Customers read own reviews" on public.mechanic_reviews;
create policy "Customers read own reviews"
  on public.mechanic_reviews
  for select
  to authenticated
  using (customer_id = public.current_customer_id());

-- 10. fuel_logs (trip averages from the driver app) ------------------------------
create table if not exists public.fuel_logs (
  id uuid primary key default gen_random_uuid(),
  vehicle_id uuid not null references public.vehicle (id),
  mpg numeric(6, 1) not null,
  distance_miles numeric(8, 2),
  recorded_at timestamptz not null default now(),
  constraint fuel_logs_mpg check (mpg > 0 and mpg < 1000),
  constraint fuel_logs_distance check (distance_miles is null or distance_miles >= 0)
);

comment on column public.fuel_logs.mpg is 'UK (imperial) miles per gallon for one trip.';

create index if not exists fuel_logs_vehicle_idx
  on public.fuel_logs (vehicle_id, recorded_at desc);

alter table public.fuel_logs enable row level security;

drop policy if exists "Customers read own fuel logs" on public.fuel_logs;
create policy "Customers read own fuel logs"
  on public.fuel_logs
  for select
  to authenticated
  using (public.customer_owns_vehicle(vehicle_id));

drop policy if exists "Customers add own fuel logs" on public.fuel_logs;
create policy "Customers add own fuel logs"
  on public.fuel_logs
  for insert
  to authenticated
  with check (public.customer_owns_vehicle(vehicle_id));

-- 11. Faults ------------------------------------------------------------------

-- Open faults for a vehicle (one per code, newest first), with their
-- catalogue entry and live appointment. No ownership check: callers check.
create or replace function public.vehicle_open_faults_json(p_vehicle_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  with open_faults as (
    select distinct on (public.normalize_dtc(n.code, n.raw_code))
      n.*, public.normalize_dtc(n.code, n.raw_code) as dtc
    from public.notification n
    where n.vehicle_id = p_vehicle_id
      and n.resolved_at is null
      and coalesce(n.status::text, 'PENDING') <> 'RESOLVED'
    order by public.normalize_dtc(n.code, n.raw_code), n.created_at desc
  )
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', o.id,
        'vehicle_id', o.vehicle_id,
        'code', o.dtc,
        'raw_code', o.raw_code,
        'severity', o.severity,
        'status', coalesce(o.status::text, 'PENDING'),
        'is_read', o.is_read,
        'created_at', o.created_at,
        'legacy_description', case when o.dtc <> upper(btrim(o.code)) then o.code end,
        'catalog', case when c.code is null then null else to_jsonb(c) - 'lookup_count' end,
        'appointment', (
          select jsonb_build_object('id', a.id, 'scheduled_date', a.scheduled_date, 'status', a.status)
          from public.appointment a
          where a.notification_id = o.id
            and a.status in ('upcoming', 'active_job')
          order by a.scheduled_date
          limit 1
        )
      )
      order by public.severity_rank(o.severity::text), o.dtc
    ),
    '[]'::jsonb
  )
  from open_faults o
  left join public.dtc_catalog c on c.code = o.dtc
$$;

revoke all on function public.vehicle_open_faults_json(uuid) from public, anon, authenticated;

-- Records a scan: every catalogued code without an open fault becomes a new
-- PENDING notification. Returns {"faults": [...open faults...],
-- "missing": [codes with no catalogue entry yet]}.
create or replace function public.record_fault_scan(p_vehicle_id uuid, p_codes text[])
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_codes text[];
  v_missing text[];
begin
  if not public.customer_owns_vehicle(p_vehicle_id) then
    raise exception 'Vehicle not found for this customer' using errcode = '42501';
  end if;

  select coalesce(array_agg(distinct c), '{}')
  into v_codes
  from (select upper(btrim(x)) as c from unnest(coalesce(p_codes, '{}')) x) s
  where c ~ '^[PCBU][0-3][0-9A-F]{3}$';

  if cardinality(v_codes) > 50 then
    raise exception 'Too many fault codes in one scan' using errcode = '22023';
  end if;

  -- One scan per vehicle at a time, so a code is never inserted twice.
  perform pg_advisory_xact_lock(hashtextextended('record_fault_scan:' || p_vehicle_id::text, 0));

  select coalesce(array_agg(c order by c), '{}')
  into v_missing
  from unnest(v_codes) c
  where not exists (select 1 from public.dtc_catalog d where d.code = c);

  with new_faults as (
    insert into public.notification (vehicle_id, code, raw_code, severity, status)
    select p_vehicle_id, d.code, d.code, d.severity, 'PENDING'
    from public.dtc_catalog d
    where d.code = any (v_codes)
      and not exists (
        select 1
        from public.notification n
        where n.vehicle_id = p_vehicle_id
          and n.resolved_at is null
          and coalesce(n.status::text, 'PENDING') <> 'RESOLVED'
          and public.normalize_dtc(n.code, n.raw_code) = d.code
      )
    returning code
  )
  update public.dtc_catalog d
  set lookup_count = d.lookup_count + 1
  from new_faults f
  where d.code = f.code;

  update public.vehicle set last_synced_at = now() where id = p_vehicle_id;

  return jsonb_build_object(
    'faults', public.vehicle_open_faults_json(p_vehicle_id),
    'missing', to_jsonb(v_missing)
  );
end;
$$;

-- Open faults for one of the customer's vehicles (Home / Fault list on launch).
create or replace function public.get_vehicle_faults(p_vehicle_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not public.customer_owns_vehicle(p_vehicle_id) then
    raise exception 'Vehicle not found for this customer' using errcode = '42501';
  end if;
  return public.vehicle_open_faults_json(p_vehicle_id);
end;
$$;

-- Marks the customer's faults as read (unread badge). Returns rows changed.
create or replace function public.mark_faults_read(p_ids uuid[])
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_count integer;
begin
  update public.notification n
  set is_read = true
  where n.id = any (coalesce(p_ids, '{}'))
    and n.is_read = false
    and public.customer_owns_vehicle(n.vehicle_id);
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Real repair outcomes for a code from mechanic close-outs. Averages are only
-- returned once there are at least 3 fixes.
create or replace function public.dtc_repair_stats(p_code text)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  with fixes as (
    select * from public.verified_fixes f where f.dtc_code = upper(btrim(p_code))
  ),
  summary as (
    select count(*) as n,
           round(avg(actual_cost_gbp)) as avg_cost,
           round(avg(labour_minutes)) as avg_labour,
           round(100.0 * avg(case when fault_cleared then 1 else 0 end)) as cleared_pct
    from fixes
  )
  select case
    when s.n < 3 then jsonb_build_object('fixes', s.n)
    else jsonb_build_object(
      'fixes', s.n,
      'average_cost_gbp', s.avg_cost,
      'average_labour_minutes', s.avg_labour,
      'cleared_percent', s.cleared_pct,
      'most_common_part', (
        select part_replaced from fixes
        where part_replaced is not null and btrim(part_replaced) <> ''
        group by part_replaced order by count(*) desc, part_replaced limit 1
      )
    )
  end
  from summary s
$$;

-- 12. Repair partner, opening hours and booking -------------------------------

-- The signed-in customer's mechanic, for the Repair Partner page and Home.
create or replace function public.get_repair_partner()
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select jsonb_build_object(
    'mechanic_id', m.id,
    'brand_name', coalesce(nullif(btrim(s.brand_name), ''), u.fullname),
    'logo_url', nullif(btrim(s.logo), ''),
    'primary_color', s.primary_color,
    'address', u.address,
    'phone', u.phone_number,
    'email', u.email,
    'website_url', s.website_url,
    'average_rating', (
      select round(avg(r.rating)::numeric, 1)
      from public.mechanic_reviews r where r.mechanic_id = m.id
    ),
    'total_reviews', (
      select count(*) from public.mechanic_reviews r where r.mechanic_id = m.id
    ),
    'rating_counts', (
      select jsonb_object_agg(g::text, coalesce(x.cnt, 0))
      from generate_series(1, 5) g
      left join (
        select r.rating, count(*) as cnt
        from public.mechanic_reviews r
        where r.mechanic_id = m.id
        group by r.rating
      ) x on x.rating = g
    ),
    'opening_hours', (
      select coalesce(
        jsonb_agg(
          jsonb_build_object(
            'weekday', a.weekday,
            'start_time', to_char(a.start_time, 'HH24:MI'),
            'end_time', to_char(a.end_time, 'HH24:MI'),
            'slot_minutes', a.slot_minutes
          )
          order by a.weekday, a.start_time
        ),
        '[]'::jsonb
      )
      from public.mechanic_availability a
      where a.mechanic_id = m.id
    )
  )
  from public.customer c
  join public.mechanic m on m.id = c.mechanic_id
  join public."user" u on u.id = m.user_id
  left join public.mechanic_settings s on s.mechanic_id = m.id
  where c.id = public.current_customer_id()
$$;

-- Free slots with the customer's mechanic over the next p_days days
-- (Europe/London opening hours; at least one hour from now; booked starts
-- hidden).
create or replace function public.get_available_slots(p_days integer default 14)
returns table (slot_start timestamptz, slot_end timestamptz)
language sql
stable
security definer
set search_path = public
as $$
  with mech as (
    select c.mechanic_id
    from public.customer c
    where c.id = public.current_customer_id()
  ),
  days as (
    select d::date as day
    from generate_series(
      ((now() at time zone 'Europe/London')::date)::timestamp,
      ((now() at time zone 'Europe/London')::date
        + (least(greatest(coalesce(p_days, 14), 1), 60) - 1))::timestamp,
      interval '1 day'
    ) d
  ),
  slots as (
    select distinct
      (s.local_start at time zone 'Europe/London') as slot_start,
      ((s.local_start + make_interval(mins => a.slot_minutes)) at time zone 'Europe/London') as slot_end,
      mech.mechanic_id
    from mech
    join public.mechanic_availability a on a.mechanic_id = mech.mechanic_id
    join days on extract(isodow from days.day) = a.weekday
    cross join lateral generate_series(
      days.day + a.start_time,
      days.day + a.end_time - make_interval(mins => a.slot_minutes),
      make_interval(mins => a.slot_minutes)
    ) as s(local_start)
  )
  select sl.slot_start, sl.slot_end
  from slots sl
  where sl.slot_start > now() + interval '1 hour'
    and not exists (
      select 1
      from public.appointment ap
      where ap.mechanic_id = sl.mechanic_id
        and ap.status in ('upcoming', 'active_job')
        and ap.scheduled_date >= sl.slot_start
        and ap.scheduled_date < sl.slot_end
    )
  order by sl.slot_start
$$;

-- Books a free slot for one of the customer's vehicles, optionally for one of
-- its open faults (which then shows as BOOKED). Returns the appointment id.
-- p_location_type: 'workshop' (mechanic's address) or 'driver' (p_location_address).
create or replace function public.book_appointment(
  p_vehicle_id uuid,
  p_slot_start timestamptz,
  p_notification_id uuid default null,
  p_title text default null,
  p_location_type text default 'workshop',
  p_location_address text default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_customer_id uuid := public.current_customer_id();
  v_mechanic_id uuid;
  v_address text;
  v_title text;
  v_id uuid;
begin
  if v_customer_id is null then
    raise exception 'Not signed in as a Meko customer' using errcode = '42501';
  end if;
  if not public.customer_owns_vehicle(p_vehicle_id) then
    raise exception 'Vehicle not found for this customer' using errcode = '42501';
  end if;

  select c.mechanic_id into v_mechanic_id from public.customer c where c.id = v_customer_id;

  if (select count(*) from public.appointment a
      where a.customer_id = v_customer_id and a.status = 'upcoming') >= 5 then
    raise exception 'You already have 5 upcoming appointments' using errcode = 'P0001',
      hint = 'too_many_bookings';
  end if;

  if not exists (select 1 from public.get_available_slots(60) s where s.slot_start = p_slot_start) then
    raise exception 'That time is no longer available' using errcode = 'P0001',
      hint = 'slot_unavailable';
  end if;

  if p_location_type = 'workshop' then
    select u.address into v_address
    from public.mechanic m join public."user" u on u.id = m.user_id
    where m.id = v_mechanic_id;
  elsif p_location_type = 'driver' then
    v_address := nullif(btrim(p_location_address), '');
    if v_address is null then
      raise exception 'Please enter the address where the car will be' using errcode = '22023',
        hint = 'address_required';
    end if;
  else
    raise exception 'Unknown location type: %', p_location_type using errcode = '22023';
  end if;

  if p_notification_id is not null then
    perform 1
    from public.notification n
    where n.id = p_notification_id
      and n.vehicle_id = p_vehicle_id
      and n.resolved_at is null
      and coalesce(n.status::text, 'PENDING') = 'PENDING'
    for update;
    if not found then
      raise exception 'This fault is already booked or resolved' using errcode = 'P0001',
        hint = 'fault_not_bookable';
    end if;
  end if;

  v_title := coalesce(
    nullif(btrim(p_title), ''),
    (select d.short_title
     from public.notification n
     join public.dtc_catalog d on d.code = public.normalize_dtc(n.code, n.raw_code)
     where n.id = p_notification_id),
    'Vehicle check-up'
  );

  begin
    insert into public.appointment (
      scheduled_date, mechanic_id, customer_id, vehicle_id,
      status, notification_id, title, location_type, location_address
    )
    values (
      p_slot_start, v_mechanic_id, v_customer_id, p_vehicle_id,
      'upcoming', p_notification_id, left(v_title, 120), p_location_type, left(v_address, 300)
    )
    returning id into v_id;
  exception when unique_violation then
    raise exception 'That time has just been booked' using errcode = 'P0001',
      hint = 'slot_unavailable';
  end;

  if p_notification_id is not null then
    update public.notification set status = 'BOOKED' where id = p_notification_id;
  end if;

  return v_id;
end;
$$;

-- Cancels one of the customer's upcoming appointments; its fault goes back
-- to PENDING (unbooked).
create or replace function public.cancel_appointment(p_appointment_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_notification_id uuid;
begin
  update public.appointment a
  set status = 'cancelled'
  where a.id = p_appointment_id
    and a.customer_id = public.current_customer_id()
    and a.status = 'upcoming'
  returning a.notification_id into v_notification_id;

  if not found then
    raise exception 'This appointment can no longer be cancelled' using errcode = 'P0001',
      hint = 'not_cancellable';
  end if;

  if v_notification_id is not null then
    update public.notification n
    set status = 'PENDING'
    where n.id = v_notification_id
      and n.status::text = 'BOOKED'
      and not exists (
        select 1 from public.appointment a
        where a.notification_id = v_notification_id
          and a.status in ('upcoming', 'active_job')
      );
  end if;
end;
$$;

-- Rates the mechanic after a completed appointment (once per appointment).
create or replace function public.submit_mechanic_review(
  p_appointment_id uuid,
  p_rating integer,
  p_comment text default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_mechanic_id uuid;
  v_customer_id uuid := public.current_customer_id();
  v_id uuid;
begin
  if p_rating is null or p_rating not between 1 and 5 then
    raise exception 'Rating must be between 1 and 5' using errcode = '22023';
  end if;

  select a.mechanic_id into v_mechanic_id
  from public.appointment a
  where a.id = p_appointment_id
    and a.customer_id = v_customer_id
    and a.status = 'completed';

  if v_mechanic_id is null then
    raise exception 'You can rate your mechanic once the appointment is completed'
      using errcode = 'P0001', hint = 'not_reviewable';
  end if;

  begin
    insert into public.mechanic_reviews (mechanic_id, customer_id, appointment_id, rating, comment)
    values (v_mechanic_id, v_customer_id, p_appointment_id, p_rating,
            left(nullif(btrim(p_comment), ''), 1000))
    returning id into v_id;
  exception when unique_violation then
    raise exception 'You have already rated this appointment' using errcode = 'P0001',
      hint = 'already_reviewed';
  end;

  return v_id;
end;
$$;

-- 13. Vehicle registration: use this database's Bluetooth label --------------
-- connection_type here is SMART_CAR / BLUETOOTH / MANUAL / NONE, so the
-- previous VGATE lookup found nothing and new cars were saved as NONE.
-- Same behaviour otherwise. (Existing vehicle rows are not changed.)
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
  v_bluetooth public.connection_type;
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

  -- BLUETOOTH (or a VGATE label, if one exists); NULL means "column default".
  select e.enumlabel::text::public.connection_type into v_bluetooth
  from pg_catalog.pg_enum e
  where e.enumtypid = 'public.connection_type'::regtype
    and (upper(e.enumlabel) = 'BLUETOOTH'
         or upper(replace(e.enumlabel, '_', '')) like 'VGATE%')
  order by (upper(e.enumlabel) = 'BLUETOOTH') desc, e.enumsortorder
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
          connection_type = coalesce(v_bluetooth, v.connection_type)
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
    if v_bluetooth is not null then
      insert into public.vehicle (user_id, customer_id, vin, connection_type)
      values (v_user_id, v_customer_id, v_vin, v_bluetooth)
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

-- 14. Function permissions ----------------------------------------------------
-- Driver-app functions: signed-in users only (each checks ownership itself).
revoke all on function public.current_customer_id() from public, anon;
revoke all on function public.customer_owns_vehicle(uuid) from public, anon;
revoke all on function public.record_fault_scan(uuid, text[]) from public, anon;
revoke all on function public.get_vehicle_faults(uuid) from public, anon;
revoke all on function public.mark_faults_read(uuid[]) from public, anon;
revoke all on function public.dtc_repair_stats(text) from public, anon;
revoke all on function public.get_repair_partner() from public, anon;
revoke all on function public.get_available_slots(integer) from public, anon;
revoke all on function public.book_appointment(uuid, timestamptz, uuid, text, text, text) from public, anon;
revoke all on function public.cancel_appointment(uuid) from public, anon;
revoke all on function public.submit_mechanic_review(uuid, integer, text) from public, anon;
revoke all on function public.register_customer_vehicle(text) from public, anon;

grant execute on function public.current_customer_id() to authenticated;
grant execute on function public.customer_owns_vehicle(uuid) to authenticated;
grant execute on function public.record_fault_scan(uuid, text[]) to authenticated;
grant execute on function public.get_vehicle_faults(uuid) to authenticated;
grant execute on function public.mark_faults_read(uuid[]) to authenticated;
grant execute on function public.dtc_repair_stats(text) to authenticated;
grant execute on function public.get_repair_partner() to authenticated;
grant execute on function public.get_available_slots(integer) to authenticated;
grant execute on function public.book_appointment(uuid, timestamptz, uuid, text, text, text) to authenticated;
grant execute on function public.cancel_appointment(uuid) to authenticated;
grant execute on function public.submit_mechanic_review(uuid, integer, text) to authenticated;
grant execute on function public.register_customer_vehicle(text) to authenticated;
