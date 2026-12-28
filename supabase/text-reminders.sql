-- Cadence · Text reminders. Run in the Supabase SQL editor after schema.sql and week.sql. Safe to re-run.
--
-- Two jobs run every minute, because nothing in the browser runs while Cadence is closed:
--
--   cadence_reminder_tick()  marks blocks started or missed, and queues texts: morning, start, nudge, call-out, recap
--   cadence_session_tick()   ends a timed block whose timer ran out with no window open to end it, and texts the total
--
-- The flow: the tick adds a row to text_messages and pings the cadence-text Edge Function through pg_net. The
-- function claims what's due with cadence_text_next(), sends it, and reports back with cadence_text_done(). The next
-- tick pings again for anything still waiting, so a failed send is retried up to three times.
--
-- Replies come in through the same function, at /inbound. It saves each with cadence_text_receive(), acts on it with the
-- functions in session-actions.sql, and queues the answer with cadence_text_reply(). The texts below ask for those
-- replies, so deploy the function and point Sendblue's receive webhook at it before running this.
--
-- This replaces the Discord reminders day-rail.sql used to have. See "Text reminders" in the README for the Edge
-- Function, the Sendblue account and the Vault secrets.

create extension if not exists pg_cron;
create extension if not exists pg_net;

-- ---------- columns and tables ----------

-- Who started a session. The hard-stop job moves 'text' and 'claude' sessions along by itself.
alter table sessions add column if not exists source text not null default 'app'
  check (source in ('app', 'claude', 'text'));

alter table day_settings
  add column if not exists phone_e164 text unique check (phone_e164 ~ '^\+[1-9][0-9]{7,14}$'),
  add column if not exists phone_set_at timestamptz,           -- when the number last changed; Settings ignores older texts
  -- The reminder job reads these; week.sql alone doesn't create them.
  add column if not exists app_url text,                       -- unused since texts take replies instead of links
  add column if not exists remind_start boolean not null default true,
  add column if not exists remind_nudge boolean not null default true,
  add column if not exists remind_recap boolean not null default true,
  add column if not exists recap_at time not null default '22:00', -- the nightly check-in
  add column if not exists recap_sent_on date,
  -- Morning plan, call-outs and pausing.
  add column if not exists remind_morning boolean not null default true,
  add column if not exists morning_at time not null default '08:15',
  add column if not exists morning_sent_on date,
  add column if not exists remind_callout boolean not null default true,
  add column if not exists texts_paused_until date,            -- the local day texts come back on
  -- The Google calendar blocks come from (its id); null = they're planned in Cadence. cadence-text copies it into
  -- planned_sessions, with cadence_sync_calendar_as() in session-actions.sql.
  add column if not exists block_calendar text,
  add column if not exists block_calendar_next_at timestamptz not null default '-infinity', -- when to read it again
  add column if not exists block_calendar_synced_at timestamptz,
  add column if not exists block_calendar_error text;
alter table planned_sessions add column if not exists callout_sent_at timestamptz;
alter table planned_sessions add column if not exists redo_at timestamptz; -- see session-actions.sql, like the next one
alter table planned_sessions add column if not exists google_event_id text;

-- Texts out (the send queue) and in (dedupe, and what a reply refers to).
create table if not exists text_messages (
  id              uuid primary key default gen_random_uuid(),
  user_id         uuid not null references auth.users on delete cascade,
  direction       text not null check (direction in ('out', 'in')),
  kind            text not null,      -- morning, start, nudge, end, callout, recap, ask_reason, reply, command, test
  body            text not null,
  planned_id      uuid references planned_sessions on delete set null,
  session_id      uuid references sessions on delete set null,
  provider_handle text unique,        -- Sendblue's message_handle
  status          text not null default 'queued'
                  check (status in ('queued', 'sending', 'sent', 'failed', 'received', 'processed')),
  attempts        int not null default 0,
  next_try_at     timestamptz not null default now(),  -- queued: when to try; sending or received: when to give up on that try
  send_before     timestamptz,        -- a late reminder is dropped, not sent
  sent_at         timestamptz,
  error           text,
  created_at      timestamptz not null default now()
);
create index if not exists text_messages_user on text_messages (user_id, created_at desc);
create index if not exists text_messages_due on text_messages (next_try_at) where status in ('queued', 'sending');
create index if not exists text_messages_planned on text_messages (planned_id);

-- Owners can read their texts (Settings shows the last one); only the jobs and the Edge Function write them.
alter table text_messages enable row level security;
drop policy if exists "owner read" on text_messages;
create policy "owner read" on text_messages for select using (user_id = auth.uid());

-- ---------- triggers ----------

-- A moved block gets its reminders again, wherever it was moved from.
create or replace function cadence_planned_moved() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.starts_at is distinct from old.starts_at then
    new.before_sent_at := null;
    new.start_sent_at := null;
    new.nudge_sent_at := null;
  end if;
  return new;
