-- Cadence · Day rail: day settings and planned sessions. Run in the Supabase SQL editor after schema.sql.
-- Safe to re-run. New projects can skip it: week.sql and text-reminders.sql create everything the app uses.
-- The discord_* columns and remind_before are left from the Discord reminders, and nothing reads them any more.

-- One row per user. Everything the reminder job needs lives here, so it never reads auth.users.
create table if not exists day_settings (
  user_id             uuid primary key default auth.uid() references auth.users on delete cascade,
  timezone            text not null default 'UTC',          -- IANA, written from the browser
  day_start           time not null default '09:00',
  wind_down           time not null default '22:00',        -- also when the recap is sent
  buffer_minutes      int  not null default 5  check (buffer_minutes between 0 and 60),
  min_window_minutes  int  not null default 30 check (min_window_minutes between 15 and 240),
  calendars           jsonb not null default '[]'::jsonb,   -- [{ "name": "Classes", "url": "https://calendar.google.com/calendar/ical/.../basic.ics" }]
  discord_webhook_url text check (discord_webhook_url ~ '^https://(discord|discordapp)\.com/api/webhooks/[0-9]+/[A-Za-z0-9_-]+$'),
  discord_user_id     text check (discord_user_id ~ '^[0-9]{15,22}$'),
  app_url             text,                                 -- origin for links in messages, written from the browser
  remind_before       boolean not null default true,
  remind_start        boolean not null default true,
  remind_nudge        boolean not null default true,
  remind_recap        boolean not null default true,
  recap_sent_on       date,
  updated_at          timestamptz not null default now()
);

create table if not exists planned_sessions (
  id             uuid primary key default gen_random_uuid(),
  user_id        uuid not null default auth.uid() references auth.users on delete cascade,
  starts_at      timestamptz not null,
  ends_at        timestamptz not null,                      -- the hard stop: next event minus buffer, or wind-down
  label          text not null default '',                  -- "Between classes", "Tonight"
  until_label    text not null default '',                  -- what ends it: "PSYCH 7A · Discussion", or "" for wind-down
  plan           jsonb not null default '[]'::jsonb,        -- [{ task_id, task_title, category_id, minutes, suggested }] in block order
  status         text not null default 'planned'
                 check (status in ('planned', 'started', 'caught_up', 'skipped', 'missed')),
  session_id     uuid references sessions on delete set null,
  skip_reason    text,
  remind         boolean not null default true,             -- false = no texts about this block
  before_sent_at timestamptz,
  start_sent_at  timestamptz,
  nudge_sent_at  timestamptz,
  created_at     timestamptz not null default now(),
  check (ends_at > starts_at)
);
create index if not exists planned_sessions_due on planned_sessions (status, starts_at);
create index if not exists planned_sessions_user on planned_sessions (user_id, starts_at);

-- RLS: owner-only, same as every other table.
do $$
declare t text;
begin
  foreach t in array array['day_settings','planned_sessions'] loop
    execute format('alter table %I enable row level security', t);
    if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = t and policyname = 'owner all') then
      execute format('create policy "owner all" on %I for all using (user_id = auth.uid()) with check (user_id = auth.uid())', t);
    end if;
  end loop;
end $$;

-- The reminder job that used to be here posted to Discord. It's in text-reminders.sql now, and sends texts.
