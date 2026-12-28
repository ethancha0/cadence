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
-- Four more plan by text, and exist only as _as functions: add a block, copy the last planned day, and shorten or drop a
-- category's blocks for the rest of the week.
--
-- Two more keep planned_sessions in step with the Google calendar chosen in Settings, if there is one:
-- cadence_calendar_due() says whose to read, and cadence_sync_calendar_as() applies what was read.
--
-- The first four act for the signed-in user. Each wraps a version ending in _as that takes a user id, which only the service
-- role can call (for texting). The service role bypasses row-level security, so every _as function filters by that id.
--
-- A refusal is an exception whose message can be shown to the user as it is.

alter table sessions add column if not exists source text not null default 'app'
  check (source in ('app', 'claude', 'text'));
-- Also in google.sql: a moved block takes its Google Calendar event along.
alter table planned_sessions add column if not exists google_event_id text;
-- Cadence just changed this block and is telling Google. Until then, a sync leaves it alone: it may have read the old time.
alter table planned_sessions add column if not exists calendar_hold timestamptz;
-- When its event was first seen in a color that means "didn't do it, needs a new time". Kept while the event has that color,
-- so giving it a new time without changing the color back doesn't mark it again.
alter table planned_sessions add column if not exists redo_at timestamptz;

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

-- Counted as done only because its event kept its normal color, so with no session. Until the user says otherwise.
create or replace function cadence_assumed_done(p planned_sessions) returns boolean
language sql immutable set search_path = public as $$
  select p.status = 'caught_up' and p.session_id is null and p.google_event_id is not null
$$;

-- When a running block's timer reaches zero.
create or replace function cadence_block_zero(b session_blocks) returns timestamptz
language sql immutable set search_path = public as $$
  select b.resumed_at + greatest(0, b.planned_minutes * 60 - b.spent_seconds) * interval '1 second'
$$;

-- The user's other blocks at the same time.
create or replace function cadence_overlaps_json(p planned_sessions) returns jsonb
language sql stable set search_path = public as $$
  select coalesce(jsonb_agg(cadence_block_json(o) order by o.starts_at), '[]')
  from planned_sessions o
  where o.user_id = p.user_id and o.id <> p.id and o.status not in ('skipped', 'missed')
    and o.starts_at < p.ends_at and o.ends_at > p.starts_at
$$;

-- ---------- move ----------

