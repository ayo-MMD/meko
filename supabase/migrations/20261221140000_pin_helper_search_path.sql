-- Pin search_path on three helper functions from
-- 20261221130000_fault_catalog_appointments_fuel.sql (Supabase security
-- advisor: function_search_path_mutable). Changes function settings only;
-- no table or row is touched. Safe to re-run.

alter function public.normalize_dtc(text, text) set search_path = public;
alter function public.severity_rank(text) set search_path = public;
alter function public.dtc_catalog_before_write() set search_path = public;
