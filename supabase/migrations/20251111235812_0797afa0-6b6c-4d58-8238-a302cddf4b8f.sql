-- Fix search_path for all functions to improve security
ALTER FUNCTION public.handle_new_user() SET search_path = public;
ALTER FUNCTION public.update_updated_at_column() SET search_path = public;
ALTER FUNCTION public.get_pending_reminders() SET search_path = public;
ALTER FUNCTION public.get_recurring_events(timestamp with time zone, timestamp with time zone, uuid) SET search_path = public;