-- Cadence · Tasks page. Run in the Supabase SQL editor after schema.sql. Safe to re-run.
--
--   categories.color — the chip / dot / bar colour on the Tasks page (null = picked by the category's place in the list)

alter table categories add column if not exists color text
  check (color in ('slate', 'teal', 'sage', 'plum', 'clay', 'indigo', 'rose', 'stone'));