create or replace function cadence_move_session_as(uid uuid, p_id uuid, p_starts timestamptz, p_ends timestamptz default null)
returns jsonb
language plpgsql set search_path = public as $$
declare p planned_sessions; moved planned_sessions; new_end timestamptz; is_new boolean := false;
begin
  p := cadence_own_block(uid, p_id);
  if cadence_assumed_done(p) then
    update planned_sessions set status = 'missed' where id = p.id returning * into p; -- they're redoing it, so it wasn't
  end if;
  if p.status in ('started', 'caught_up') then
    raise exception 'That session has already started, so it can''t be moved.';
  end if;
  if p_starts is null then raise exception 'Give a new start time.'; end if;
  new_end := coalesce(p_ends, p_starts + (p.ends_at - p.starts_at));
  if p_starts < date_trunc('minute', now()) then raise exception 'That start time is in the past.'; end if;
  if new_end - p_starts < interval '15 minutes' then raise exception 'A session needs at least 15 minutes.'; end if;
  if new_end - p_starts > interval '8 hours' then raise exception 'A session can be at most 8 hours.'; end if;

  if (p.status = 'planned' and p.ends_at > now())
    -- Missed earlier today and moved to later: the same block, as when it's dragged there in Google Calendar.
    or (p.status in ('planned', 'missed') and p.google_event_id is not null and cadence_local_day(uid, p.starts_at) = cadence_local_day(uid, now())
        and exists (select 1 from day_settings where user_id = uid and block_calendar is not null)) then
    -- The cadence_planned_moved trigger clears its reminders, so they go out again at the new time.
    update planned_sessions set starts_at = p_starts, ends_at = new_end, status = 'planned', calendar_hold = now() + interval '30 seconds'
    where id = p.id returning * into moved;
  else
    -- Missed or skipped (or over, and about to be marked missed): that stays on record, and a new block is planned.
    -- Asked twice, e.g. by a retry, it finds the block it made the first time.
    select * into moved from planned_sessions
    where user_id = uid and status = 'planned' and starts_at = p_starts and ends_at = new_end
      and category_id is not distinct from p.category_id and id <> p.id
    limit 1;
    if not found then
      is_new := true;
      insert into planned_sessions (user_id, category_id, starts_at, ends_at, label, remind, google_event_id, calendar_hold, redo_at, plan)
      values (uid, p.category_id, p_starts, new_end, p.label, p.remind, p.google_event_id, now() + interval '30 seconds', p.redo_at,
        -- The same tasks, split afresh when it starts.
        coalesce((select jsonb_agg(i || '{"minutes": 0, "suggested": 0}') from jsonb_array_elements(p.plan) i), '[]'))
      returning * into moved;
      update planned_sessions set google_event_id = null where id = p.id and google_event_id is not null;
    end if;
  end if;

  return jsonb_build_object('block', cadence_block_json(moved), 'new_block', is_new, 'overlaps', cadence_overlaps_json(moved));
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
  if cadence_assumed_done(p) then p.status := 'missed'; end if;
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
      perform cadence_text_end(s.id); -- as the job would have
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
  if cadence_assumed_done(p) then p.status := 'missed'; end if;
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

-- ---------- planning by text ----------

-- One block, as long as that category's last one, or 30 minutes. Asked twice, it finds the one it made.
create or replace function cadence_add_session_as(uid uuid, p_category uuid, p_starts timestamptz) returns jsonb
language plpgsql set search_path = public as $$
declare len interval; p planned_sessions;
begin
  if not exists (select 1 from categories where id = p_category and user_id = uid) then raise exception 'There is no category with that id.'; end if;
  if p_starts < date_trunc('minute', now()) then raise exception 'That start time is in the past.'; end if;
  select * into p from planned_sessions where user_id = uid and category_id = p_category and starts_at = p_starts and status = 'planned' limit 1;
  if not found then
    select least(greatest(ends_at - starts_at, interval '15 minutes'), interval '8 hours') into len
    from planned_sessions where user_id = uid and category_id = p_category order by starts_at desc limit 1;
    insert into planned_sessions (user_id, category_id, starts_at, ends_at)
    values (uid, p_category, p_starts, p_starts + coalesce(len, interval '30 minutes')) returning * into p;
  end if;
  return jsonb_build_object('block', cadence_block_json(p), 'overlaps', cadence_overlaps_json(p));
end $$;

-- Today gets the blocks of the last day that had any: same categories, times and lengths, without their tasks.
-- Times already past are left out and returned in `past`. A block that's already there isn't added twice.
create or replace function cadence_copy_day_as(uid uuid) returns jsonb
language plpgsql set search_path = public as $$
declare z text := cadence_tz((select timezone from day_settings where user_id = uid)); today date := cadence_local_day(uid, now());
  from_day date; r record; p planned_sessions; added jsonb := '[]'; past jsonb := '[]';
