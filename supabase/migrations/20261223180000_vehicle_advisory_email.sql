-- Mechanic PWA: "Send advisory email" on the vehicle page.
--
-- One row per car the signed-in mechanic looks after, with a ready-to-send
-- subject and plain-text body listing the car's open faults (most serious
-- first). The PWA opens the mechanic's own email app with these filled in
-- (a mailto: link); nothing is sent or stored by Meko.
--
-- Additive only: one new read-only view, no table or data changes. Safe to run twice.

create or replace view public.mechanic_vehicle_advisory
with (security_invoker = true) as
select
  mv.vehicle_id,
  mv.customer_email,
  'Vehicle advisory'
    || coalesce(': ' || nullif(car.label, 'car'), '') as subject,
  concat_ws(E'\r\n',
    coalesce('Hi ' || nullif(split_part(btrim(mv.customer_name), ' ', 1), '') || ',', 'Hello,'),
    '',
    case when f.fault_list is null then
      'Good news: we can''t see any open faults on your ' || car.label || ' at the moment.'
    else
      'Here is a summary of the faults we can currently see on your ' || car.label || ':'
        || E'\r\n\r\n' || f.fault_list
        || E'\r\n\r\n' || 'Anything marked High or Critical should be checked soon.'
    end,
    '',
    'Reply to this email'
      || coalesce(' or call us on ' || nullif(btrim(w.phone), ''), '')
      || ' to book a visit.',
    '',
    'Thanks,',
    w.brand_name
  ) as body,
  coalesce(f.fault_count, 0) as open_fault_count
from public.mechanic_vehicles mv
cross join public.my_workshop w
-- "Honda Civic 2016 (AB12 CDE)"; "car" when there is no make, model, name or registration.
cross join lateral (
  select coalesce(
    nullif(concat_ws(' ',
      nullif(mv.vehicle_name, 'Vehicle'),
      '(' || nullif(btrim(mv.registration), '') || ')'), ''),
    'car') as label
) car
left join lateral (
  select
    string_agg(
      '- ' || mf.code
        || coalesce(' ' || nullif(btrim(mf.title), ''), '')
        || coalesce(' (' || initcap(lower(nullif(btrim(mf.severity), ''))) || ')', ''),
      E'\r\n' order by mf.severity_rank, mf.code) as fault_list,
    count(*)::integer as fault_count
  from public.mechanic_faults mf
  where mf.vehicle_id = mv.vehicle_id
) f on true;

revoke all on public.mechanic_vehicle_advisory from anon;
revoke insert, update, delete, truncate on public.mechanic_vehicle_advisory from authenticated;
grant select on public.mechanic_vehicle_advisory to authenticated;
