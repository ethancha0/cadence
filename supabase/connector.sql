-- Cadence · Claude connector helpers. Run in the Supabase SQL editor after schema.sql and week.sql. Safe to re-run.
--
-- The cadence-mcp Edge Function runs every tool as the signed-in user (an OAuth access token from Supabase Auth),
-- so these are security invoker: RLS decides what they see, exactly as for the web app.

-- The user's timezone (written by the browser on every settings save), else UTC.
create or replace function cadence_user_tz() returns text
language sql stable security invoker set search_path = public as $$
  select coalesce((select n.name from day_settings s join pg_timezone_names n on n.name = s.timezone where s.user_id = auth.uid() limit 1), 'UTC')
$$;

-- Minutes worked per category over local dates [from_day, to_day], counting ended blocks by the day they started.
-- Every active category is listed, with 0 when nothing was logged.
create or replace function cadence_minutes(from_day date, to_day date)
returns table (category_id uuid, category text, archived boolean, weekly_goal_minutes int, minutes int, blocks int)
language sql stable security invoker set search_path = public as $$
  select c.id, c.name, c.archived, c.weekly_goal_minutes,
    coalesce(round(sum(b.spent_seconds) / 60.0)::int, 0),
    count(b.id)::int
  from categories c
  left join session_blocks b on b.category_id = c.id and b.ended_at is not null
    and (coalesce(b.started_at, b.ended_at) at time zone cadence_user_tz())::date between from_day and to_day
  where not c.archived or b.id is not null
  group by c.id
  order by c.position, c.created_at
$$;

-- A wall-clock time in the user's timezone as an instant: "2026-12-21 19:00" → 2026-12-22 03:00Z for Los Angeles.
create or replace function cadence_local_ts(local timestamp) returns timestamptz
language sql stable security invoker set search_path = public as $$
  select local at time zone cadence_user_tz()
$$;

revoke execute on function cadence_user_tz() from public, anon;
revoke execute on function cadence_minutes(date, date) from public, anon;
revoke execute on function cadence_local_ts(timestamp) from public, anon;
grant execute on function cadence_user_tz() to authenticated;
grant execute on function cadence_minutes(date, date) to authenticated;
grant execute on function cadence_local_ts(timestamp) to authenticated;
