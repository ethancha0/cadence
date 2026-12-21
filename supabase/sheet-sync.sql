-- Cadence · Google Sheet sync. Run in the Supabase SQL editor after schema.sql and week.sql. Safe to re-run.
--
-- When a session block ends, a task is marked done, or a planned session is skipped, Cadence updates one row
-- per goal per day on the Tasks tab of your accountability Sheet. The heatmap counts rows (streaks and
-- "this week" use COUNTIFS), so a day with three LeetCode blocks is still one LeetCode row: its minutes add up
-- and its status moves from Minimum to Full once the day reaches the category's threshold.
--
--   categories.sheet_goal          the Goal this category logs to; must match a name in Goals!A2:A10. null = not synced
--   categories.sheet_full_minutes  minutes in a day that make the row Full; 0 = any logged day (a done task) is Full;
--                                  null = Cadence only writes Minimum
--   day_settings.sheet_id          the spreadsheet id; null = sync off
--   sheet_sync                     one row per (user, goal, day) to write; the queue and the ledger in one
--
-- The flow: triggers mark a (goal, day) dirty and ping the sheet-sync Edge Function through pg_net. The function
-- takes a lease (one writer at a time, so two events can't pick the same empty Sheet row), reads each day's
-- summary from cadence_sheet_day(), writes it, and reports back. A cron job retries anything left dirty.
-- See "Sync to your Google Sheet" in the README for the Edge Function, the service account and the Vault secrets.

create extension if not exists pg_cron;
create extension if not exists pg_net;

alter table categories add column if not exists sheet_goal text check (sheet_goal is null or length(sheet_goal) between 1 and 100);
alter table categories add column if not exists sheet_full_minutes int check (sheet_full_minutes between 0 and 1440);
-- How a done task in a synced category is logged: true = Full (finished it), false = Minimum (did part), null = not asked.
alter table tasks add column if not exists done_full boolean;
alter table day_settings add column if not exists sheet_id text check (sheet_id ~ '^[A-Za-z0-9_-]{20,100}$');

create table if not exists sheet_sync (
  user_id      uuid not null references auth.users on delete cascade,
  goal         text not null,
  day          date not null,                       -- the user's local date
  dirty_at     timestamptz,                         -- null = the Sheet has the latest; also the version a worker reports back
  next_try_at  timestamptz not null default now(),  -- backoff after a failed write
  attempts     int not null default 0,
  synced_at    timestamptz,
  sheet_row    int,                                 -- where it was last written (a hint; the row's note is the real key)
  last_status  text,                                -- what the row says now: Full, Minimum, Skipped
  last_error   text,
  primary key (user_id, goal, day)
);
create index if not exists sheet_sync_dirty on sheet_sync (next_try_at) where dirty_at is not null;

-- Owners can read their sync state (Settings shows it); only the triggers and the Edge Function write it.
alter table sheet_sync enable row level security;
do $$
begin
  if not exists (select 1 from pg_policies where tablename = 'sheet_sync' and policyname = 'owner read') then
    create policy "owner read" on sheet_sync for select using (user_id = auth.uid());
  end if;
end $$;

-- One writer at a time.
create table if not exists sheet_sync_lease (
  id      int primary key default 1 check (id = 1),
  holder  uuid,
  until   timestamptz not null default '-infinity'
);
insert into sheet_sync_lease (id) values (1) on conflict do nothing;
alter table sheet_sync_lease enable row level security; -- no policies: nobody but the owner role touches it

-- ---------- helpers ----------

-- A timezone Postgres knows, else UTC.
create or replace function cadence_sheet_tz(tz text) returns text
language sql stable set search_path = public as $$
  select coalesce((select name from pg_timezone_names where name = tz limit 1), 'UTC')
$$;

-- Ping the Edge Function, if its URL and secret are in Vault. pg_net sends after the transaction commits.
create or replace function cadence_sheet_kick() returns void
language plpgsql security definer set search_path = public as $$
declare url text; secret text;
begin
  if to_regclass('vault.decrypted_secrets') is null then return; end if;
  execute $q$select (select decrypted_secret from vault.decrypted_secrets where name = 'cadence_sheet_sync_url' limit 1),
                    (select decrypted_secret from vault.decrypted_secrets where name = 'cadence_sheet_sync_secret' limit 1)$q$
    into url, secret;
  if url is null or secret is null then return; end if;
  perform net.http_post(
    url := url,
    body := '{}'::jsonb,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cadence-secret', secret),
    timeout_milliseconds := 60000
  );
end $$;

-- Mark the (goal, day) that `at` falls on dirty for this category, if the category is mapped and sync is on.
create or replace function cadence_sheet_mark(uid uuid, category uuid, at timestamptz) returns void
language plpgsql security definer set search_path = public as $$
declare g text; d date;
begin
  if uid is null or category is null or at is null then return; end if;
  select c.sheet_goal, (at at time zone cadence_sheet_tz(s.timezone))::date into g, d
  from categories c join day_settings s on s.user_id = c.user_id
  where c.id = category and c.user_id = uid and c.sheet_goal is not null and s.sheet_id is not null;
  if g is null then return; end if;
  insert into sheet_sync as q (user_id, goal, day, dirty_at)
  values (uid, g, d, now())
  on conflict (user_id, goal, day) do update set dirty_at = now(), next_try_at = now(), attempts = 0;
  perform cadence_sheet_kick();
end $$;

-- A planned session's category: the Week block's, else (an older Day-rail row) its first planned task's.
create or replace function cadence_sheet_planned_category(p planned_sessions) returns uuid
language sql stable set search_path = public as $$
  select coalesce(p.category_id, case when p.plan->0->>'category_id' ~* '^[0-9a-f-]{36}$' then (p.plan->0->>'category_id')::uuid end)
$$;

-- ---------- triggers ----------

-- A block counts once it has ended. finishBlock adds overtime to spent_seconds afterwards, so changes re-sync the row.
create or replace function cadence_sheet_on_block() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'UPDATE' and old.ended_at is not null and (old.category_id <> new.category_id or new.ended_at is null) then
    perform cadence_sheet_mark(old.user_id, old.category_id, coalesce(old.started_at, old.ended_at));
  end if;
  if new.ended_at is not null and (tg_op = 'INSERT' or old.ended_at is null
      or old.spent_seconds is distinct from new.spent_seconds or old.category_id <> new.category_id or old.task_title <> new.task_title) then
    perform cadence_sheet_mark(new.user_id, new.category_id, coalesce(new.started_at, new.ended_at));
  end if;
  return null;
end $$;

-- Done, un-done (the day it was done on is recomputed), or moved to another category while done.
create or replace function cadence_sheet_on_task() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'UPDATE' and old.done_at is not null
     and (new.done_at is distinct from old.done_at or new.category_id <> old.category_id) then
    perform cadence_sheet_mark(old.user_id, old.category_id, old.done_at);
  end if;
  if new.done_at is not null and (tg_op = 'INSERT' or old.done_at is distinct from new.done_at
      or old.category_id <> new.category_id or old.title <> new.title or old.done_full is distinct from new.done_full) then
    perform cadence_sheet_mark(new.user_id, new.category_id, new.done_at);
  end if;
  return null;
end $$;

-- Skipped from /session/skip (or un-skipped, or its reason edited).
create or replace function cadence_sheet_on_planned() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if (old.status = 'skipped') <> (new.status = 'skipped')
     or (new.status = 'skipped' and new.skip_reason is distinct from old.skip_reason) then
    perform cadence_sheet_mark(new.user_id, cadence_sheet_planned_category(new), new.starts_at);
  end if;
  return null;
end $$;

drop trigger if exists cadence_sheet_sync on session_blocks;
create trigger cadence_sheet_sync after insert or update on session_blocks
  for each row execute function cadence_sheet_on_block();
drop trigger if exists cadence_sheet_sync on tasks;
create trigger cadence_sheet_sync after insert or update on tasks
  for each row execute function cadence_sheet_on_task();
drop trigger if exists cadence_sheet_sync on planned_sessions;
create trigger cadence_sheet_sync after update on planned_sessions
  for each row execute function cadence_sheet_on_planned();

-- ---------- what a day's row says ----------

-- {"goal", "day": "2026-12-21", "status": "Full"|"Minimum"|"Skipped"|null, "minutes", "task", "time_block", "reason"}
-- status null = nothing to log (e.g. a 1-minute block, or a task that was un-done).
create or replace function cadence_sheet_day(uid uuid, g text, d date) returns jsonb
language sql stable security definer set search_path = public as $$
  with tz as (
    select cadence_sheet_tz((select timezone from day_settings where user_id = uid)) as z
  ), cats as (
    select id, sheet_full_minutes from categories where user_id = uid and sheet_goal = g
  ), blocks as (
    select b.task_title, b.spent_seconds, coalesce(b.started_at, b.ended_at) as started_at, b.ended_at
    from session_blocks b, tz
    where b.user_id = uid and b.category_id in (select id from cats) and b.ended_at is not null
      and (coalesce(b.started_at, b.ended_at) at time zone tz.z)::date = d
  ), done as (
    select t.title, t.done_at, t.done_full from tasks t, tz
    where t.user_id = uid and t.category_id in (select id from cats) and t.done_at is not null
      and (t.done_at at time zone tz.z)::date = d
  ), skips as (
    select p.starts_at, p.ends_at, p.skip_reason from planned_sessions p, tz
    where p.user_id = uid and p.status = 'skipped' and cadence_sheet_planned_category(p) in (select id from cats)
      and (p.starts_at at time zone tz.z)::date = d
  ), titles as (
    select title, bool_or(is_done) as is_done, min(at) as at from (
      select task_title as title, false as is_done, started_at as at from blocks where task_title <> ''
      union all select title, true, done_at from done
    ) x group by title
  ), totals as (
    select
      coalesce(round((select sum(spent_seconds) from blocks) / 60.0)::int, 0) as minutes,
      exists (select 1 from done) as any_done,
      exists (select 1 from done where done_full) as any_full,
      exists (select 1 from skips) as any_skip,
      (select min(sheet_full_minutes) from cats) as full_at
  ), span as (
    -- "1:30–2:15 PM", or "11:30 AM–12:15 PM" across noon: the blocks' span, else the skipped window's.
    select s, e from (
      select (select min(started_at) from blocks) as s, (select max(ended_at) from blocks) as e
    ) b where s is not null
    union all
    select min(starts_at), max(ends_at) from skips where not exists (select 1 from blocks) having count(*) > 0
  ), status as (
    select case
      when any_full then 'Full' -- a task ticked as finished
      when (minutes >= 2 or any_done) and full_at is not null and minutes >= full_at then 'Full'
      when minutes >= 2 or any_done then 'Minimum'
      when any_skip then 'Skipped'
    end as st from totals
  )
  select jsonb_build_object(
    'goal', g,
    'day', to_char(d, 'YYYY-MM-DD'),
    'status', (select st from status),
    'minutes', (select minutes from totals),
    'task', left(coalesce((select string_agg(title || case when is_done then ' (done)' else '' end, '; ' order by at) from titles), ''), 300),
    'time_block', coalesce((
      select case
        when to_char(s at time zone tz.z, 'AM') = to_char(e at time zone tz.z, 'AM')
          then to_char(s at time zone tz.z, 'FMHH12:MI') || '–' || to_char(e at time zone tz.z, 'FMHH12:MI AM')
        else to_char(s at time zone tz.z, 'FMHH12:MI AM') || '–' || to_char(e at time zone tz.z, 'FMHH12:MI AM')
      end
      from span, tz limit 1), ''),
    'reason', case when (select st from status) = 'Skipped'
      then left((select string_agg(distinct nullif(trim(skip_reason), ''), '; ') from skips), 300) end
  )
$$;

-- ---------- the Edge Function's side ----------

-- Take the lease. Returns a holder id, or null while another run holds it.
create or replace function cadence_sheet_begin() returns uuid
language sql volatile security definer set search_path = public as $$
  update sheet_sync_lease set holder = gen_random_uuid(), until = now() + interval '2 minutes'
  where id = 1 and (holder is null or until < now())
  returning holder
$$;

-- The next dirty days to write (and extend the lease). Empty when done, or when `who` no longer holds the lease.
create or replace function cadence_sheet_next(who uuid, n int default 10)
returns table (user_id uuid, goal text, day date, version timestamptz, sheet_id text, sheet_row int, summary jsonb)
language plpgsql volatile security definer set search_path = public as $$
begin
  update sheet_sync_lease set until = now() + interval '2 minutes' where id = 1 and holder = who;
  if not found then return; end if;
  return query
    select q.user_id, q.goal, q.day, q.dirty_at, s.sheet_id, q.sheet_row, cadence_sheet_day(q.user_id, q.goal, q.day)
    from sheet_sync q join day_settings s on s.user_id = q.user_id
    where q.dirty_at is not null and q.next_try_at <= now() and q.attempts < 10 and s.sheet_id is not null
    order by q.dirty_at
    limit greatest(1, least(n, 50));
end $$;

-- Report one day: written (row set) or failed (error set). A day marked dirty again while it was being
-- written (dirty_at moved past `version`) stays dirty, so the newer state is written next.
create or replace function cadence_sheet_done(who uuid, uid uuid, g text, d date, version timestamptz,
                                              written_row int default null, status text default null, error text default null)
returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if not exists (select 1 from sheet_sync_lease where id = 1 and holder = who) then return; end if;
  if error is null then
    update sheet_sync set
      dirty_at = case when dirty_at = version then null else dirty_at end,
      synced_at = now(), sheet_row = coalesce(written_row, sheet_row), last_status = coalesce(status, last_status),
      last_error = null, attempts = 0, next_try_at = now()
    where user_id = uid and goal = g and day = d;
  else
    update sheet_sync set
      attempts = attempts + 1, last_error = left(error, 500),
      next_try_at = now() + least(power(2, attempts + 1), 120) * interval '1 minute'
    where user_id = uid and goal = g and day = d;
  end if;
end $$;

create or replace function cadence_sheet_end(who uuid) returns void
language sql volatile security definer set search_path = public as $$
  update sheet_sync_lease set holder = null, until = '-infinity' where id = 1 and holder = who
$$;

-- Cron: retry what's still dirty (a failed write, or a ping that never arrived).
create or replace function cadence_sheet_retry() returns void
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from sheet_sync where dirty_at is not null and next_try_at <= now() and attempts < 10) then
    perform cadence_sheet_kick();
  end if;
end $$;

-- Settings → "Sync the last 7 days": queue every day with activity in a mapped category, for the caller only.
create or replace function cadence_sheet_backfill(days int default 7) returns int
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); n int;
begin
  if uid is null then raise exception 'Not signed in'; end if;
  if not exists (select 1 from day_settings where user_id = uid and sheet_id is not null) then
    raise exception 'Save the Sheet first.';
  end if;
  with tz as (select cadence_sheet_tz(timezone) as z from day_settings where user_id = uid),
  since as (select (now() at time zone tz.z)::date - greatest(0, least(days, 60)) + 1 as d from tz),
  hits as (
    select c.sheet_goal as goal, (coalesce(b.started_at, b.ended_at) at time zone tz.z)::date as day
    from session_blocks b join categories c on c.id = b.category_id, tz
    where b.user_id = uid and b.ended_at is not null and c.sheet_goal is not null
    union
    select c.sheet_goal, (t.done_at at time zone tz.z)::date
    from tasks t join categories c on c.id = t.category_id, tz
    where t.user_id = uid and t.done_at is not null and c.sheet_goal is not null
    union
    select c.sheet_goal, (p.starts_at at time zone tz.z)::date
    from planned_sessions p join categories c on c.id = cadence_sheet_planned_category(p), tz
    where p.user_id = uid and p.status = 'skipped' and c.sheet_goal is not null
  ), ins as (
    insert into sheet_sync (user_id, goal, day, dirty_at)
    select uid, goal, day, now() from hits, since where day >= since.d
    on conflict (user_id, goal, day) do update set dirty_at = now(), next_try_at = now(), attempts = 0
    returning 1
  )
  select count(*) into n from ins;
  if n > 0 then perform cadence_sheet_kick(); end if;
  return n;
