-- Cadence · Session actions. Run in the Supabase SQL editor after text-reminders.sql. Safe to re-run.
--
-- Move, start, skip and finish a session from outside the app. The Claude connector and text replies both call these,
-- so they follow one set of rules, each in a single transaction. The app keeps its own code (lib/store.tsx) and
-- matches these rules.
--
--   cadence_move_session(p_id, p_starts, p_ends)      the moved block, or a new one if the old one was missed or skipped
--   cadence_start_session(p_id, p_blocks, p_source)   the session and when its timer ends
--   cadence_skip_session(p_id, p_reason)              the skipped block
--   cadence_finish_session(p_session, p_minutes)      the minutes logged
--
-- Those act for the signed-in user. Each wraps a version ending in _as that takes a user id, which only the service
-- role can call (for texting). The service role bypasses row-level security, so every _as function filters by that id.
--
-- A refusal is an exception whose message can be shown to the user as it is.

alter table sessions add column if not exists source text not null default 'app'
  check (source in ('app', 'claude', 'text'));
-- Also in google.sql: a moved block takes its Google Calendar event along.
alter table planned_sessions add column if not exists google_event_id text;

-- ---------- helpers ----------

-- What callers get back about a block.
create or replace function cadence_block_json(p planned_sessions) returns jsonb
language sql stable set search_path = public as $$
  select jsonb_build_object(
    'id', p.id, 'category_id', p.category_id, 'label', p.label, 'status', p.status, 'skip_reason', p.skip_reason,
    'starts_at', p.starts_at, 'ends_at', p.ends_at, 'google_event_id', p.google_event_id,
    'category', (select c.name from categories c where c.id = p.category_id)
  )
$$;

-- The user's local date for an instant.
create or replace function cadence_local_day(uid uuid, at timestamptz) returns date
language sql stable set search_path = public as $$
  select (at at time zone cadence_tz((select timezone from day_settings where user_id = uid)))::date
$$;

-- One of the user's blocks, locked, or an error. Someone else's block looks the same as one that doesn't exist.
create or replace function cadence_own_block(uid uuid, p_id uuid) returns planned_sessions
language plpgsql set search_path = public as $$
declare p planned_sessions;
begin
  select * into p from planned_sessions where id = p_id and user_id = uid for update;
  if not found then raise exception 'There is no planned session with that id.'; end if;
  return p;
end $$;

-- Start and finish take this first, so two quick replies can't both see "nothing running".
create or replace function cadence_session_lock(uid uuid) returns void
language sql volatile set search_path = public as $$
  select pg_advisory_xact_lock(hashtext('cadence_session:' || uid))
$$;

-- The user's open session. One without blocks is a half-saved start, which the app ignores too.
create or replace function cadence_open_session(uid uuid) returns sessions
language sql stable set search_path = public as $$
  select s.* from sessions s
  where s.user_id = uid and s.ended_at is null and exists (select 1 from session_blocks b where b.session_id = s.id)
  order by s.started_at desc limit 1
$$;

-- When a running block's timer reaches zero.
create or replace function cadence_block_zero(b session_blocks) returns timestamptz
language sql immutable set search_path = public as $$
  select b.resumed_at + greatest(0, b.planned_minutes * 60 - b.spent_seconds) * interval '1 second'
$$;

-- ---------- move ----------

