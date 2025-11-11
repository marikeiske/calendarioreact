
-- Migration: 20251029000038
-- Tabela de perfis de usuários (necessária para vincular eventos)
CREATE TABLE public.profiles (
  id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE PRIMARY KEY,
  name TEXT,
  email TEXT,
  role TEXT DEFAULT 'user' CHECK (role IN ('user', 'admin')),
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
);

-- Habilitar RLS
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

-- Políticas RLS para profiles
CREATE POLICY "Users can view their own profile"
  ON public.profiles
  FOR SELECT
  USING (auth.uid() = id);

CREATE POLICY "Users can update their own profile"
  ON public.profiles
  FOR UPDATE
  USING (auth.uid() = id);

CREATE POLICY "Users can insert their own profile"
  ON public.profiles
  FOR INSERT
  WITH CHECK (auth.uid() = id);

-- Função para criar perfil automaticamente ao registrar
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  INSERT INTO public.profiles (id, name, email)
  VALUES (
    NEW.id,
    NEW.raw_user_meta_data->>'name',
    NEW.email
  );
  RETURN NEW;
END;
$$;

-- Trigger para criar perfil ao registrar
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION public.handle_new_user();

-- Tabela de eventos
CREATE TABLE public.events (
  id UUID NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  description TEXT,
  start_date TIMESTAMP WITH TIME ZONE NOT NULL,
  end_date TIMESTAMP WITH TIME ZONE NOT NULL,
  color TEXT NOT NULL DEFAULT '#3b82f6',
  is_all_day BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
);

-- Índices para performance
CREATE INDEX idx_events_user_id ON public.events(user_id);
CREATE INDEX idx_events_start_date ON public.events(start_date);

-- Habilitar RLS
ALTER TABLE public.events ENABLE ROW LEVEL SECURITY;

-- Políticas RLS para events
CREATE POLICY "Users can view their own events"
  ON public.events
  FOR SELECT
  USING (auth.uid() = user_id);

CREATE POLICY "Users can create their own events"
  ON public.events
  FOR INSERT
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can update their own events"
  ON public.events
  FOR UPDATE
  USING (auth.uid() = user_id);

CREATE POLICY "Users can delete their own events"
  ON public.events
  FOR DELETE
  USING (auth.uid() = user_id);

-- Função para atualizar updated_at
CREATE OR REPLACE FUNCTION public.update_updated_at_column()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Trigger para atualizar updated_at automaticamente
CREATE TRIGGER update_events_updated_at
  BEFORE UPDATE ON public.events
  FOR EACH ROW
  EXECUTE FUNCTION public.update_updated_at_column();

-- Tabela de lembretes
CREATE TABLE public.reminders (
  id UUID NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  event_id UUID NOT NULL REFERENCES public.events(id) ON DELETE CASCADE,
  minutes_before INTEGER NOT NULL CHECK (minutes_before IN (5, 15, 30, 60)),
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
);

-- Índice para performance
CREATE INDEX idx_reminders_event_id ON public.reminders(event_id);

-- Habilitar RLS
ALTER TABLE public.reminders ENABLE ROW LEVEL SECURITY;

-- Políticas RLS para reminders (baseadas no evento)
CREATE POLICY "Users can view reminders of their events"
  ON public.reminders
  FOR SELECT
  USING (
    EXISTS (
      SELECT 1 FROM public.events
      WHERE events.id = reminders.event_id
      AND events.user_id = auth.uid()
    )
  );

CREATE POLICY "Users can create reminders for their events"
  ON public.reminders
  FOR INSERT
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.events
      WHERE events.id = reminders.event_id
      AND events.user_id = auth.uid()
    )
  );

CREATE POLICY "Users can delete reminders of their events"
  ON public.reminders
  FOR DELETE
  USING (
    EXISTS (
      SELECT 1 FROM public.events
      WHERE events.id = reminders.event_id
      AND events.user_id = auth.uid()
    )
  );

-- Tabela de feriados (pública, todos podem ver)
CREATE TABLE public.holidays (
  id UUID NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  date DATE NOT NULL,
  name TEXT NOT NULL,
  country TEXT NOT NULL DEFAULT 'BR',
  last_synced_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  UNIQUE(date, country)
);

-- Índice para performance
CREATE INDEX idx_holidays_date ON public.holidays(date);
CREATE INDEX idx_holidays_country ON public.holidays(country);

-- Habilitar RLS
ALTER TABLE public.holidays ENABLE ROW LEVEL SECURITY;

-- Políticas RLS para holidays (todos podem ver)
CREATE POLICY "Anyone can view holidays"
  ON public.holidays
  FOR SELECT
  USING (true);