end $$;
drop trigger if exists cadence_planned_moved on planned_sessions;
create trigger cadence_planned_moved before update of starts_at on planned_sessions
  for each row execute function cadence_planned_moved();

create or replace function cadence_phone_changed() returns trigger
language plpgsql set search_path = public as $$
begin
  if tg_op = 'INSERT' or new.phone_e164 is distinct from old.phone_e164 then
    new.phone_set_at := case when new.phone_e164 is not null then now() end;
  end if;
  return new;
end $$;
drop trigger if exists cadence_phone_changed on day_settings;
create trigger cadence_phone_changed before insert or update on day_settings
  for each row execute function cadence_phone_changed();

-- ---------- helpers ----------

-- A timezone Postgres knows, else UTC, so one bad value can't fail the whole tick.
create or replace function cadence_tz(tz text) returns text
language sql stable set search_path = public as $$
  select coalesce((select name from pg_timezone_names where name = tz limit 1), 'UTC')
$$;

-- "1:30 PM", or "1:30" when short.
create or replace function cadence_clock(ts timestamptz, tz text, short boolean default false) returns text
language sql stable set search_path = public as $$
  select to_char(ts at time zone cadence_tz(tz), case when short then 'FMHH12:MI' else 'FMHH12:MI AM' end)
$$;

-- "1h 25m", "45m", "3h"
create or replace function cadence_len(minutes int) returns text
language sql immutable set search_path = public as $$
  select case
    when minutes >= 60 and minutes % 60 = 0 then (minutes / 60) || 'h'
    when minutes >= 60 then (minutes / 60) || 'h ' || (minutes % 60) || 'm'
    else minutes || 'm'
  end
$$;

-- Texts about a block name its category and nothing else you typed: they pass through a shared number. Only the nightly
-- check-in names tasks.
create or replace function cadence_block_name(p planned_sessions) returns text
language sql stable set search_path = public as $$
  select coalesce((select left(name, 40) from categories where id = p.category_id), 'Session')
$$;

create or replace function cadence_texts_paused(s day_settings) returns boolean
language sql stable set search_path = public as $$
  select coalesce((now() at time zone cadence_tz(s.timezone))::date < s.texts_paused_until, false)
$$;

-- Blocks in a row that a category was texted about and never started.
-- A skip with a reason doesn't count or reset it.
create or replace function cadence_miss_streak(uid uuid, category uuid) returns int
language sql stable set search_path = public as $$
  with recent as (
    select status, row_number() over (order by starts_at desc) as n
    from planned_sessions
    where user_id = uid and category_id = category and starts_at > now() - interval '14 days'
      and (status in ('started', 'caught_up') or (status = 'missed' and start_sent_at is not null))
  )
  select count(*)::int from recent
  where n < coalesce((select min(n) from recent where status <> 'missed'), 1000000)
$$;

-- ---------- what the texts say ----------
-- Like a friend texting: lowercase, short, no full stop at the end. Straight quotes and no long dashes or dots: one other
-- character makes an SMS cost and split more.

create or replace function cadence_msg_text_start(p planned_sessions, s day_settings) returns text
language sql stable set search_path = public as $$
  select 'hey, time for ' || cadence_block_name(p) || ', till ' || cadence_clock(p.ends_at, s.timezone, true) || '. say go when you start, or send a new time like 4pm, or skip'
$$;

-- A block with less than 15 minutes left can't be started, so a short block's nudge doesn't offer GO.
create or replace function cadence_msg_text_nudge(p planned_sessions, s day_settings) returns text
language sql stable set search_path = public as $$
  select case
    when p.ends_at < now() + interval '15 minutes' then
      'not enough time left for ' || cadence_block_name(p) || ' now. wanna send me a new time? or say skip and why'
    else 'you on ' || cadence_block_name(p) || ' yet? say go, a new time, or skip'
  end
$$;

create or replace function cadence_msg_text_callout(p planned_sessions, s day_settings, misses int) returns text
language sql stable set search_path = public as $$
  select 'that''s ' || misses || ' ' || cadence_block_name(p) || ' blocks in a row that didn''t happen. '
    || 'wanna change the plan? say shorter, a new time, or drop to skip it this week'
$$;

create or replace function cadence_msg_text_morning(s day_settings) returns text
language sql stable set search_path = public as $$
  select 'morning! nothing planned today. say same to copy your last planned day, or send me something like bass 8:30, leetcode 2'
$$;

create or replace function cadence_minutes_logged(p_session uuid) returns int
language sql stable set search_path = public as $$
  select round(coalesce(sum(spent_seconds), 0) / 60.0)::int from session_blocks where session_id = p_session
$$;