create or replace function cadence_move_session_as(uid uuid, p_id uuid, p_starts timestamptz, p_ends timestamptz default null)
returns jsonb
language plpgsql set search_path = public as $$
declare p planned_sessions; moved planned_sessions; new_end timestamptz; is_new boolean := false; clashes jsonb;
begin
  p := cadence_own_block(uid, p_id);
  if p.status in ('started', 'caught_up') then
    raise exception 'That session has already started, so it can''t be moved.';
  end if;
  if p_starts is null then raise exception 'Give a new start time.'; end if;
  new_end := coalesce(p_ends, p_starts + (p.ends_at - p.starts_at));
  if p_starts < date_trunc('minute', now()) then raise exception 'That start time is in the past.'; end if;
  if new_end - p_starts < interval '15 minutes' then raise exception 'A session needs at least 15 minutes.'; end if;
  if new_end - p_starts > interval '8 hours' then raise exception 'A session can be at most 8 hours.'; end if;

  if p.status = 'planned' and p.ends_at > now() then
    -- The cadence_planned_moved trigger clears its reminders, so they go out again at the new time.
    update planned_sessions set starts_at = p_starts, ends_at = new_end where id = p.id returning * into moved;
  else
    -- Missed or skipped (or over, and about to be marked missed): that stays on record, and a new block is planned.
    -- Asked twice, e.g. by a retry, it finds the block it made the first time.
    select * into moved from planned_sessions
    where user_id = uid and status = 'planned' and starts_at = p_starts and ends_at = new_end
      and category_id is not distinct from p.category_id and id <> p.id
    limit 1;
    if not found then
      is_new := true;
      insert into planned_sessions (user_id, category_id, starts_at, ends_at, label, remind, google_event_id, plan)
      values (uid, p.category_id, p_starts, new_end, p.label, p.remind, p.google_event_id,
        -- The same tasks, split afresh when it starts.
        coalesce((select jsonb_agg(i || '{"minutes": 0, "suggested": 0}') from jsonb_array_elements(p.plan) i), '[]'))
      returning * into moved;
      update planned_sessions set google_event_id = null where id = p.id and google_event_id is not null;
    end if;
  end if;

  select coalesce(jsonb_agg(cadence_block_json(o) order by o.starts_at), '[]') into clashes
  from planned_sessions o
  where o.user_id = uid and o.id <> moved.id and o.status not in ('skipped', 'missed')
    and o.starts_at < moved.ends_at and o.ends_at > moved.starts_at;
  return jsonb_build_object('block', cadence_block_json(moved), 'new_block', is_new, 'overlaps', clashes);
end $$;

-- ---------- start ----------

-- p_blocks: [{ task_id, category_id, task_title, minutes, suggested }] in order. Empty means one timed block with no
-- task, named after the label or category, for all the time left.
create or replace function cadence_start_session_as(uid uuid, p_id uuid, p_blocks jsonb, p_source text)
returns jsonb
language plpgsql set search_path = public as $$
declare p planned_sessions; s sessions; b session_blocks; room int; items jsonb; total int; last_position int;
begin
  perform cadence_session_lock(uid);
  p := cadence_own_block(uid, p_id);
  if p.status in ('started', 'caught_up') then raise exception 'That session has already started.'; end if;
  if p.status = 'skipped' then raise exception 'That session was skipped. Move it to a new time first.'; end if;
  if p.status = 'missed' or p.ends_at <= now() then raise exception 'That session''s time is over. Move it to a new time first.'; end if;

  -- Whole minutes before the planned end, which never moves. Not started yet: its full length, as in the app.
  room := floor(extract(epoch from p.ends_at - greatest(now(), p.starts_at)) / 60);
  if room < 15 then raise exception 'Less than 15 minutes are left in that session. Move it to a new time instead.'; end if;

  s := cadence_open_session(uid);
  -- Session first, then its blocks: the order cadence_session_tick() locks in. It may have closed it meanwhile.
  select * into s from sessions where id = s.id for update;
  if s.id is not null and s.ended_at is null then
    select * into b from session_blocks where session_id = s.id and started_at is not null order by position desc limit 1;
    select max(position) into last_position from session_blocks where session_id = s.id;
    -- A reminder or Claude session past its last block is over; the hard-stop job just hasn't closed it yet.
    if s.source <> 'app' and b.position = last_position and coalesce(b.ended_at, cadence_block_zero(b)) <= now() then
      update session_blocks set spent_seconds = greatest(spent_seconds, planned_minutes * 60), resumed_at = null, ended_at = cadence_block_zero(b)
      where id = b.id and ended_at is null;
      update sessions set ended_at = coalesce(b.ended_at, cadence_block_zero(b)) where id = s.id;
    elsif b.ended_at is not null then
      raise exception 'Another session is waiting for its note. Finish it first.';
    else
      raise exception 'Another session is running. Finish it first.';
    end if;
  end if;

  if jsonb_typeof(coalesce(p_blocks, '[]')) <> 'array' then raise exception 'p_blocks must be a list.'; end if;
  if jsonb_array_length(coalesce(p_blocks, '[]')) = 0 then
    if p.category_id is null then raise exception 'That session has no category or tasks to start.'; end if;
    items := jsonb_build_array(jsonb_build_object('task_id', null, 'category_id', p.category_id, 'minutes', room / 5 * 5, 'suggested', room / 5 * 5,
      'task_title', coalesce(nullif(p.label, ''), (select name from categories where id = p.category_id and user_id = uid))));
  else
    -- Titles and categories come from the user's own rows, whatever the caller sent. A row that isn't theirs drops out.
    select jsonb_agg(jsonb_build_object('task_id', t.id, 'category_id', c.id, 'task_title', coalesce(t.title, i->>'task_title', c.name),
      'minutes', (i->>'minutes')::int, 'suggested', coalesce((i->>'suggested')::int, (i->>'minutes')::int)) order by n)
    into items
    from jsonb_array_elements(p_blocks) with ordinality as x(i, n)
    left join tasks t on t.id = (i->>'task_id')::uuid and t.user_id = uid
    join categories c on c.id = coalesce(t.category_id, (i->>'category_id')::uuid) and c.user_id = uid
    where i->>'task_id' is null or t.id is not null;
    if coalesce(jsonb_array_length(items), 0) <> jsonb_array_length(p_blocks) then
      raise exception 'One of those tasks or categories doesn''t exist.';
    end if;
  end if;
  if exists (select 1 from jsonb_array_elements(items) i where coalesce((i->>'minutes')::int, 0) < 1) then
    raise exception 'Every timed block needs at least a minute.';
  end if;
  select sum((i->>'minutes')::int) into total from jsonb_array_elements(items) i;
  if total > room then raise exception 'Those blocks take % minutes, and only % are left.', total, room; end if;

  insert into sessions (user_id, planned_minutes, started_at, source) values (uid, total, now(), p_source) returning * into s;
  insert into session_blocks (user_id, session_id, task_id, task_title, category_id, position, planned_minutes, suggested_minutes, started_at, resumed_at)
  select uid, s.id, (i->>'task_id')::uuid, i->>'task_title', (i->>'category_id')::uuid, n - 1, (i->>'minutes')::int, (i->>'suggested')::int,
    case when n = 1 then now() end, case when n = 1 then now() end
  from jsonb_array_elements(items) with ordinality as x(i, n);
  update planned_sessions set status = 'started', session_id = s.id, plan = items where id = p.id returning * into p;

  return jsonb_build_object('session_id', s.id, 'block', cadence_block_json(p), 'minutes', total,
    'ends_at', now() + total * interval '1 minute', 'blocks', items);