-- Apenas admins podem inserir/atualizar feriados
CREATE POLICY "Only admins can insert holidays"
  ON public.holidays
  FOR INSERT
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.profiles
      WHERE profiles.id = auth.uid()
      AND profiles.role = 'admin'
    )
  );

CREATE POLICY "Only admins can update holidays"
  ON public.holidays
  FOR UPDATE
  USING (
    EXISTS (
      SELECT 1 FROM public.profiles
      WHERE profiles.id = auth.uid()
      AND profiles.role = 'admin'
    )
  );

-- Migration: 20251029004216
-- Drop existing restrictive policies
DROP POLICY IF EXISTS "Only admins can insert holidays" ON holidays;
DROP POLICY IF EXISTS "Only admins can update holidays" ON holidays;

-- Allow authenticated users to insert holidays
CREATE POLICY "Authenticated users can insert holidays"
ON holidays
FOR INSERT
TO authenticated
WITH CHECK (true);

-- Allow authenticated users to update holidays
CREATE POLICY "Authenticated users can update holidays"
ON holidays
FOR UPDATE
TO authenticated
USING (true);

-- Migration: 20251111211713
-- Add notification_sent column to track sent reminders
ALTER TABLE public.reminders
ADD COLUMN notification_sent BOOLEAN NOT NULL DEFAULT false;

-- Add index for efficient querying of pending notifications
CREATE INDEX idx_reminders_notification_sent ON public.reminders(notification_sent);

-- Create function to get pending reminders
CREATE OR REPLACE FUNCTION public.get_pending_reminders()
RETURNS TABLE (
  reminder_id uuid,
  event_id uuid,
  event_title text,
  event_start_date timestamptz,
  event_description text,
  user_email text,
  minutes_before integer
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RETURN QUERY
  SELECT 
    r.id as reminder_id,
    e.id as event_id,
    e.title as event_title,
    e.start_date as event_start_date,
    e.description as event_description,
    p.email as user_email,
    r.minutes_before
  FROM reminders r
  INNER JOIN events e ON r.event_id = e.id
  INNER JOIN profiles p ON e.user_id = p.id
  WHERE r.notification_sent = false
    AND e.start_date - (r.minutes_before * INTERVAL '1 minute') <= NOW()
    AND e.start_date > NOW();
END;
$$;

-- Migration: 20251111212143
-- Create enum for recurrence frequency
CREATE TYPE recurrence_frequency AS ENUM ('daily', 'weekly', 'monthly', 'yearly');

-- Create recurrence rules table
CREATE TABLE public.recurrence_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  event_id UUID NOT NULL REFERENCES public.events(id) ON DELETE CASCADE,
  frequency recurrence_frequency NOT NULL,
  interval INTEGER NOT NULL DEFAULT 1,
  end_date TIMESTAMPTZ,
  occurrences INTEGER,
  days_of_week INTEGER[], -- 0=Sunday, 1=Monday, ..., 6=Saturday (for weekly)
  day_of_month INTEGER, -- for monthly
  month_of_year INTEGER, -- for yearly
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CONSTRAINT valid_interval CHECK (interval > 0),
  CONSTRAINT valid_days_of_week CHECK (
    days_of_week IS NULL OR 
    (array_length(days_of_week, 1) > 0 AND 
     days_of_week <@ ARRAY[0,1,2,3,4,5,6])
  ),
  CONSTRAINT valid_day_of_month CHECK (day_of_month IS NULL OR (day_of_month >= 1 AND day_of_month <= 31)),
  CONSTRAINT valid_month_of_year CHECK (month_of_year IS NULL OR (month_of_year >= 1 AND month_of_year <= 12))
);

-- Enable RLS
ALTER TABLE public.recurrence_rules ENABLE ROW LEVEL SECURITY;

-- RLS Policies for recurrence_rules
CREATE POLICY "Users can view their own recurrence rules"
ON public.recurrence_rules
FOR SELECT
USING (
  EXISTS (
    SELECT 1 FROM events 
    WHERE events.id = recurrence_rules.event_id 
    AND events.user_id = auth.uid()
  )
);

CREATE POLICY "Users can create recurrence rules for their events"
ON public.recurrence_rules
FOR INSERT
WITH CHECK (
  EXISTS (
    SELECT 1 FROM events 
    WHERE events.id = recurrence_rules.event_id 
    AND events.user_id = auth.uid()
  )
);

CREATE POLICY "Users can update their own recurrence rules"
ON public.recurrence_rules
FOR UPDATE
USING (
  EXISTS (
    SELECT 1 FROM events 
    WHERE events.id = recurrence_rules.event_id 
    AND events.user_id = auth.uid()
  )
);