-- "Bass", or null for a session that covered several categories.
create or replace function cadence_session_name(p_session uuid) returns text
language sql stable set search_path = public as $$
  select case when count(distinct b.category_id) = 1 then left(min(c.name), 40) end
  from session_blocks b join categories c on c.id = b.category_id
  where b.session_id = p_session and b.started_at is not null
$$;

create or replace function cadence_msg_text_end(p_session uuid) returns text
language sql stable set search_path = public as $$
  select 'time''s up' || coalesce(' on ' || cadence_session_name(p_session), '') || ', put you down for ' || cadence_minutes_logged(p_session)
    || ' min. if it was less just text me the minutes'
$$;

-- Open tasks due today or before, on the user's day. An archived category's don't show in the app, so they aren't here.
create or replace function cadence_tasks_due(s day_settings) returns table (title text, due_date date, late boolean)
language sql stable set search_path = public as $$
  select left(regexp_replace(btrim(t.title), '\s+', ' ', 'g'), 80), t.due_date, t.due_date < (now() at time zone cadence_tz(s.timezone))::date
  from tasks t join categories c on c.id = t.category_id
  where t.user_id = s.user_id and not c.archived and t.done_at is null
    and t.due_date <= (now() at time zone cadence_tz(s.timezone))::date
  order by t.due_date, t.created_at
$$;

-- The nightly check-in: how today's blocks went, then every task still open from today and before, and a question. The
-- answer ("i was busy today, i'll do it tmr") is read by Claude, in _shared/understand.ts.
-- A category already called out today isn't brought up again. Minutes nobody answered the end text about still count, and
-- are asked about.
create or replace function cadence_msg_text_recap(s day_settings) returns text
language plpgsql stable set search_path = public as $$
declare
  most constant int := 15; -- tasks named from before today; the rest are counted
  t record; missed text[]; unconfirmed text; today_list text; late_list text; late_count int; msg text;
begin
  with today as (
    select p.* from planned_sessions p
    where p.user_id = s.user_id
      and (p.starts_at at time zone cadence_tz(s.timezone))::date = (now() at time zone cadence_tz(s.timezone))::date
  )
  select count(*) filter (where status in ('started', 'caught_up'))::int as done, count(*)::int as planned,
    count(*) filter (where status = 'planned')::int as ahead,
    -- A session still running counts what it has so far.
    coalesce((select sum(case when b.resumed_at is null then b.spent_seconds
                              else least(b.planned_minutes * 60, b.spent_seconds + extract(epoch from now() - b.resumed_at)) end)
              from session_blocks b where b.session_id in (select session_id from today)), 0)::int / 60 as minutes,
    array(select session_id from today where session_id is not null) as sessions
  into t from today;

  select array_agg(distinct cadence_block_name(p) order by cadence_block_name(p)) into missed
  from planned_sessions p
  where p.user_id = s.user_id and p.status = 'missed'
    and (p.starts_at at time zone cadence_tz(s.timezone))::date = (now() at time zone cadence_tz(s.timezone))::date
    and not exists (select 1 from planned_sessions c where c.user_id = p.user_id and c.callout_sent_at is not null
                      and c.category_id is not distinct from p.category_id
                      and (c.starts_at at time zone cadence_tz(s.timezone))::date = (now() at time zone cadence_tz(s.timezone))::date);

  select string_agg(coalesce(cadence_session_name(e.id), 'one session') || ' ' || cadence_minutes_logged(e.id) || ' min', ', ' order by e.ended_at) into unconfirmed
  from sessions e
  where e.id = any(t.sessions) and e.ended_at is not null and cadence_minutes_logged(e.id) > 0
    and exists (select 1 from text_messages m where m.session_id = e.id and m.kind = 'end' and m.status = 'sent')
    and not exists (select 1 from text_messages m where m.session_id = e.id and m.direction = 'in');

  select string_agg('- ' || d.title, E'\n') into today_list from cadence_tasks_due(s) d where not d.late;
  select string_agg('- ' || d.title || ' (' || to_char(d.due_date, 'FMMon FMDD') || ')', E'\n') filter (where d.n <= most), count(*)::int
  into late_list, late_count
  from (select *, row_number() over () as n from cadence_tasks_due(s) where late) d;

  msg := case
    when t.planned = 0 then 'hey, checking in'
    when t.done = t.planned then 'hey, checking in. you did ' || case t.planned when 1 then 'your block' else 'all ' || t.planned || ' blocks' end || ' today'
    else 'hey, checking in. you did ' || t.done || ' of ' || t.planned || ' blocks today'
  end || case when t.minutes > 0 then ', ' || cadence_len(t.minutes) else '' end
      || case when t.done = t.planned and t.planned > 0 then ', nice' else '' end
      || case when t.ahead > 0 then ', ' || t.ahead || ' still to go' else '' end;
  if exists (select 1 from planned_sessions p where p.user_id = s.user_id and p.status = 'caught_up' and p.session_id is null and p.google_event_id is not null
               and (p.starts_at at time zone cadence_tz(s.timezone))::date = (now() at time zone cadence_tz(s.timezone))::date) then
    msg := msg || '. i''m counting whatever you didn''t color red as done, so tell me if one didn''t happen';
  end if;
  if cardinality(missed) = 1 then
    msg := msg || '. ' || missed[1] || ' didn''t happen, send me a time if you wanna do it tmr, or say skip and why';
  elsif cardinality(missed) > 1 then
    msg := msg || '. ' || array_to_string(missed[:cardinality(missed) - 1], ', ') || ' and ' || missed[cardinality(missed)]
      || ' didn''t happen, say like ' || lower(missed[1]) || ' 4pm to redo one, or skip ' || lower(missed[1]) || ' and why';
  end if;
  if unconfirmed is not null then
    msg := msg || '. i''ve got ' || unconfirmed || ', if it was less say like bass 20 min';
  end if;
  if today_list is not null then msg := msg || E'\n\nstill on your list for today:\n' || today_list; end if;
  if late_list is not null then
    msg := msg || E'\n\n' || case when today_list is null then 'still on your list' else 'and' end || E' from before:\n' || late_list
      || case when late_count > most then E'\n- and ' || late_count - most || ' more' else '' end;
  end if;
  if today_list is not null or late_list is not null then
    msg := msg || E'\n\nget to any of these? if not, what happened and when do you wanna do them? like "i was busy today, i''ll do it tmr"';
  end if;
  return msg;