end $$;

-- Only the Edge Function (service_role) and the cron job run these; app users get backfill alone.
revoke execute on function cadence_sheet_kick() from public, anon, authenticated;
revoke execute on function cadence_sheet_mark(uuid, uuid, timestamptz) from public, anon, authenticated;
revoke execute on function cadence_sheet_day(uuid, text, date) from public, anon, authenticated;
revoke execute on function cadence_sheet_begin() from public, anon, authenticated;
revoke execute on function cadence_sheet_next(uuid, int) from public, anon, authenticated;
revoke execute on function cadence_sheet_done(uuid, uuid, text, date, timestamptz, int, text, text) from public, anon, authenticated;
revoke execute on function cadence_sheet_end(uuid) from public, anon, authenticated;
revoke execute on function cadence_sheet_retry() from public, anon, authenticated;
revoke execute on function cadence_sheet_on_block() from public, anon, authenticated;
revoke execute on function cadence_sheet_on_task() from public, anon, authenticated;
revoke execute on function cadence_sheet_on_planned() from public, anon, authenticated;
grant execute on function cadence_sheet_begin() to service_role;
grant execute on function cadence_sheet_next(uuid, int) to service_role;
grant execute on function cadence_sheet_done(uuid, uuid, text, date, timestamptz, int, text, text) to service_role;
grant execute on function cadence_sheet_end(uuid) to service_role;
revoke execute on function cadence_sheet_backfill(int) from public, anon;
grant execute on function cadence_sheet_backfill(int) to authenticated;

-- Every 5 minutes. Scheduling under the same name replaces the job, so re-running is fine.
select cron.schedule('cadence-sheet-sync', '*/5 * * * *', $$select public.cadence_sheet_retry()$$);