CREATE POLICY "Users can delete their own recurrence rules"
ON public.recurrence_rules
FOR DELETE
USING (
  EXISTS (
    SELECT 1 FROM events 
    WHERE events.id = recurrence_rules.event_id 
    AND events.user_id = auth.uid()
  )
);

-- Add is_recurring flag to events table
ALTER TABLE public.events
ADD COLUMN is_recurring BOOLEAN NOT NULL DEFAULT false;

-- Create function to generate recurring event instances
CREATE OR REPLACE FUNCTION public.get_recurring_events(
  start_range TIMESTAMPTZ,
  end_range TIMESTAMPTZ,
  p_user_id UUID
)
RETURNS TABLE (
  id UUID,
  title TEXT,
  description TEXT,
  start_date TIMESTAMPTZ,
  end_date TIMESTAMPTZ,
  color TEXT,
  is_all_day BOOLEAN,
  is_recurring BOOLEAN,
  parent_event_id UUID
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RETURN QUERY
  WITH RECURSIVE recurring_dates AS (
    -- Base case: get recurring events with their rules
    SELECT 
      e.id as parent_id,
      e.title,
      e.description,
      e.start_date,
      e.end_date,
      e.color,
      e.is_all_day,
      e.is_recurring,
      rr.frequency,
      rr.interval,
      rr.end_date as rule_end_date,
      rr.occurrences,
      rr.days_of_week,
      0 as occurrence_count,
      e.start_date as current_start,
      e.end_date as current_end
    FROM events e
    INNER JOIN recurrence_rules rr ON e.id = rr.event_id
    WHERE e.user_id = p_user_id
      AND e.is_recurring = true
      AND e.start_date <= end_range
      AND (rr.end_date IS NULL OR rr.end_date >= start_range)
    
    UNION ALL
    
    -- Recursive case: generate next occurrence
    SELECT
      rd.parent_id,
      rd.title,
      rd.description,
      rd.start_date,
      rd.end_date,
      rd.color,
      rd.is_all_day,
      rd.is_recurring,
      rd.frequency,
      rd.interval,
      rd.rule_end_date,
      rd.occurrences,
      rd.days_of_week,
      rd.occurrence_count + 1,
      CASE rd.frequency
        WHEN 'daily' THEN rd.current_start + (rd.interval || ' days')::INTERVAL
        WHEN 'weekly' THEN rd.current_start + (rd.interval * 7 || ' days')::INTERVAL
        WHEN 'monthly' THEN rd.current_start + (rd.interval || ' months')::INTERVAL
        WHEN 'yearly' THEN rd.current_start + (rd.interval || ' years')::INTERVAL
      END,
      CASE rd.frequency
        WHEN 'daily' THEN rd.current_end + (rd.interval || ' days')::INTERVAL
        WHEN 'weekly' THEN rd.current_end + (rd.interval * 7 || ' days')::INTERVAL
        WHEN 'monthly' THEN rd.current_end + (rd.interval || ' months')::INTERVAL
        WHEN 'yearly' THEN rd.current_end + (rd.interval || ' years')::INTERVAL
      END
    FROM recurring_dates rd
    WHERE 
      -- Stop conditions
      (rd.occurrences IS NULL OR rd.occurrence_count < rd.occurrences)
      AND (rd.rule_end_date IS NULL OR 
           CASE rd.frequency
             WHEN 'daily' THEN rd.current_start + (rd.interval || ' days')::INTERVAL
             WHEN 'weekly' THEN rd.current_start + (rd.interval * 7 || ' days')::INTERVAL
             WHEN 'monthly' THEN rd.current_start + (rd.interval || ' months')::INTERVAL
             WHEN 'yearly' THEN rd.current_start + (rd.interval || ' years')::INTERVAL
           END <= rd.rule_end_date)
      AND CASE rd.frequency
            WHEN 'daily' THEN rd.current_start + (rd.interval || ' days')::INTERVAL
            WHEN 'weekly' THEN rd.current_start + (rd.interval * 7 || ' days')::INTERVAL
            WHEN 'monthly' THEN rd.current_start + (rd.interval || ' months')::INTERVAL
            WHEN 'yearly' THEN rd.current_start + (rd.interval || ' years')::INTERVAL
          END <= end_range
      AND rd.occurrence_count < 100 -- Safety limit
  )
  SELECT 
    rd.parent_id as id,
    rd.title,
    rd.description,
    rd.current_start as start_date,
    rd.current_end as end_date,
    rd.color,
    rd.is_all_day,
    rd.is_recurring,
    rd.parent_id as parent_event_id
  FROM recurring_dates rd
  WHERE rd.current_start >= start_range
    AND rd.current_start <= end_range
  ORDER BY rd.current_start;
END;
$$;