end $$;

-- ---------- the queue ----------

-- Ping the Edge Function, if its URL and secret are in Vault. pg_net sends after the transaction commits.
-- Returns false when they aren't.
create or replace function cadence_text_kick() returns boolean
language plpgsql security definer set search_path = public as $$
declare url text; secret text;
begin
  if to_regclass('vault.decrypted_secrets') is null then return false; end if;
  execute $q$select (select decrypted_secret from vault.decrypted_secrets where name = 'cadence_text_url' limit 1),
                    (select decrypted_secret from vault.decrypted_secrets where name = 'cadence_text_secret' limit 1)$q$
    into url, secret;
  if url is null or secret is null then return false; end if;
  perform net.http_post(
    url := url,
    body := '{}'::jsonb,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cadence-secret', secret),
    timeout_milliseconds := 60000
  );
  return true;
end $$;

-- Queue one text. Past 20 reminders in a local day it's recorded as failed instead, so a bug can't flood the phone.
-- Answers to replies have their own limit of 60, so a chatty day doesn't use up the reminders.
drop function if exists cadence_text_queue(uuid, text, text, uuid, timestamptz); -- before it took a session
create or replace function cadence_text_queue(uid uuid, what text, msg text, planned uuid default null, before timestamptz default null, session uuid default null)
returns uuid
language plpgsql security definer set search_path = public as $$
declare z text; answer boolean := what in ('reply', 'ask_reason'); cap int := case when what in ('reply', 'ask_reason') then 60 else 20 end;
  full_today boolean; made uuid;
begin
  perform pg_advisory_xact_lock(hashtext('cadence_text:' || uid));
  select cadence_tz(timezone) into z from day_settings where user_id = uid;
  select count(*) >= cap into full_today from text_messages
  where user_id = uid and direction = 'out' and (kind in ('reply', 'ask_reason')) = answer and (attempts > 0 or status in ('queued', 'sending'))
    and created_at >= date_trunc('day', now() at time zone z) at time zone z;
  insert into text_messages (user_id, direction, kind, body, planned_id, session_id, send_before, status, error)
  values (uid, 'out', what, msg, planned, session, before,
          case when full_today then 'failed' else 'queued' end,
          case when full_today then 'Not sent: today''s limit of ' || cap || ' texts is used up.' end)
  returning id into made;
  return made;
end $$;

-- Clear out what shouldn't be sent any more. Rows a live run is sending (its lease hasn't ended) are left alone.
create or replace function cadence_text_sweep() returns void
language plpgsql security definer set search_path = public as $$
begin
  -- No longer true: texts were turned off or paused, or the block was started, skipped, moved or deleted.
  delete from text_messages m
  where m.direction = 'out' and (m.status = 'queued' or (m.status = 'sending' and m.next_try_at <= now()))
    and (
      not exists (select 1 from day_settings s where s.user_id = m.user_id and s.phone_e164 is not null
                    and (m.kind in ('test', 'reply', 'ask_reason') or not cadence_texts_paused(s)))
      or (m.kind in ('start', 'nudge') and not exists (
            select 1 from planned_sessions p where p.id = m.planned_id and p.status = 'planned' and p.starts_at <= now()))
      -- Moved to later in Google Calendar just before it ended: it wasn't missed after all.
      or (m.kind = 'callout' and exists (select 1 from planned_sessions p where p.id = m.planned_id and p.status = 'planned'))
    );
  -- Too late, or out of tries.
  update text_messages set status = 'failed',
    error = coalesce(error, case when attempts = 0 then 'The cadence-text function didn''t pick this text up in time.'
                                 else 'The cadence-text function stopped before it finished sending.' end)
  where direction = 'out' and (status = 'queued' or (status = 'sending' and next_try_at <= now()))
    and (send_before <= now() or attempts >= 3);
