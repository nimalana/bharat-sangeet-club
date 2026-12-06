-- move_resource, list_resource_tree_files and delete_resource_tree
-- (20261206220000_resource_move_and_folder_delete.sql).
begin;
do $$
declare
  v_exec uuid := test.make_user('Exec Move', 'executive');
  v_manager uuid := test.make_user('Manager Move');
  v_member uuid := test.make_user('Member Move');
  v_other_manager uuid := test.make_user('Other Manager Move');
  v_group bigint;
  v_other_group bigint;
  v_a bigint;       -- group folder A
  v_b bigint;       -- group folder B
  v_a_sub bigint;   -- folder inside A
  v_file bigint;    -- file inside A/sub
  v_link bigint;    -- link inside A
  v_club bigint;    -- club-wide folder
  v_exec_only bigint;
  v_archived bigint;
  v_lvl1 bigint; v_lvl2 bigint; v_lvl3 bigint;
  v_tree bigint; v_tree_sub bigint; v_tree_file bigint; v_tree_file2 bigint;
  r public.resources;
  n bigint;
begin
  perform test.login(v_exec);
  select id into v_group from public.create_subgroup('Move Ensemble', '', 'open');
  select id into v_other_group from public.create_subgroup('Move Other', '', 'open');
  perform public.add_subgroup_member(v_group, v_manager);
  perform public.add_subgroup_member(v_group, v_member);
  perform public.add_subgroup_member(v_other_group, v_other_manager);
  perform public.set_subgroup_member_role(v_group, v_manager, 'manager');
  perform public.set_subgroup_member_role(v_other_group, v_other_manager, 'manager');
  perform test.logout();

  insert into public.resources (node_kind, title, subgroup_id, visibility, status, created_by) values ('folder', 'A', v_group, 'members', 'ready', v_manager) returning id into v_a;
  insert into public.resources (node_kind, title, subgroup_id, visibility, status, created_by) values ('folder', 'B', v_group, 'members', 'ready', v_manager) returning id into v_b;
  insert into public.resources (node_kind, title, parent_id, subgroup_id, visibility, status, created_by) values ('folder', 'A sub', v_a, v_group, 'members', 'ready', v_manager) returning id into v_a_sub;
  insert into public.resources (node_kind, media_kind, title, parent_id, subgroup_id, visibility, status, storage_bucket, storage_path, created_by)
  values ('file', 'document', 'Score', v_a_sub, v_group, 'members', 'ready', 'club-resources', 'move/score.pdf', v_manager) returning id into v_file;
  insert into public.resources (node_kind, title, parent_id, subgroup_id, visibility, status, external_url, created_by) values ('link', 'Link', v_a, v_group, 'members', 'ready', 'https://example.org/x', v_manager) returning id into v_link;
  insert into public.resources (node_kind, title, visibility, status, created_by) values ('folder', 'Club', 'members', 'ready', v_exec) returning id into v_club;
  insert into public.resources (node_kind, title, visibility, status, created_by) values ('folder', 'Exec only', 'executives', 'ready', v_exec) returning id into v_exec_only;
  insert into public.resources (node_kind, title, subgroup_id, visibility, status, created_by) values ('folder', 'Archived', v_group, 'members', 'archived', v_manager) returning id into v_archived;

  -- A manager moves within their group: a folder with contents into another folder, and back to the top level.
  assert test.error_as(v_manager, format('select public.move_resource(%s, %s, null)', v_a_sub, v_b)) is null, 'manager moves a folder within their group';
  select * into r from public.resources where id = v_a_sub;
  assert r.parent_id = v_b, 'the folder now sits in B';
  assert (select parent_id from public.resources where id = v_file) = v_a_sub, 'its contents came with it';
  assert test.error_as(v_manager, format('select public.move_resource(%s, null, %s)', v_link, v_group)) is null, 'manager moves a link to the top level of their group';
  assert (select parent_id from public.resources where id = v_link) is null;

  -- Not across to another group, the club-wide space, or executives-only; not as a member; not by the other group's manager.
  assert test.error_as(v_manager, format('select public.move_resource(%s, null, %s)', v_link, v_other_group)) is not null, 'not to the top of another group';
  assert test.error_as(v_manager, format('select public.move_resource(%s, %s, null)', v_link, v_club)) is not null, 'not into a club-wide folder';
  assert test.error_as(v_manager, format('select public.move_resource(%s, null, null)', v_link)) is not null, 'not to the club-wide top level';
  assert test.error_as(v_manager, format('select public.move_resource(%s, %s, null)', v_link, v_exec_only)) is not null, 'not into an executives-only folder';
  assert test.error_as(v_member, format('select public.move_resource(%s, %s, null)', v_link, v_a)) is not null, 'a member cannot move';
  assert test.error_as(v_other_manager, format('select public.move_resource(%s, null, %s)', v_link, v_other_group)) is not null, 'another group''s manager cannot take it';

  -- Not into itself, its own subfolder, a file, or an archived folder; an archived item does not move.
  assert test.error_as(v_manager, format('select public.move_resource(%s, %s, null)', v_b, v_b)) is not null, 'not into itself';
  assert test.error_as(v_manager, format('select public.move_resource(%s, %s, null)', v_b, v_a_sub)) is not null, 'not into its own subfolder';
  assert test.error_as(v_manager, format('select public.move_resource(%s, %s, null)', v_link, v_file)) is not null, 'not into a file';
  assert test.error_as(v_manager, format('select public.move_resource(%s, %s, null)', v_link, v_archived)) is not null, 'not into an archived folder';
  assert test.error_as(v_manager, format('select public.move_resource(%s, %s, null)', v_archived, v_a)) is not null, 'an archived folder does not move';

  -- An executive moves a whole folder across spaces: the subtree takes the new space and visibility.
  assert test.error_as(v_exec, format('select public.move_resource(%s, %s, null)', v_b, v_exec_only)) is null, 'executive moves a group folder into an executives-only club folder';
  assert not exists (select 1 from public.resources where id in (v_b, v_a_sub, v_file) and (subgroup_id is not null or visibility <> 'executives')), 'the whole subtree followed';
  assert test.count_as(v_member, format('select count(*) from public.resources where id = %s', v_file)) = 0, 'members no longer see the moved file';
  assert test.error_as(v_exec, format('select public.move_resource(%s, null, %s)', v_b, v_group)) is null, 'and back to the top of the group, keeping its visibility';
  assert (select subgroup_id from public.resources where id = v_file) = v_group;

  -- Depth: three folder levels at most.
  insert into public.resources (node_kind, title, visibility, status, created_by) values ('folder', 'L1', 'members', 'ready', v_exec) returning id into v_lvl1;
  insert into public.resources (node_kind, title, parent_id, visibility, status, created_by) values ('folder', 'L2', v_lvl1, 'members', 'ready', v_exec) returning id into v_lvl2;
  insert into public.resources (node_kind, title, parent_id, visibility, status, created_by) values ('folder', 'L3', v_lvl2, 'members', 'ready', v_exec) returning id into v_lvl3;
  insert into public.resources (node_kind, title, visibility, status, created_by) values ('folder', 'Deep tree', 'members', 'ready', v_exec) returning id into v_tree;
  assert test.error_as(v_exec, format('select public.move_resource(%s, %s, null)', v_tree, v_lvl3)) is not null, 'a folder cannot go a fourth level deep';
  assert test.error_as(v_manager, format('select public.move_resource(%s, %s, null)', v_link, v_lvl3)) is not null, 'a group link cannot go into a club folder by a manager';
  -- (the executive may, and a link at level three is allowed)
  assert test.error_as(v_exec, format('select public.move_resource(%s, %s, null)', v_link, v_lvl3)) is null, 'a link fits at the third level';

  -- Deleting a folder with contents: executives only, files first.
  insert into public.resources (node_kind, title, parent_id, visibility, status, created_by) values ('folder', 'Tree sub', v_tree, 'members', 'ready', v_exec) returning id into v_tree_sub;
  insert into public.resources (node_kind, media_kind, title, parent_id, visibility, status, storage_bucket, storage_path, created_by)
  values ('file', 'document', 'Tree file', v_tree, 'members', 'ready', 'club-resources', 'move/tree1.pdf', v_exec) returning id into v_tree_file;
  insert into public.resources (node_kind, media_kind, title, parent_id, visibility, status, storage_bucket, storage_path, created_by)
  values ('file', 'document', 'Tree file 2', v_tree_sub, 'members', 'archived', 'club-resources', 'move/tree2.pdf', v_exec) returning id into v_tree_file2;
  insert into storage.objects (bucket_id, name, owner_id) values ('club-resources', 'move/tree1.pdf', null), ('club-resources', 'move/tree2.pdf', null);

  assert test.error_as(v_manager, format('select * from public.list_resource_tree_files(%s)', v_a)) is not null, 'a manager cannot list a tree for deletion';
  assert test.error_as(v_manager, format('select public.delete_resource_tree(%s)', v_a)) is not null, 'nor delete one';
  assert test.count_as(v_exec, format('select count(*) from public.list_resource_tree_files(%s)', v_tree)) = 2, 'both stored files of the tree are listed';
  assert test.error_as(v_exec, format('select public.delete_resource_tree(%s)', v_tree)) is not null, 'refused while its files are still stored';
  assert exists (select 1 from public.resources where id = v_tree_file), 'nothing was deleted';

  assert test.count_as(v_exec, 'with d as (delete from storage.objects where bucket_id = ''club-resources'' and name in (''move/tree1.pdf'', ''move/tree2.pdf'') returning 1) select count(*) from d') = 2, 'executive deletes the stored files';
  assert test.error_as(v_exec, format('select public.delete_resource_tree(%s)', v_tree)) is null, 'then the tree';
  assert not exists (select 1 from public.resources where id in (v_tree, v_tree_sub, v_tree_file, v_tree_file2)), 'every row of the tree is gone';
  assert exists (select 1 from public.resources where id = v_lvl1), 'other rows stay';

  -- A three-level tree goes in one call too.
  assert test.error_as(v_exec, format('select public.delete_resource_tree(%s)', v_lvl1)) is null, 'a tree three levels deep';
  assert not exists (select 1 from public.resources where id in (v_lvl1, v_lvl2, v_lvl3, v_link));
end $$;
rollback;
