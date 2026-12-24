-- Meko: fault codes may come without a short title.
--
-- The reference library in supabase/seed/dtc_catalog.csv has a plain-English
-- meaning, symptoms, consequences and severity for each code, but no short
-- title, costs or likely parts. short_title becomes optional; the apps show
-- the meaning where the title would be.
--
-- Changes no rows. Safe to run more than once.

alter table public.dtc_catalog
  alter column short_title drop not null;

comment on column public.dtc_catalog.short_title is
  'Optional one-line name, e.g. "System too lean (Bank 1)". When empty, show explanation instead.';

-- Home "Live Diagnostics", the Unbooked tab and the advisory email: the title
-- falls back to the plain-English meaning. Same columns as before.
create or replace view public.mechanic_faults
with (security_invoker = true) as
select distinct on (n.vehicle_id, public.normalize_dtc(n.code, n.raw_code))
  n.id as notification_id,
  n.vehicle_id,
  public.normalize_dtc(n.code, n.raw_code) as code,
  coalesce(nullif(btrim(d.short_title), ''),
           nullif(btrim(d.explanation), ''),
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