end $$;

-- The Edge Function's side: claim what's due. A claim lasts 2 minutes, then the text can be tried again.
create or replace function cadence_text_next(n int default 10)
returns table (id uuid, number text, body text, try int)
language plpgsql volatile security definer set search_path = public as $$
begin
  perform cadence_text_sweep();
  return query
    with due as (
      select m.id from text_messages m
      where m.direction = 'out' and m.status in ('queued', 'sending') and m.next_try_at <= now() and m.attempts < 3
      order by m.created_at
      limit greatest(1, least(n, 50))
      for update skip locked
    )
    update text_messages m
    set status = 'sending', attempts = m.attempts + 1, next_try_at = now() + interval '2 minutes'
    from due, day_settings s
    where m.id = due.id and s.user_id = m.user_id
    returning m.id, s.phone_e164, m.body, m.attempts;
end $$;

-- Report one text: accepted by the provider (error null) or not. `permanent` means trying again can't help.
-- `try` is the claim being reported, so a run that outlived its claim can't undo a newer one.
create or replace function cadence_text_done(msg uuid, try int, handle text default null, error text default null, permanent boolean default false)
returns void
language sql volatile security definer set search_path = public as $$
  update text_messages m set
    status = case when $4 is null then 'sent' when $5 or m.attempts >= 3 then 'failed' else 'queued' end,
    provider_handle = coalesce($3, m.provider_handle),
    sent_at = case when $4 is null then now() end,
    error = left($4, 500),
    next_try_at = now() + interval '50 seconds' -- the next tick
  where m.id = $1 and m.status = 'sending' and m.attempts = $2
$$;

-- Settings → "Send test message": to the caller's own saved number, at most once a minute. Returns the text's id.
create or replace function cadence_text_test() returns uuid
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); made uuid;
begin
  if uid is null then raise exception 'Not signed in'; end if;
  perform pg_advisory_xact_lock(hashtext('cadence_text:' || uid));
  if not exists (select 1 from day_settings where user_id = uid and phone_e164 is not null) then
    raise exception 'Save a phone number first.';
  end if;
  if exists (select 1 from text_messages where user_id = uid and kind = 'test' and created_at > now() - interval '1 minute') then
    raise exception 'Wait a minute between test messages.';
  end if;
  made := cadence_text_queue(uid, 'test', 'hey it''s Cadence, texts are working. i''ll hit you up here when it''s time for a block', null, now() + interval '10 minutes');
  if not cadence_text_kick() then
    raise exception 'The sender isn''t connected yet: add cadence_text_url and cadence_text_secret to Vault (see the README).';
  end if;
  return made;
end $$;

-- ---------- replies ----------

-- Save a reply before acting on it. No row: nobody here has that number. `state` is 'new' (act on it), 'done' (Sendblue
-- sent it again, and the first copy was handled) or 'busy' (the first copy is being handled right now). A copy whose
-- handler died is handed out again after a minute.
create or replace function cadence_text_receive(p_number text, p_handle text, p_body text)
returns table (id uuid, user_id uuid, received_at timestamptz, state text)
language plpgsql volatile security definer set search_path = public as $$
#variable_conflict use_column
declare uid uuid; m text_messages;
begin
  select s.user_id into uid from day_settings s where s.phone_e164 = p_number;
  if uid is null or coalesce(p_handle, '') = '' then return; end if;
  insert into text_messages (user_id, direction, kind, body, provider_handle, status, attempts, next_try_at)
  values (uid, 'in', 'command', left(p_body, 1000), p_handle, 'received', 1, now() + interval '1 minute')
  on conflict (provider_handle) do nothing returning * into m;
  if m.id is not null then return query select m.id, uid, m.created_at, 'new'; return; end if;

  select * into m from text_messages t where t.provider_handle = p_handle and t.user_id = uid and t.direction = 'in' for update;
  if m.id is null then return; end if;
  if m.status = 'received' and m.next_try_at <= now() then
    update text_messages t set attempts = t.attempts + 1, next_try_at = now() + interval '1 minute' where t.id = m.id;
    return query select m.id, uid, m.created_at, 'new';
  else
    return query select m.id, uid, m.created_at, case when m.status = 'received' then 'busy' else 'done' end;
  end if;
end $$;