begin
  select max(cadence_local_day(uid, b.starts_at)) into from_day
  from planned_sessions b join categories c on c.id = b.category_id and not c.archived
  where b.user_id = uid and b.starts_at < today::timestamp at time zone z;
  if from_day is null then raise exception 'There is no earlier planned day to copy.'; end if;

  for r in
    select distinct on (at, b.category_id) (today + (b.starts_at at time zone z)::time) at time zone z as at,
      b.ends_at - b.starts_at as len, b.category_id, b.label, c.name
    from planned_sessions b join categories c on c.id = b.category_id and not c.archived
    where b.user_id = uid and cadence_local_day(uid, b.starts_at) = from_day
    order by at, b.category_id, b.created_at
  loop
    if r.at < date_trunc('minute', now()) then
      past := past || jsonb_build_object('category', r.name, 'starts_at', r.at);
      continue;
    end if;
    select * into p from planned_sessions where user_id = uid and category_id = r.category_id and starts_at = r.at and status = 'planned' limit 1;
    if not found then
      insert into planned_sessions (user_id, category_id, starts_at, ends_at, label) values (uid, r.category_id, r.at, r.at + r.len, r.label) returning * into p;
    end if;
    added := added || cadence_block_json(p);
  end loop;
  return jsonb_build_object('day', from_day, 'added', added, 'past', past);
end $$;

-- Midnight at the end of the user's week, which starts on Monday as on the Week page.
create or replace function cadence_week_ends(uid uuid) returns timestamptz
language sql stable set search_path = public as $$
  select (date_trunc('week', now() at time zone z) + interval '7 days') at time zone z
  from (select cadence_tz((select timezone from day_settings where user_id = uid)) as z) t
$$;

-- Half as long, to the nearest 5 minutes and never under 15.
create or replace function cadence_half(len interval) returns interval
language sql immutable set search_path = public as $$
  select greatest(15, round(extract(epoch from len) / 600) * 5) * interval '1 minute'
$$;

-- SHORTER: halve the category's blocks still to come this week. If there are none, plan one tomorrow at the same time as
-- p_block (the one that was missed), half as long.
create or replace function cadence_shorten_as(uid uuid, p_category uuid, p_block uuid default null) returns jsonb
language plpgsql set search_path = public as $$
declare z text := cadence_tz((select timezone from day_settings where user_id = uid)); ids uuid[]; was planned_sessions; p planned_sessions;
  new_start timestamptz;
begin
  with cut as (
    update planned_sessions set ends_at = starts_at + least(ends_at - starts_at, cadence_half(ends_at - starts_at)),
      calendar_hold = now() + interval '30 seconds'
    where user_id = uid and category_id = p_category and status = 'planned' and starts_at > now() and starts_at < cadence_week_ends(uid)
    returning id
  ) select array_agg(id) into ids from cut;
  if ids is not null then
    return jsonb_build_object('added', false, 'blocks',
      (select jsonb_agg(cadence_block_json(b) order by b.starts_at) from planned_sessions b where b.id = any(ids)));
  end if;

  select * into was from planned_sessions where user_id = uid and category_id = p_category
  order by id is not distinct from p_block desc, starts_at desc limit 1;
  if not found then raise exception 'There are no blocks in that category to shorten.'; end if;
  new_start := (cadence_local_day(uid, now()) + 1 + (was.starts_at at time zone z)::time) at time zone z;
  select * into p from planned_sessions where user_id = uid and category_id = p_category and status = 'planned' and starts_at = new_start limit 1;
  if not found then
    insert into planned_sessions (user_id, category_id, starts_at, ends_at, label)
    values (uid, p_category, new_start, new_start + cadence_half(was.ends_at - was.starts_at), was.label) returning * into p;
  end if;
  return jsonb_build_object('added', true, 'blocks', jsonb_build_array(cadence_block_json(p)));
end $$;

-- DROP: skip the category's blocks that are left this week.
create or replace function cadence_drop_as(uid uuid, p_category uuid) returns jsonb
language sql volatile set search_path = public as $$
  with gone as (
    update planned_sessions set status = 'skipped', skip_reason = 'Dropped this week'
    where user_id = uid and category_id = p_category and status = 'planned' and ends_at > now() and starts_at < cadence_week_ends(uid)
    returning id
  ) select jsonb_build_object('dropped', count(*)) from gone
$$;

-- ---------- blocks from Google Calendar ----------

