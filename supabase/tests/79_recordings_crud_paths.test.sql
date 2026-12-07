-- The database rules the recording screens' change and delete paths rely on (Phase 3, "full create, edit and delete"):
--   a draft is deleted by its maker with its take; a draft whose take was replaced leaves the old take as an orphan in the
--   maker's own folder, which the maker (and nobody else in the group) may then delete; a group's copy of a club recording
--   (storage_bucket 'club-archive') can be deleted by its maker without touching the club archive's file; any member who can
--   hear a published recording may attach notation to it, nobody but its maker to a draft; a member's delete of a date or an
--   announcement removes no row (the screens now say so instead of "removed").
begin;
do $$
declare
  v_exec uuid := test.make_user('Exec Seventynine', 'executive');
  v_maker uuid := test.make_user('Maker Seventynine');
  v_peer uuid := test.make_user('Peer Seventynine');
  v_group bigint;
  v_draft bigint;
  v_published bigint;
  v_copy bigint;
  v_event bigint;
  v_announcement bigint;
begin
  perform test.login(v_exec);
  select id into v_group from public.create_subgroup('Seventynine Ensemble', '', 'open');
  perform public.add_subgroup_member(v_group, v_maker);
  perform public.add_subgroup_member(v_group, v_peer);
  perform test.logout();

  perform test.login(v_maker);
  insert into public.recordings (title, subgroup_id, uploaded_by, storage_path, status, audience)
  values ('Draft take', v_group, v_maker, v_maker || '/subgroups/' || v_group || '/old.webm', 'draft', 'subgroup') returning id into v_draft;
  insert into public.recordings (title, subgroup_id, uploaded_by, storage_path, status, audience)
  values ('Published take', v_group, v_maker, v_maker || '/subgroups/' || v_group || '/pub.webm', 'published', 'subgroup') returning id into v_published;
  perform test.logout();
  -- A group's copy of an older club recording, as the migration that made them left it (written by the owner of the database).
  insert into public.recordings (title, subgroup_id, uploaded_by, storage_path, storage_bucket, status, audience)
  values ('Club copy', v_group, v_maker, 'someone/club.mp4', 'club-archive', 'published', 'subgroup') returning id into v_copy;
  insert into storage.objects (bucket_id, name, owner_id)
  values ('recordings', v_maker || '/subgroups/' || v_group || '/old.webm', v_maker::text),
         ('recordings', v_maker || '/subgroups/' || v_group || '/new.webm', v_maker::text),
         ('club-archive', 'someone/club.mp4', v_exec::text);

  -- Replacing a draft's take: the row now points at the new file (in the recordings bucket).
  assert test.error_as(v_maker, format('update public.recordings set storage_path = %L, storage_bucket = ''recordings'' where id = %s',
    v_maker || '/subgroups/' || v_group || '/new.webm', v_draft)) is null, 'the maker points the draft at a new take';
  -- The old take is nobody's now: the maker may delete it, another member of the group may not.
  assert test.count_as(v_peer, format('with d as (delete from storage.objects where bucket_id = ''recordings'' and name = %L returning 1) select count(*) from d',
    v_maker || '/subgroups/' || v_group || '/old.webm')) = 0, 'a peer cannot delete the old take';
  assert test.count_as(v_maker, format('with d as (delete from storage.objects where bucket_id = ''recordings'' and name = %L returning 1) select count(*) from d',
    v_maker || '/subgroups/' || v_group || '/old.webm')) = 1, 'the maker deletes the old take';

  -- Notation: a peer may attach to the published recording, not to the maker's draft.
  assert test.error_as(v_peer, format('insert into public.recording_notes (recording_id, title, note_type, body, uploaded_by) values (%s, ''Sahitya'', ''text'', ''pallavi'', auth.uid())', v_published)) is null,
    'a peer attaches notation to a published recording';
  assert test.error_as(v_peer, format('insert into public.recording_notes (recording_id, title, note_type, body, uploaded_by) values (%s, ''Sahitya'', ''text'', ''pallavi'', auth.uid())', v_draft)) is not null,
    'a peer cannot attach notation to someone''s draft';
  assert test.error_as(v_maker, format('insert into public.recording_notes (recording_id, title, note_type, body, uploaded_by) values (%s, ''Mine'', ''text'', ''notes'', auth.uid())', v_draft)) is null,
    'the maker attaches notation to their own draft';

  -- Deleting the draft: a peer removes nothing; the maker removes the take, then the row (the notes go with it).
  assert test.count_as(v_peer, format('with d as (delete from public.recordings where id = %s returning 1) select count(*) from d', v_draft)) = 0, 'a peer cannot delete the draft';
  assert test.count_as(v_maker, format('with d as (delete from storage.objects where bucket_id = ''recordings'' and name = %L returning 1) select count(*) from d',
    v_maker || '/subgroups/' || v_group || '/new.webm')) = 1, 'the maker deletes the draft''s take';
  assert test.count_as(v_maker, format('with d as (delete from public.recordings where id = %s returning 1) select count(*) from d', v_draft)) = 1, 'and the draft';
  assert not exists (select 1 from public.recording_notes where recording_id = v_draft), 'its notes went with it';

  -- Removing a group's copy of a club recording: the row goes, the club archive's file is not the maker's to delete.
  assert test.count_as(v_maker, format('with d as (delete from storage.objects where bucket_id = ''club-archive'' and name = ''someone/club.mp4'' returning 1) select count(*) from d')) = 0,
    'the maker cannot delete the club archive''s file';
  assert test.count_as(v_maker, format('with d as (delete from public.recordings where id = %s returning 1) select count(*) from d', v_copy)) = 1, 'the maker removes the group''s copy';
  assert exists (select 1 from storage.objects where bucket_id = 'club-archive' and name = 'someone/club.mp4'), 'the club file stays';

  -- Dates and announcements: a member's delete is not an error, it removes nothing (the screens must check the rows).
  perform test.login(v_exec);
  insert into public.events (title, starts_at, created_by) values ('Seventynine concert', now() + interval '7 days', v_exec) returning id into v_event;
  insert into public.announcements (title, body, created_by) values ('Seventynine news', 'b', v_exec) returning id into v_announcement;
  perform test.logout();
  assert test.count_as(v_peer, format('with d as (delete from public.events where id = %s returning 1) select count(*) from d', v_event)) = 0, 'a member removes no date';
  assert test.count_as(v_peer, format('with d as (delete from public.announcements where id = %s returning 1) select count(*) from d', v_announcement)) = 0, 'a member deletes no announcement';
  assert test.count_as(v_peer, format('with u as (update public.announcements set is_pinned = true where id = %s returning 1) select count(*) from u', v_announcement)) = 0, 'a member pins no announcement';
  assert test.count_as(v_exec, format('with d as (delete from public.events where id = %s returning 1) select count(*) from d', v_event)) = 1, 'an executive removes the date';
  assert test.count_as(v_exec, format('with d as (delete from public.announcements where id = %s returning 1) select count(*) from d', v_announcement)) = 1, 'and the announcement';
end $$;
rollback;