-- Mark a reply handled and queue the answer, together. A null body answers nothing.
create or replace function cadence_text_reply(p_msg uuid, p_body text, p_kind text default 'reply', p_planned uuid default null, p_session uuid default null)
returns void
language plpgsql volatile security definer set search_path = public as $$
declare m text_messages; about uuid := (select id from planned_sessions where id = p_planned); -- null if that block is gone by now
begin
  update text_messages set status = 'processed', planned_id = about, session_id = p_session
  where id = p_msg and direction = 'in' and status = 'received' returning * into m;
  if not found or p_body is null then return; end if;
  perform cadence_text_queue(m.user_id, p_kind, p_body, about, now() + interval '10 minutes', p_session);
  perform cadence_text_kick();
end $$;

-- "Time on Bass: 60 min logged." Skipped if the session ended over an hour ago, e.g. after the job was down.
create or replace function cadence_text_end(p_session uuid) returns void
language sql volatile security definer set search_path = public as $$
  select cadence_text_queue(e.user_id, 'end', cadence_msg_text_end(e.id), null, e.ended_at + interval '1 hour', e.id)
  from sessions e join day_settings s on s.user_id = e.user_id
  where e.id = p_session and e.ended_at > now() - interval '1 hour' and s.phone_e164 is not null and not cadence_texts_paused(s)
$$;

-- ---------- the reminder job ----------