-- Whose calendar to read now: everyone's that is due, or just p_user's. `as_of` goes back to cadence_sync_calendar_as().
create or replace function cadence_calendar_due(p_user uuid default null)
returns table (user_id uuid, calendar text, as_of timestamptz)
language sql volatile set search_path = public as $$
  update day_settings s set block_calendar_next_at = now() + interval '30 seconds'
  where s.block_calendar is not null and case when p_user is null then s.block_calendar_next_at <= now() else s.user_id = p_user end
  returning s.user_id, s.block_calendar, now()
$$;

-- Makes the user's blocks from today to p_until match that calendar. p_events is everything in it for that time:
-- [{ id, title, starts_at, ends_at, category_id, planned_id, redo }], where planned_id is the block Cadence made the event
-- for, and redo is whether its color says it didn't happen.
--
--   new event                 a new block, unless it was over before today
--   moved or renamed event    its block follows. Missed today and moved to later: it's planned again
--   deleted event             its block goes, and so does any planned in Cadence alone
--   colored as not done       its block is missed, without waiting for it to end. Color changed back: done, or planned if
--                             there's still time
--   over, in its normal color done. cadence_reminder_tick() does that when the block ends
--
-- What happened stays on record: a block that was started, one skipped with a reason, and anything before today. Moving
-- the event of one of those (except a started one) plans a new block.
create or replace function cadence_sync_calendar_as(uid uuid, p_calendar text, p_as_of timestamptz, p_until timestamptz, p_events jsonb, p_error text default null)
returns void
language plpgsql set search_path = public as $$
declare today timestamptz; e record; p planned_sessions; moved boolean; assumed boolean; now_is text;
begin
  perform pg_advisory_xact_lock(hashtext('cadence_calendar:' || uid));
  if p_error is not null then
    update day_settings set block_calendar_error = left(p_error, 300), block_calendar_next_at = now() + interval '5 minutes'
    where user_id = uid and block_calendar = p_calendar;
    return;
  end if;
  update day_settings set block_calendar_synced_at = p_as_of, block_calendar_error = null
  where user_id = uid and block_calendar = p_calendar and (block_calendar_synced_at is null or block_calendar_synced_at <= p_as_of);
  if not found then return; end if; -- another calendar was picked, or a newer reading got here first
  select cadence_local_day(uid, now())::timestamp at time zone cadence_tz(timezone) into today from day_settings where user_id = uid;

  for e in
    select x.id, left(coalesce(x.title, ''), 200) as title, x.starts_at, x.ends_at, x.planned_id,
      (select c.id from categories c where c.id = x.category_id and c.user_id = uid) as category_id, coalesce(x.redo, false) as redo
    from jsonb_to_recordset(p_events) as x(id text, title text, starts_at timestamptz, ends_at timestamptz, category_id uuid, planned_id uuid, redo boolean)
    where x.id is not null and x.ends_at > x.starts_at
    order by x.starts_at
  loop
    select * into p from planned_sessions where user_id = uid and google_event_id = e.id order by created_at desc limit 1 for update;
    if not found then
      -- The block this event was made for, if its id hadn't been saved yet. Or one started before the calendar was picked.
      update planned_sessions set google_event_id = e.id where id = (
        select b.id from planned_sessions b where b.user_id = uid and b.google_event_id is null
          and ((b.id = e.planned_id and b.status = 'planned')
            or (b.status in ('started', 'caught_up') and b.category_id = e.category_id and b.starts_at < e.ends_at and b.ends_at > e.starts_at))
        limit 1) returning * into p;
    end if;
    if p.id is not null then
      assumed := cadence_assumed_done(p);
      if assumed then p.status := 'missed'; end if; -- it can still turn out not to have happened
      continue when p.status in ('started', 'caught_up') or p.calendar_hold > p_as_of;
      moved := p.starts_at <> e.starts_at or p.ends_at <> e.ends_at;
      if moved and e.ends_at > now() and (p.status = 'skipped' or (p.status = 'missed' and p.starts_at < today)) then
        update planned_sessions set google_event_id = null, status = p.status where id = p.id; -- and a new one is planned below
      else
        if p.status in ('planned', 'missed') then
          now_is := case
            when moved and e.ends_at > now() and (e.starts_at > now() or not e.redo) then 'planned' -- it has its new time, whatever its color
            when e.redo and p.redo_at is null then 'missed'
            when not e.redo and p.redo_at is not null and p.status = 'missed' then case when e.ends_at > now() then 'planned' else 'caught_up' end
            when assumed then 'caught_up'
            else p.status end;
          update planned_sessions set status = now_is, redo_at = case when e.redo then coalesce(redo_at, now()) end
          where id = p.id and (status <> now_is or (redo_at is not null) <> e.redo);
        end if;
        update planned_sessions set starts_at = e.starts_at, ends_at = e.ends_at, label = e.title,
          category_id = case when label = e.title then coalesce(category_id, e.category_id) else e.category_id end
        where id = p.id and (moved or label <> e.title or (category_id is null and e.category_id is not null))
          and (starts_at >= today or e.ends_at > now());
        continue;
      end if;
    end if;
    if e.ends_at > now() or e.starts_at >= today then
      -- A new block in that color that isn't over is one that was given its new time, or a copy: planned.
      insert into planned_sessions (user_id, category_id, starts_at, ends_at, label, google_event_id, redo_at, status)
      values (uid, e.category_id, e.starts_at, e.ends_at, e.title, e.id, case when e.redo then now() end,
        case when e.ends_at > now() then 'planned' when e.redo then 'missed' else 'caught_up' end);
    end if;
  end loop;

  delete from planned_sessions b
  where b.user_id = uid and (b.status in ('planned', 'missed') or cadence_assumed_done(b)) and b.starts_at >= today and b.starts_at < p_until
    and (b.calendar_hold is null or b.calendar_hold <= p_as_of)
    and case when b.google_event_id is null then b.created_at < p_as_of - interval '2 minutes' -- it may be getting its event now
             else not exists (select 1 from jsonb_array_elements(p_events) x where x->>'id' = b.google_event_id) end;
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