end $$;

-- ---------- skip ----------

create or replace function cadence_skip_session_as(uid uuid, p_id uuid, p_reason text) returns jsonb
language plpgsql set search_path = public as $$
declare p planned_sessions; why text := left(trim(coalesce(p_reason, '')), 200);
begin
  p := cadence_own_block(uid, p_id);
  if why = '' then raise exception 'Give a reason for skipping it.'; end if;
  if p.status in ('started', 'caught_up') then raise exception 'That session has already started, so it can''t be skipped.'; end if;
  if p.status = 'skipped' then raise exception 'That session is already skipped.'; end if;
  if p.status = 'missed' and cadence_local_day(uid, p.starts_at) <> cadence_local_day(uid, now()) then
    raise exception 'That session was missed on an earlier day, so it stays missed.';
  end if;
  update planned_sessions set status = 'skipped', skip_reason = why where id = p.id returning * into p;
  return jsonb_build_object('block', cadence_block_json(p));
end $$;

-- ---------- finish ----------

-- Ends the running session, or corrects the last one. p_minutes is the whole session's real total. It only goes down,
-- only comes out of the last timed block, and only on the day the session ended; the sheet-sync trigger updates the Sheet.
create or replace function cadence_finish_session_as(uid uuid, p_session uuid default null, p_minutes int default null) returns jsonb
language plpgsql set search_path = public as $$
declare s sessions; b session_blocks; was_running boolean; stop timestamptz; total int; cut int; note text;
begin
  perform cadence_session_lock(uid);
  if p_minutes < 0 then raise exception 'Minutes can''t be negative.'; end if;
  if p_session is not null then
    select * into s from sessions where id = p_session and user_id = uid;
    if not found then raise exception 'There is no session with that id.'; end if;
  else
    s := cadence_open_session(uid);
    if s.id is null and p_minutes is not null then
      select * into s from sessions where user_id = uid and ended_at is not null order by ended_at desc limit 1;
    end if;
  end if;
  -- Session first, then its blocks: the order cadence_session_tick() locks in.
  select * into s from sessions where id = s.id for update;
  was_running := s.id is not null and s.ended_at is null;
  if s.id is null or (not was_running and p_minutes is null) then raise exception 'No session is running.'; end if;

  select * into b from session_blocks where session_id = s.id and started_at is not null order by position desc limit 1 for update;
  if not found then raise exception 'That session has no timed blocks.'; end if;

  if was_running then
    if b.ended_at is null then
      -- Early: the time actually elapsed. Past zero: the planned minutes, stamped when the timer ran out.
      stop := least(now(), coalesce(cadence_block_zero(b), now()));
      update session_blocks set ended_at = stop, resumed_at = null,
        spent_seconds = least(planned_minutes * 60, b.spent_seconds + coalesce(round(extract(epoch from stop - b.resumed_at)), 0)::int)
      where id = b.id returning * into b;
    end if;
    update sessions set ended_at = b.ended_at where id = s.id returning * into s;
  end if;

  select coalesce(sum(spent_seconds), 0) into total from session_blocks where session_id = s.id;
  if p_minutes is not null then
    cut := total - p_minutes * 60;
    if round(total / 60.0) = p_minutes then
      cut := 0; -- already what it says
    elsif not was_running and cadence_local_day(uid, s.ended_at) <> cadence_local_day(uid, now()) then
      raise exception 'The last session ended on an earlier day, so its minutes can''t change now.';
    elsif cut < 0 and was_running then
      note := 'Only the time on the timer counts, so the minutes weren''t raised.';
    elsif cut < 0 then
      raise exception 'Minutes can only go down: % are logged.', round(total / 60.0);
    elsif cut > b.spent_seconds and was_running then
      note := 'Only the last timed block can be lowered, so the earlier ones still count.';
      cut := b.spent_seconds;
    elsif cut > b.spent_seconds then
      raise exception 'Only the last timed block can be lowered, so this session can''t go under % minutes.', ceil((total - b.spent_seconds) / 60.0);
    end if;
    if cut > 0 then
      update session_blocks set spent_seconds = spent_seconds - cut where id = b.id;
      total := total - cut;
    end if;
  end if;

  return jsonb_build_object('session_id', s.id, 'minutes', round(total / 60.0)::int, 'ended_at', s.ended_at, 'was_running', was_running,
    'category', (select name from categories where id = b.category_id)) || case when note is null then '{}' else jsonb_build_object('note', note) end;