create or replace function cadence_reminder_tick() returns void
language plpgsql security definer set search_path = public as $$
declare n int; newly_missed uuid[]; r record;
begin
  -- 1. Link sessions started another way (e.g. from /), so the nudge doesn't fire.
  --    Each session links to one planned row (the one whose start is nearest), each row to one session.
  with candidates as (
    select distinct on (se.id) p.id as planned_id, se.id as session_id, se.started_at
    from planned_sessions p
    join sessions se on se.user_id = p.user_id
      and se.started_at between p.starts_at - interval '15 minutes' and p.ends_at
    where p.status = 'planned'
      and p.starts_at - interval '15 minutes' <= now()
      and not exists (select 1 from planned_sessions o where o.session_id = se.id)
    order by se.id, abs(extract(epoch from se.started_at - p.starts_at))
  ), pick as (
    select distinct on (planned_id) planned_id, session_id from candidates order by planned_id, started_at
  )
  update planned_sessions p set status = 'started', session_id = pick.session_id
  from pick where p.id = pick.planned_id;

  -- 2. Mark missed. A block from Google Calendar that kept its normal color counts as done instead, with no minutes logged:
  --    a reddish color is how the user says one didn't happen (redo_at, in session-actions.sql). start_sent_at is what the miss count goes by, so it's kept only if a text about this block
  --    really went out, and cleared while texts are paused.
  with missed as (
    update planned_sessions p set
      status = case when p.google_event_id is not null and p.redo_at is null
                      and exists (select 1 from day_settings s where s.user_id = p.user_id and s.block_calendar is not null) then 'caught_up' else 'missed' end,
      start_sent_at = case
        when exists (select 1 from day_settings s where s.user_id = p.user_id and cadence_texts_paused(s)) then null
        when exists (select 1 from text_messages m where m.planned_id = p.id and m.kind in ('start', 'nudge')
                       and m.status = 'sent' and m.created_at >= p.starts_at) then p.start_sent_at
      end
    where p.status = 'planned' and p.ends_at < now()
    returning p.id, p.status
  ) select array_agg(id) filter (where status = 'missed') into newly_missed from missed;

  -- 3. Call out the 2nd, 4th, 6th… miss in a row, once per category, only right after the block ends or gets
  --    its color.
  for r in
    select distinct on (p.user_id, p.category_id) p as block, s as settings, cadence_miss_streak(p.user_id, p.category_id) as misses
    from planned_sessions p join day_settings s on s.user_id = p.user_id
    where (p.id = any(newly_missed) or (p.status = 'missed' and p.redo_at > now() - interval '10 minutes' and p.callout_sent_at is null
        and not exists (select 1 from planned_sessions c where c.user_id = p.user_id and c.category_id = p.category_id and c.callout_sent_at > now() - interval '1 hour')))
      and p.category_id is not null and p.start_sent_at is not null
      and greatest(p.ends_at, p.redo_at) > now() - interval '10 minutes'
      and s.phone_e164 is not null and s.remind_callout and not cadence_texts_paused(s)
    order by p.user_id, p.category_id, p.starts_at desc
  loop
    if r.misses >= 2 and r.misses % 2 = 0 then
      update planned_sessions set callout_sent_at = now() where id = (r.block).id;
      perform cadence_text_queue((r.block).user_id, 'callout', cadence_msg_text_callout(r.block, r.settings, r.misses),
                                 (r.block).id, now() + interval '1 hour');
    end if;
  end loop;

  -- 4. Start and nudge. Each is queued only inside its own window, so a cron outage never sends stale reminders;
  --    the windows don't overlap, so a block gets at most one text per tick.
  --    The *_sent_at stamp is set in the same statement that queues the text.
  with sent as (
    update planned_sessions p set start_sent_at = now()
    from day_settings s
    where s.user_id = p.user_id and s.phone_e164 is not null and s.remind_start and not cadence_texts_paused(s)
      and p.status = 'planned' and p.remind and p.start_sent_at is null
      and now() >= p.starts_at and now() < p.starts_at + interval '10 minutes'
    returning cadence_text_queue(p.user_id, 'start', cadence_msg_text_start(p, s), p.id, least(p.ends_at, p.starts_at + interval '10 minutes'))
  ) select count(*) into n from sent;

  with sent as (
    update planned_sessions p set nudge_sent_at = now()
    from day_settings s
    where s.user_id = p.user_id and s.phone_e164 is not null and s.remind_nudge and not cadence_texts_paused(s)
      and p.status = 'planned' and p.remind and p.nudge_sent_at is null
      and now() >= p.starts_at + interval '10 minutes' and now() < least(p.ends_at, p.starts_at + interval '20 minutes')
    returning cadence_text_queue(p.user_id, 'nudge', cadence_msg_text_nudge(p, s), p.id, least(p.ends_at, p.starts_at + interval '20 minutes'))
  ) select count(*) into n from sent;

  -- 5. Morning, only when the local day has no blocks at all. Up to an hour late.
  with sent as (
    update day_settings s set morning_sent_on = (now() at time zone cadence_tz(s.timezone))::date
    where s.phone_e164 is not null and s.remind_morning and not cadence_texts_paused(s)
      and s.morning_sent_on is distinct from (now() at time zone cadence_tz(s.timezone))::date
      and (now() at time zone cadence_tz(s.timezone)) - ((now() at time zone cadence_tz(s.timezone))::date + s.morning_at)
          between interval '0' and interval '1 hour'
      and not exists (
        select 1 from planned_sessions p
        where p.user_id = s.user_id
          and (p.starts_at at time zone cadence_tz(s.timezone))::date = (now() at time zone cadence_tz(s.timezone))::date)
    returning cadence_text_queue(s.user_id, 'morning', cadence_msg_text_morning(s), null,
                                 ((now() at time zone cadence_tz(s.timezone))::date + s.morning_at) at time zone cadence_tz(s.timezone) + interval '1 hour')
  ) select count(*) into n from sent;

  -- 6. The nightly check-in, once per local day, if a block was planned today or a task is due or past due.
  with sent as (
    update day_settings s set recap_sent_on = (now() at time zone cadence_tz(s.timezone))::date
    where s.phone_e164 is not null and s.remind_recap and not cadence_texts_paused(s)
      and (now() at time zone cadence_tz(s.timezone))::time >= s.recap_at
      and s.recap_sent_on is distinct from (now() at time zone cadence_tz(s.timezone))::date
      and (exists (select 1 from cadence_tasks_due(s)) or exists (
        select 1 from planned_sessions p
        where p.user_id = s.user_id
          and (p.starts_at at time zone cadence_tz(s.timezone))::date = (now() at time zone cadence_tz(s.timezone))::date))
    returning cadence_text_queue(s.user_id, 'recap', cadence_msg_text_recap(s),
      -- What a bare "4pm" or "skip" in reply is about: the last miss it names.
      (select p.id from planned_sessions p
       where p.user_id = s.user_id and p.status = 'missed'
         and (p.starts_at at time zone cadence_tz(s.timezone))::date = (now() at time zone cadence_tz(s.timezone))::date
         and not exists (select 1 from planned_sessions c where c.user_id = p.user_id and c.callout_sent_at is not null
                           and c.category_id is not distinct from p.category_id
                           and (c.starts_at at time zone cadence_tz(s.timezone))::date = (now() at time zone cadence_tz(s.timezone))::date)
       order by p.starts_at desc limit 1),
      now() + interval '1 hour')
  ) select count(*) into n from sent;

  -- 7. Send: what was just queued, and what an earlier run left waiting. The function reads the calendar blocks come from
  --    before it sends, so a block moved a moment ago isn't texted about at its old time.
  perform cadence_text_sweep();
  if exists (select 1 from text_messages where status in ('queued', 'sending') and next_try_at <= now())
    or exists (select 1 from day_settings where block_calendar is not null and block_calendar_next_at <= now()) then
    perform cadence_text_kick();
  end if;
end $$;

-- ---------- the hard-stop job ----------

