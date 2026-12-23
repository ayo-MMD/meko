-- Meko: UK parts price list, likely parts per fault code, each mechanic's
-- labour rate, and the driver's "Estimated cost to fix now".
--
-- Additive only: one new table, new columns with defaults, and replaced
-- functions. No existing row is updated or deleted and nothing is dropped.
-- Safe to run more than once (paste the whole file into the SQL Editor).
--
-- Which cost the driver sees for a fault (worked out each time faults load,
-- never stored, so a price or rate change shows up straight away):
--   1. "catalogue"      cost_fix_now typed into dtc_catalog by hand
--                       (any source except ai_generated);
--   2. "mechanic_rates" otherwise, when every likely part is priced and the
--                       driver's mechanic has a labour rate:
--                         low  = sum(part price_low_gbp)  + rate * sum(fitting_hours)
--                         high = sum(part price_high_gbp) + rate * sum(fitting_hours)
--   3. "ai_estimate"    otherwise, the dtc-explain AI's cost;
--   4. nothing.
-- All prices are GBP including VAT.

-- 1. parts_catalog ------------------------------------------------------------
create table if not exists public.parts_catalog (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  category text,
  price_low_gbp numeric(10, 2) not null,
  price_high_gbp numeric(10, 2) not null,
  fitting_hours numeric(5, 2) not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint parts_catalog_name_not_blank check (btrim(name) <> ''),
  constraint parts_catalog_price_low check (price_low_gbp >= 0),
  constraint parts_catalog_price_range check (price_low_gbp <= price_high_gbp),
  constraint parts_catalog_fitting_hours check (fitting_hours >= 0)
);

-- One row per part name, ignoring case ("O2 sensor" = "o2 Sensor").
create unique index if not exists parts_catalog_name_key
  on public.parts_catalog (lower(name));

comment on table public.parts_catalog is
  'UK replacement parts: price range and fitting time. Feeds the mechanic close-out dropdown (verified_fixes.parts_used) and the driver cost formula (dtc_catalog.likely_parts).';
comment on column public.parts_catalog.price_low_gbp is 'Cheapest typical UK price for the part, GBP incl. VAT';
comment on column public.parts_catalog.price_high_gbp is 'Dearest typical UK price for the part, GBP incl. VAT';
comment on column public.parts_catalog.fitting_hours is 'Typical labour time to fit the part, in hours';

-- Tidy names and keep updated_at.
create or replace function public.parts_catalog_before_write()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  new.name := btrim(regexp_replace(new.name, '\s+', ' ', 'g'));
  new.category := nullif(btrim(new.category), '');
  if tg_op = 'UPDATE' then
    if (new.name, new.category, new.price_low_gbp, new.price_high_gbp, new.fitting_hours)
       is distinct from
       (old.name, old.category, old.price_low_gbp, old.price_high_gbp, old.fitting_hours) then
      new.updated_at := now();
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists parts_catalog_before_write on public.parts_catalog;
create trigger parts_catalog_before_write
  before insert or update on public.parts_catalog
  for each row execute function public.parts_catalog_before_write();

-- A renamed part is renamed in every dtc_catalog.likely_parts list too, so
-- the cost formula keeps working.
create or replace function public.parts_catalog_after_rename()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.dtc_catalog d
  set likely_parts = array(
    select case when lower(p) = lower(old.name) then new.name else p end
    from unnest(d.likely_parts) with ordinality u(p, i)
    order by i
  )
  where exists (select 1 from unnest(d.likely_parts) p where lower(p) = lower(old.name));
  return null;
end;
$$;

drop trigger if exists parts_catalog_after_rename on public.parts_catalog;
create trigger parts_catalog_after_rename
  after update of name on public.parts_catalog
  for each row
  when (old.name is distinct from new.name)
  execute function public.parts_catalog_after_rename();

