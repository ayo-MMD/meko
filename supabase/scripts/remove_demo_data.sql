-- Meko: remove the Mechanic PWA demo data (one-off; run in the SQL Editor).
--
-- Deletes ONLY what the demo seed of 2026-12-23 added:
--   rows with ids d0000000-0000-4000-8000-…   (users @demo.meko.test, their
--   customers, cars, faults, appointments/jobs, verified fixes, service
--   history and reviews)
--   the demo fault explanations: P0128 and P0401 are removed; for P0137,
--   P0157, P0171, P0300, P0301, P0420 and P0442 the demo short title, costs
--   and likely parts are cleared (their meaning, symptoms, consequences and
--   severity come from supabase/seed/dtc_catalog.csv)
--   the demo branding on the workshop: brand name "Demo Garage", the
--   placeholder logo and colour #4B39EF (each only if still unchanged)
--
-- Keeps: every other user, customer, car and fault; the workshop itself, its
-- labour rate and opening hours; the parts price list.
--
-- Stops without changing anything if a non-demo row points at a demo row.
-- Run after 20261224130000_optional_fault_title.sql. Safe to run twice: the
-- second run finds nothing to delete.
begin;

do $$
declare
  v_blockers text;
begin
  select string_agg(t || ' ' || n, ', ')
  into v_blockers
  from (
    select 'customer' t, count(*) n from public.customer
     where id::text not like 'd0000000-0000-4000-8000-%' and user_id::text like 'd0000000-0000-4000-8000-%'
    union all select 'vehicle', count(*) from public.vehicle
     where id::text not like 'd0000000-0000-4000-8000-%'
       and (customer_id::text like 'd0000000-0000-4000-8000-%' or user_id::text like 'd0000000-0000-4000-8000-%')
    union all select 'notification', count(*) from public.notification
     where id::text not like 'd0000000-0000-4000-8000-%' and vehicle_id::text like 'd0000000-0000-4000-8000-%'
    union all select 'appointment', count(*) from public.appointment
     where id::text not like 'd0000000-0000-4000-8000-%'
       and (vehicle_id::text like 'd0000000-0000-4000-8000-%' or customer_id::text like 'd0000000-0000-4000-8000-%'
            or notification_id::text like 'd0000000-0000-4000-8000-%')
    union all select 'verified_fixes', count(*) from public.verified_fixes
     where id::text not like 'd0000000-0000-4000-8000-%'
       and (vehicle_id::text like 'd0000000-0000-4000-8000-%' or appointment_id::text like 'd0000000-0000-4000-8000-%')
    union all select 'service_history', count(*) from public.service_history
     where id::text not like 'd0000000-0000-4000-8000-%'
       and (vehicle_id::text like 'd0000000-0000-4000-8000-%' or appointment_id::text like 'd0000000-0000-4000-8000-%')
    union all select 'mechanic_reviews', count(*) from public.mechanic_reviews
     where id::text not like 'd0000000-0000-4000-8000-%'
       and (customer_id::text like 'd0000000-0000-4000-8000-%' or appointment_id::text like 'd0000000-0000-4000-8000-%')
    union all select 'fuel_logs', count(*) from public.fuel_logs
     where vehicle_id::text like 'd0000000-0000-4000-8000-%'
    union all select 'transaction', count(*) from public.transaction
     where customer_id::text like 'd0000000-0000-4000-8000-%' or user_id::text like 'd0000000-0000-4000-8000-%'
    union all select 'subscription', count(*) from public.subscription
     where customer_id::text like 'd0000000-0000-4000-8000-%'
  ) s
  where n > 0;

  if v_blockers is not null then
    raise exception 'Nothing deleted: real rows still point at demo rows (%)', v_blockers;
  end if;
end;
$$;

-- Children first (foreign keys have no ON DELETE CASCADE).
delete from public.mechanic_reviews where id::text like 'd0000000-0000-4000-8000-%';
delete from public.verified_fixes   where id::text like 'd0000000-0000-4000-8000-%';
delete from public.service_history  where id::text like 'd0000000-0000-4000-8000-%';
delete from public.appointment      where id::text like 'd0000000-0000-4000-8000-%';
delete from public.notification     where id::text like 'd0000000-0000-4000-8000-%';
delete from public.vehicle          where id::text like 'd0000000-0000-4000-8000-%';
delete from public.customer         where id::text like 'd0000000-0000-4000-8000-%';
delete from public."user"
where id::text like 'd0000000-0000-4000-8000-%'
  and email like '%@demo.meko.test';

-- Demo fault explanations, matched on their exact demo title so an entry
-- someone has since edited is left alone.
create temp table _demo_dtc (code text primary key, title text not null) on commit drop;
insert into _demo_dtc values
  ('P0128', 'Engine not reaching temperature'),
  ('P0137', 'Rear oxygen sensor low voltage (Bank 1)'),
  ('P0157', 'Rear oxygen sensor low voltage (Bank 2)'),
  ('P0171', 'Engine running lean (Bank 1)'),
  ('P0300', 'Random or multiple cylinder misfire'),
  ('P0301', 'Cylinder 1 misfire'),
  ('P0401', 'Exhaust gas recirculation flow too low'),
  ('P0420', 'Catalytic converter below efficiency (Bank 1)'),
  ('P0442', 'Small fuel vapour leak');

-- Not in the CSV: remove, unless something real now uses the code.
delete from public.dtc_catalog d
using _demo_dtc x
where d.code = x.code
  and d.code in ('P0128', 'P0401')
  and d.source = 'seed_reference'
  and d.short_title = x.title
  and not exists (select 1 from public.verified_fixes f where f.dtc_code = d.code)
  and not exists (select 1 from public.notification n where public.normalize_dtc(n.code, n.raw_code) = d.code);

-- In the CSV: keep the CSV's text, clear what only the demo supplied.
update public.dtc_catalog d
set short_title = null,
    cost_fix_now_min = null,
    cost_fix_now_max = null,
    cost_if_ignored_min = null,
    cost_if_ignored_max = null,
    likely_parts = '{}'
from _demo_dtc x
where d.code = x.code
  and d.code not in ('P0128', 'P0401')
  and d.source = 'seed_reference'
  and d.short_title = x.title;

-- Demo branding on the workshop (logo can't be null, so it becomes blank,
-- which the apps treat as "no logo").
update public.mechanic_settings set brand_name = null
where mechanic_id = '81b45910-e5b7-4ed3-a741-9fd2fb880a80' and brand_name = 'Demo Garage';
update public.mechanic_settings set logo = ''
where mechanic_id = '81b45910-e5b7-4ed3-a741-9fd2fb880a80' and logo = 'https://placehold.co/256x256/png?text=Garage';
update public.mechanic_settings set primary_color = null
where mechanic_id = '81b45910-e5b7-4ed3-a741-9fd2fb880a80' and primary_color = '#4B39EF';

commit;

-- What is left (shown in the SQL Editor).
select
  (select count(*) from public."user" where email like '%@demo.meko.test') as demo_users_left,
  (select count(*) from public.customer) as customers,
  (select count(*) from public.vehicle) as vehicles,
  (select count(*) from public.notification) as faults,
  (select count(*) from public.appointment) as appointments,
  (select count(*) from public.dtc_catalog) as fault_codes_in_library,
  (select count(*) from public.dtc_catalog where short_title is not null) as codes_with_short_title,
  (select count(*) from public.parts_catalog) as parts;
