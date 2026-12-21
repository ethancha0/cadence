-- Cadence · quick capture voice memos. Run in the Supabase SQL editor after schema.sql. Safe to re-run.
--
-- Recordings go to a private Storage bucket, `memos`, at <user id>/<memo id>.<ext>. Each user can read, add and
-- delete only their own folder. The `memos` table keeps the transcript and points at the file. Memos older than
-- 7 days (lib/capture.ts MEMO_DAYS) are deleted, file and row together, the next time the Tasks page opens.

create table if not exists memos (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references auth.users on delete cascade,
  path        text not null,                      -- object name in the memos bucket
  mime        text not null default 'audio/webm',
  seconds     int  not null default 0 check (seconds >= 0),
  transcript  text not null default '',
  created_at  timestamptz not null default now()
);
create index if not exists memos_user_created on memos (user_id, created_at desc);

alter table memos enable row level security;
do $$ begin
  if not exists (select 1 from pg_policies where tablename = 'memos' and policyname = 'owner all') then
    create policy "owner all" on memos for all using (user_id = auth.uid()) with check (user_id = auth.uid());
  end if;
end $$;

-- 10 MB a file is about 40 minutes of compressed speech.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('memos', 'memos', false, 10485760, array['audio/webm', 'audio/mp4', 'audio/ogg', 'audio/mpeg', 'audio/wav'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'memos owner read') then
    create policy "memos owner read" on storage.objects for select to authenticated
      using (bucket_id = 'memos' and (storage.foldername(name))[1] = auth.uid()::text);
  end if;
  if not exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'memos owner insert') then
    create policy "memos owner insert" on storage.objects for insert to authenticated
      with check (bucket_id = 'memos' and (storage.foldername(name))[1] = auth.uid()::text);
  end if;
  if not exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'memos owner delete') then
    create policy "memos owner delete" on storage.objects for delete to authenticated
      using (bucket_id = 'memos' and (storage.foldername(name))[1] = auth.uid()::text);
  end if;
end $$;