-- A part listed as a likely part can't be deleted (the formula would stop
-- working for those codes without anyone noticing).
create or replace function public.parts_catalog_before_delete()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_codes text;
begin
  select string_agg(d.code, ', ' order by d.code)
  into v_codes
  from public.dtc_catalog d
  where exists (select 1 from unnest(d.likely_parts) p where lower(p) = lower(old.name));

  if v_codes is not null then
    raise exception 'Part "%" is a likely part for %. Remove it from those fault codes first.', old.name, v_codes
      using errcode = '23503', hint = 'part_in_use';
  end if;
  return old;
end;
$$;

drop trigger if exists parts_catalog_before_delete on public.parts_catalog;
create trigger parts_catalog_before_delete
  before delete on public.parts_catalog
  for each row execute function public.parts_catalog_before_delete();

revoke all on function public.parts_catalog_after_rename() from public, anon, authenticated;
revoke all on function public.parts_catalog_before_delete() from public, anon, authenticated;

alter table public.parts_catalog enable row level security;

drop policy if exists "Signed-in users read the parts catalogue" on public.parts_catalog;
create policy "Signed-in users read the parts catalogue"
  on public.parts_catalog
  for select
  to authenticated
  using (true);
-- Writes: Dashboard only for now (mechanic editing comes with the PWA).

-- 2. dtc_catalog.likely_parts -------------------------------------------------
alter table public.dtc_catalog
  add column if not exists likely_parts text[] not null default '{}';

comment on column public.dtc_catalog.likely_parts is
  'Parts the usual repair needs, by parts_catalog name (case is ignored and corrected). Unknown names are rejected. Drives the "mechanic_rates" cost.';