end $$;

-- ---------- for the signed-in user ----------

create or replace function cadence_uid() returns uuid
language plpgsql stable set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  return auth.uid();
end $$;

create or replace function cadence_move_session(p_id uuid, p_starts timestamptz, p_ends timestamptz default null) returns jsonb
language sql volatile security definer set search_path = public as $$ select cadence_move_session_as(cadence_uid(), p_id, p_starts, p_ends) $$;

create or replace function cadence_start_session(p_id uuid, p_blocks jsonb, p_source text) returns jsonb
language sql volatile security definer set search_path = public as $$ select cadence_start_session_as(cadence_uid(), p_id, p_blocks, p_source) $$;

create or replace function cadence_skip_session(p_id uuid, p_reason text) returns jsonb
language sql volatile security definer set search_path = public as $$ select cadence_skip_session_as(cadence_uid(), p_id, p_reason) $$;

create or replace function cadence_finish_session(p_session uuid default null, p_minutes int default null) returns jsonb
language sql volatile security definer set search_path = public as $$ select cadence_finish_session_as(cadence_uid(), p_session, p_minutes) $$;

-- ---------- who can call what ----------

do $$
declare f text;
begin
  foreach f in array array[
    'cadence_block_json(planned_sessions)', 'cadence_local_day(uuid, timestamptz)', 'cadence_own_block(uuid, uuid)',
    'cadence_session_lock(uuid)', 'cadence_open_session(uuid)', 'cadence_block_zero(session_blocks)', 'cadence_uid()'
  ] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f); -- the _as functions run as their caller
  end loop;
  foreach f in array array[
    'cadence_move_session_as(uuid, uuid, timestamptz, timestamptz)', 'cadence_start_session_as(uuid, uuid, jsonb, text)',
    'cadence_skip_session_as(uuid, uuid, text)', 'cadence_finish_session_as(uuid, uuid, int)'
  ] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  foreach f in array array[
    'cadence_move_session(uuid, timestamptz, timestamptz)', 'cadence_start_session(uuid, jsonb, text)',
    'cadence_skip_session(uuid, text)', 'cadence_finish_session(uuid, int)'
  ] loop
    execute format('revoke execute on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;