-- The _as functions run with their caller's rights, and the Edge Function reads these tables. Supabase grants this by
-- default; this covers projects where that's turned off.
grant select, insert, update on planned_sessions, sessions, session_blocks to service_role;
grant delete on planned_sessions to service_role; -- a block whose Google event is gone
grant select on tasks, categories, text_messages to service_role;
grant select, update on day_settings to service_role;

do $$
declare f text;
begin
  if to_regclass('google_connections') is not null then -- google.sql, optional
    grant select, update on google_connections to service_role;
  end if;
  foreach f in array array[
    'cadence_block_json(planned_sessions)', 'cadence_assumed_done(planned_sessions)', 'cadence_overlaps_json(planned_sessions)', 'cadence_week_ends(uuid)', 'cadence_half(interval)',
    'cadence_local_day(uuid, timestamptz)', 'cadence_own_block(uuid, uuid)',
    'cadence_session_lock(uuid)', 'cadence_open_session(uuid)', 'cadence_block_zero(session_blocks)', 'cadence_uid()'
  ] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f); -- the _as functions run as their caller
  end loop;
  foreach f in array array[
    'cadence_move_session_as(uuid, uuid, timestamptz, timestamptz)', 'cadence_start_session_as(uuid, uuid, jsonb, text)',
    'cadence_skip_session_as(uuid, uuid, text)', 'cadence_finish_session_as(uuid, uuid, int)',
    'cadence_add_session_as(uuid, uuid, timestamptz)', 'cadence_copy_day_as(uuid)', 'cadence_shorten_as(uuid, uuid, uuid)', 'cadence_drop_as(uuid, uuid)',
    'cadence_calendar_due(uuid)', 'cadence_sync_calendar_as(uuid, text, timestamptz, timestamptz, jsonb, text)'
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