-- Replaces the trigger function from 20261221130000: same as before, plus
-- likely_parts is checked against parts_catalog (spelling corrected to the
-- catalogue's, blanks and repeats removed, unknown names rejected) and
-- counts as a content change for updated_at.
create or replace function public.dtc_catalog_before_write()
returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_name text;
  v_match text;
  v_parts text[] := '{}';
begin
  new.code := upper(btrim(new.code));

  if tg_op = 'INSERT' or new.likely_parts is distinct from old.likely_parts then
    foreach v_name in array coalesce(new.likely_parts, '{}') loop
      v_name := btrim(regexp_replace(v_name, '\s+', ' ', 'g'));
      continue when v_name is null or v_name = '';
      select p.name into v_match from public.parts_catalog p where lower(p.name) = lower(v_name);
      if v_match is null then
        raise exception 'Unknown part "%" in likely_parts for %. Add it to parts_catalog first, or check the spelling.', v_name, new.code
          using errcode = '23503', hint = 'unknown_part';
      end if;
      if not v_match = any (v_parts) then
        v_parts := v_parts || v_match;
      end if;
    end loop;
    new.likely_parts := v_parts;
  end if;

  if tg_op = 'UPDATE' then
    if (new.short_title, new.severity, new.explanation, new.symptoms,
        new.consequences_if_ignored, new.cost_fix_now_min, new.cost_fix_now_max,
        new.cost_if_ignored_min, new.cost_if_ignored_max, new.source, new.likely_parts)
       is distinct from
       (old.short_title, old.severity, old.explanation, old.symptoms,
        old.consequences_if_ignored, old.cost_fix_now_min, old.cost_fix_now_max,
        old.cost_if_ignored_min, old.cost_if_ignored_max, old.source, old.likely_parts) then
      new.updated_at := now();
    end if;
  end if;
  return new;
end;
$$;

-- 3. verified_fixes.parts_used ------------------------------------------------
alter table public.verified_fixes
  add column if not exists parts_used text[] not null default '{}';

comment on column public.verified_fixes.parts_used is
  'Parts fitted, by parts_catalog name (the close-out multi-select dropdown).';
comment on column public.verified_fixes.part_replaced is
  'Superseded by parts_used; kept so nothing is dropped. Still counted in repair stats.';

-- 4. mechanic_settings.labour_rate_gbp ------------------------------------------
alter table public.mechanic_settings
  add column if not exists labour_rate_gbp numeric(8, 2)
    constraint mechanic_settings_labour_rate check (labour_rate_gbp is null or labour_rate_gbp >= 0);

comment on column public.mechanic_settings.labour_rate_gbp is
  'The workshop''s hourly labour rate, GBP incl. VAT. Used for the driver''s cost estimate.';

-- 5. Cost estimate ----------------------------------------------------------------

-- {"min", "max", "basis", "parts"} for a code, priced for one mechanic, or
-- null when there is no cost. See the rules at the top of this file.
-- Internal: called by vehicle_open_faults_json.
create or replace function public.dtc_cost_estimate(p_code text, p_mechanic_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  c public.dtc_catalog%rowtype;
  v_rate numeric;
  v_priced integer;
  v_low numeric;
  v_high numeric;
  v_hours numeric;
  v_parts jsonb;
begin
  select * into c from public.dtc_catalog d where d.code = upper(btrim(p_code));
  if not found then
    return null;
  end if;

  -- 1. A cost typed in by hand.
  if c.source <> 'ai_generated'
     and (c.cost_fix_now_min is not null or c.cost_fix_now_max is not null) then
    return jsonb_build_object(
      'min', c.cost_fix_now_min,
      'max', c.cost_fix_now_max,
      'basis', 'catalogue'
    );
  end if;

  -- 2. Likely parts at UK prices plus the mechanic's labour.
  if cardinality(c.likely_parts) > 0 and p_mechanic_id is not null then
    select s.labour_rate_gbp into v_rate
    from public.mechanic_settings s
    where s.mechanic_id = p_mechanic_id;

    if v_rate is not null then
      select count(*), sum(p.price_low_gbp), sum(p.price_high_gbp), sum(p.fitting_hours),
             jsonb_agg(p.name order by u.i)
      into v_priced, v_low, v_high, v_hours, v_parts
      from unnest(c.likely_parts) with ordinality u(name, i)
      join public.parts_catalog p on lower(p.name) = lower(u.name);

      if v_priced = cardinality(c.likely_parts) then
        return jsonb_build_object(
          'min', round(v_low + v_rate * v_hours),
          'max', round(v_high + v_rate * v_hours),
          'basis', 'mechanic_rates',
          'parts', v_parts
        );
      end if;
    end if;
  end if;

  -- 3. The AI's guess.
  if c.cost_fix_now_min is not null or c.cost_fix_now_max is not null then
    return jsonb_build_object(
      'min', c.cost_fix_now_min,
      'max', c.cost_fix_now_max,
      'basis', 'ai_estimate'
    );
  end if;

  return null;
end;
$$;

revoke all on function public.dtc_cost_estimate(text, uuid) from public, anon, authenticated;

-- Replaces the version from 20261221130000: each fault also carries its
-- cost_estimate, priced with the vehicle owner's mechanic.
create or replace function public.vehicle_open_faults_json(p_vehicle_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  with owner_mechanic as (
    select cu.mechanic_id
    from public.vehicle v
    join public.customer cu on cu.id = v.customer_id
    where v.id = p_vehicle_id
  ),
  open_faults as (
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
        'cost_estimate', case when c.code is null then null
                              else public.dtc_cost_estimate(c.code, (select mechanic_id from owner_mechanic)) end,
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

-- 6. Repair stats count parts_used ------------------------------------------------

-- Replaces the version from 20261221130000: "most common part" counts every
-- part in parts_used (and the old part_replaced), ignoring case.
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
  ),
  parts as (
    select btrim(p) as part from fixes, unnest(fixes.parts_used) p
    union all
    select btrim(part_replaced) from fixes
  )
  select case
    when s.n < 3 then jsonb_build_object('fixes', s.n)
    else jsonb_build_object(
      'fixes', s.n,
      'average_cost_gbp', s.avg_cost,
      'average_labour_minutes', s.avg_labour,
      'cleared_percent', s.cleared_pct,
      'most_common_part', (
        select min(part) from parts
        where part is not null and part <> ''
        group by lower(part)
        order by count(*) desc, lower(part)
        limit 1
      )
    )
  end
  from summary s
$$;