-- Ends a timed block 90 seconds after its timer ran out, stamped at the moment it did. The delay lets an open window
-- end it first and play its chime. A session started in the app then waits for its note, as always. One started from
-- a reminder or by Claude goes straight on to its next timed block, or closes after the last and texts the total; the
-- loop catches up on several blocks if the job was down.
create or replace function cadence_session_tick() returns void
language plpgsql security definer set search_path = public as $$
declare s sessions; b session_blocks; zero timestamptz; next_id uuid;
begin
  for s in select * from sessions where ended_at is null for update skip locked loop
    loop
      -- The current block is the last one started, as in lib/store.tsx.
      select * into b from session_blocks where session_id = s.id and started_at is not null
      order by position desc limit 1 for update;
      exit when not found;

      if b.ended_at is not null then
        -- An open window ended it and is waiting for a note. After 10 minutes, nobody's there.
        if s.source <> 'app' and b.ended_at <= now() - interval '10 minutes' then
          update sessions set ended_at = b.ended_at where id = s.id;
          perform cadence_text_end(s.id);
        end if;
        exit;
      end if;

      exit when b.resumed_at is null; -- paused
      zero := b.resumed_at + greatest(0, b.planned_minutes * 60 - b.spent_seconds) * interval '1 second';
      exit when now() < zero + interval '90 seconds';
      update session_blocks set spent_seconds = greatest(spent_seconds, planned_minutes * 60), resumed_at = null, ended_at = zero where id = b.id;
      exit when s.source = 'app';

      select id into next_id from session_blocks where session_id = s.id and position > b.position order by position limit 1;
      if not found then
        update sessions set ended_at = zero where id = s.id;
        perform cadence_text_end(s.id);
        exit;
      end if;
      update session_blocks set started_at = zero, resumed_at = zero where id = next_id;
    end loop;
  end loop;
  if exists (select 1 from text_messages where kind = 'end' and status = 'queued' and attempts = 0) then
    perform cadence_text_kick();
  end if;
end $$;

-- ---------- the Discord reminders this replaces ----------

drop function if exists cadence_send_test();
drop function if exists cadence_msg_before(planned_sessions, day_settings);
drop function if exists cadence_msg_start(planned_sessions, day_settings);
drop function if exists cadence_msg_nudge(planned_sessions, day_settings);
drop function if exists cadence_msg_recap(day_settings);
drop function if exists cadence_post(text, text, text);
drop function if exists cadence_md(text);
drop function if exists cadence_link(day_settings, text); -- texts had links before they took replies

-- ---------- who can call what ----------

-- Only the cron jobs and the Edge Function (service_role) run these; app users get the test message alone.
revoke execute on function cadence_reminder_tick() from public, anon, authenticated;
revoke execute on function cadence_session_tick() from public, anon, authenticated;
revoke execute on function cadence_text_kick() from public, anon, authenticated;
revoke execute on function cadence_text_queue(uuid, text, text, uuid, timestamptz, uuid) from public, anon, authenticated;
revoke execute on function cadence_text_sweep() from public, anon, authenticated;
revoke execute on function cadence_text_next(int) from public, anon, authenticated;
revoke execute on function cadence_text_done(uuid, int, text, text, boolean) from public, anon, authenticated;
revoke execute on function cadence_miss_streak(uuid, uuid) from public, anon, authenticated;
revoke execute on function cadence_text_receive(text, text, text) from public, anon, authenticated;
revoke execute on function cadence_text_reply(uuid, text, text, uuid, uuid) from public, anon, authenticated;
revoke execute on function cadence_text_end(uuid) from public, anon, authenticated;
revoke execute on function cadence_minutes_logged(uuid) from public, anon, authenticated;
revoke execute on function cadence_session_name(uuid) from public, anon, authenticated;
revoke execute on function cadence_msg_text_end(uuid) from public, anon, authenticated;
revoke execute on function cadence_block_name(planned_sessions) from public, anon, authenticated;
revoke execute on function cadence_texts_paused(day_settings) from public, anon, authenticated;
revoke execute on function cadence_msg_text_start(planned_sessions, day_settings) from public, anon, authenticated;
revoke execute on function cadence_msg_text_nudge(planned_sessions, day_settings) from public, anon, authenticated;
revoke execute on function cadence_msg_text_callout(planned_sessions, day_settings, int) from public, anon, authenticated;
revoke execute on function cadence_msg_text_morning(day_settings) from public, anon, authenticated;
revoke execute on function cadence_msg_text_recap(day_settings) from public, anon, authenticated;
revoke execute on function cadence_tasks_due(day_settings) from public, anon, authenticated;
grant execute on function cadence_text_next(int) to service_role;
grant execute on function cadence_text_done(uuid, int, text, text, boolean) to service_role;
grant execute on function cadence_text_receive(text, text, text) to service_role;
grant execute on function cadence_text_reply(uuid, text, text, uuid, uuid) to service_role;
grant execute on function cadence_text_end(uuid) to service_role;
revoke execute on function cadence_text_test() from public, anon;
grant execute on function cadence_text_test() to authenticated;

-- Every minute. Scheduling under the same name replaces the job, so re-running is fine (and takes over from Discord's).
select cron.schedule('cadence-reminders', '* * * * *', $$select public.cadence_reminder_tick()$$);
select cron.schedule('cadence-sessions', '* * * * *', $$select public.cadence_session_tick()$$);
