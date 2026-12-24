-- Mechanic PWA: save a day's opening hours from plain text fields.
--
-- FlutterFlow sends Postgres `time` arguments as full date-times, which `time`
-- won't accept, so the Settings page calls this wrapper with the raw text the
-- mechanic typed ("9", "09:00", "0930", "17.30"). It checks the text, then hands
-- over to mechanic_set_opening_hours, which does the actual save.
--
-- Additive only: one new function, no table or data changes. Safe to run twice.

create or replace function public.mechanic_save_opening_hours(
  p_weekday integer,
  p_opens text default null,
  p_closes text default null,
  p_slot_minutes text default null
)
returns void
language plpgsql
set search_path = public
as $$
declare
  v_pattern constant text := '^([01]?[0-9]|2[0-3])[:.]?([0-5][0-9])?$';
  v_opens text := nullif(btrim(p_opens), '');
  v_closes text := nullif(btrim(p_closes), '');
  v_slot text := nullif(btrim(p_slot_minutes), '');
  v_parts text[];
  v_start time;
  v_end time;
begin
  if v_opens is not null then
    v_parts := regexp_match(v_opens, v_pattern);
    if v_parts is null then
      raise exception 'Use 24-hour times like 09:00 or 17:30' using errcode = '22023', hint = 'time_invalid';
    end if;
    v_start := make_time(v_parts[1]::int, coalesce(v_parts[2], '0')::int, 0);
  end if;

  if v_closes is not null then
    v_parts := regexp_match(v_closes, v_pattern);
    if v_parts is null then
      raise exception 'Use 24-hour times like 09:00 or 17:30' using errcode = '22023', hint = 'time_invalid';
    end if;
    v_end := make_time(v_parts[1]::int, coalesce(v_parts[2], '0')::int, 0);
  end if;

  if v_slot is not null and v_slot !~ '^[0-9]{1,3}$' then
    raise exception 'Appointment length must be a number of minutes' using errcode = '22023', hint = 'slot_invalid';
  end if;

  perform public.mechanic_set_opening_hours(p_weekday, v_start, v_end, coalesce(v_slot::int, 60));
end;
$$;

revoke all on function public.mechanic_save_opening_hours(integer, text, text, text) from public, anon;
grant execute on function public.mechanic_save_opening_hours(integer, text, text, text) to authenticated;
