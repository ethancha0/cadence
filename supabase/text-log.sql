-- Cadence · Text log. Run in the Supabase SQL editor after sheet-sync.sql and text-reminders.sql. Safe to re-run.
--
-- Copies every text, both ways, to a Texts tab in the Google Sheet from sheet-sync.sql, one row each, to look for patterns:
-- which reminders get an answer, how fast, and what the answers say. Off until it's turned on in Settings → Google Sheet;
-- the first run then copies all the texts so far.
--
--   cadence_text_log_next(who, n)            texts not in the Sheet yet, oldest first
--   cadence_text_log_done(who, uid, ids, …)  they are now, or why not
--
-- The sheet-sync Edge Function writes them, under the same lease as the Tasks tab.

alter table day_settings
  add column if not exists log_texts boolean not null default false,
  add column if not exists log_texts_next_at timestamptz not null default '-infinity', -- backoff after a failed write
  add column if not exists log_texts_error text;
alter table text_messages add column if not exists logged_at timestamptz;
create index if not exists text_messages_unlogged on text_messages (user_id, created_at) where logged_at is null;

-- Ready to copy: sent, failed or answered, and not a test. Nothing in the last minute, so a reply's block is known.
create or replace function cadence_text_log_ready(m text_messages) returns boolean
language sql stable set search_path = public as $$
  select m.logged_at is null and m.kind <> 'test' and m.created_at < now() - interval '1 minute'
    and (m.status in ('sent', 'failed', 'processed') or m.created_at < now() - interval '1 hour')
$$;

-- `about` is the text a reply answers: the last reminder, check-in or question in the 12 hours before it. `minutes` is how
-- long that took, for the first reply to it only.
create or replace function cadence_text_log_next(who uuid, n int default 200)
returns table (id uuid, user_id uuid, sheet_id text, at timestamp, direction text, kind text, category text, body text, status text, about text, minutes int)
language plpgsql volatile security definer set search_path = public as $$
#variable_conflict use_column
declare uid uuid;
begin
  update sheet_sync_lease set until = now() + interval '2 minutes' where id = 1 and holder = who;
  if not found then return; end if;
  -- One person's at a time, since they go to one Sheet.
  select s.user_id into uid from day_settings s
  where s.log_texts and s.sheet_id is not null and s.log_texts_next_at <= now()
    and exists (select 1 from text_messages m where m.user_id = s.user_id and cadence_text_log_ready(m))
  limit 1;
  return query
    select m.id, m.user_id, s.sheet_id, coalesce(m.sent_at, m.created_at) at time zone cadence_tz(s.timezone), m.direction, m.kind,
      (select c.name from categories c where c.id = coalesce(
        (select p.category_id from planned_sessions p where p.id = m.planned_id),
        (select b.category_id from session_blocks b where b.session_id = m.session_id order by b.position limit 1))),
      m.body, m.status, a.kind,
      case when a.kind is not null and not exists (
        select 1 from text_messages o where o.user_id = uid and o.direction = 'in' and o.created_at > a.sent_at and o.created_at < m.created_at
      ) then round(extract(epoch from m.created_at - a.sent_at) / 60)::int end
    from text_messages m join day_settings s on s.user_id = m.user_id
    left join lateral (
      select o.kind, o.sent_at from text_messages o
      where m.direction = 'in' and o.user_id = uid and o.direction = 'out' and o.status = 'sent' and o.kind not in ('reply', 'test')
        and o.sent_at < m.created_at and o.sent_at > m.created_at - interval '12 hours'
      order by o.sent_at desc limit 1
    ) a on true
    where m.user_id = uid and cadence_text_log_ready(m)
    order by m.created_at
    limit greatest(1, least(n, 500));
end $$;

create or replace function cadence_text_log_done(who uuid, uid uuid, ids uuid[], error text default null) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if not exists (select 1 from sheet_sync_lease where id = 1 and holder = who) then return; end if;
  if error is null then update text_messages m set logged_at = now() where m.user_id = uid and m.id = any(ids); end if;
  update day_settings s set log_texts_error = left($4, 500), log_texts_next_at = case when $4 is null then '-infinity' else now() + interval '30 minutes' end
  where s.user_id = uid;
end $$;

create or replace function cadence_text_log_tick() returns void
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from day_settings s join text_messages m on m.user_id = s.user_id
             where s.log_texts and s.sheet_id is not null and s.log_texts_next_at <= now() and cadence_text_log_ready(m)) then
    perform cadence_sheet_kick();
  end if;
end $$;

revoke execute on function cadence_text_log_ready(text_messages) from public, anon, authenticated;
revoke execute on function cadence_text_log_next(uuid, int) from public, anon, authenticated;
revoke execute on function cadence_text_log_done(uuid, uuid, uuid[], text) from public, anon, authenticated;
revoke execute on function cadence_text_log_tick() from public, anon, authenticated;
grant execute on function cadence_text_log_next(uuid, int) to service_role;
grant execute on function cadence_text_log_done(uuid, uuid, uuid[], text) to service_role;

-- Every 5 minutes. Scheduling under the same name replaces the job, so re-running is fine.
select cron.schedule('cadence-text-log', '*/5 * * * *', $$select public.cadence_text_log_tick()$$);
