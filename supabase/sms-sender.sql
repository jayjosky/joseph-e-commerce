-- MM Happy Shop: SMS sender set-up (Africa's Talking).
-- Run in the Supabase SQL Editor AFTER deploying the send-sms function
-- (supabase/functions/send-sms/index.ts) and setting its secrets.

-- 1. Columns to track each message's attempts and any error.
alter table public.sms_outbox add column if not exists attempts integer not null default 0;
alter table public.sms_outbox add column if not exists error text;
alter table public.sms_outbox add column if not exists sent_at timestamptz;

-- 2. Run the sender every minute.
-- Replace REPLACE_WITH_SMS_CRON_SECRET with the same value you set as the SMS_CRON_SECRET secret.
-- Keep the real value only in the SQL Editor; don't save it in the project files.
create extension if not exists pg_cron;
create extension if not exists pg_net;

select cron.schedule(
  'send-sms',
  '* * * * *',
  $$
  select net.http_post(
    url := 'https://pneobqhebdmwiarfdtsw.supabase.co/functions/v1/send-sms',
    headers := jsonb_build_object('x-cron-secret', 'REPLACE_WITH_SMS_CRON_SECRET', 'Content-Type', 'application/json'),
    body := '{}'::jsonb
  );
  $$
);
