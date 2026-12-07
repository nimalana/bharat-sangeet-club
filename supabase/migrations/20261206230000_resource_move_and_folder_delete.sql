-- Resources: move an item to another folder (or to the top level of a space), and delete a folder together with
-- everything inside it.
--
-- Before this file:
--   * Nothing in the portal could move an item. A plain UPDATE of parent_id worked only inside one space with one
--     visibility, because validate_resource_hierarchy checks each row against its parent and its descendants, so moving
--     a folder with contents to another group or audience could never pass row by row.
--   * Only an empty folder could be deleted (parent_id is "on delete restrict"), so clearing out a folder meant opening
--     every subfolder and deleting each file one by one.
--
-- move_resource(p_resource_id, p_new_parent_id, p_subgroup_id)
--   Moves one item and everything under it. With a parent the item takes that folder's space and visibility; with no
--   parent it goes to the top level of the space p_subgroup_id (null = club-wide) and keeps its visibility. The person
--   must be able to manage both the item and the destination (private.can_manage_resource), so a group manager moves
--   only between folders of groups they manage, and only executives move anything into or out of the club-wide space or
--   an executives-only folder. Archived and unfinished items stay where they are, and nothing moves into an archived
--   folder. The subtree's space and visibility are written first with the hierarchy trigger stood down (as
--   set_resource_visibility does), then parent_id is written with the trigger on, so the depth, cycle and
--   "parent is a folder" checks of validate_resource_hierarchy still decide whether the move is allowed.
--
-- list_resource_tree_files(p_resource_id) and delete_resource_tree(p_resource_id)
--   Permanent delete stays with executives (20261127043000). The storage policies allow a file to be deleted only while
--   its row exists, so the portal first lists the stored files of the subtree, deletes them, then deletes the rows.
--   delete_resource_tree refuses while any of those files is still in storage, so a failed file delete can never leave
--   an object behind with no row to authorise removing it later. Rows go deepest first (parent_id restricts).
--   An unfinished upload is still discarded through the plain delete that managers may use.

create or replace function public.move_resource(p_resource_id bigint, p_new_parent_id bigint default null, p_subgroup_id bigint default null)
returns integer
language plpgsql security definer set search_path = '' as $$
declare
  target public.resources;
  destination public.resources;
  new_subgroup bigint;
  new_visibility public.archive_visibility;
  changed integer := 0;
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in required' using errcode = '42501';
  end if;
  select * into target from public.resources where id = p_resource_id for update;
  if not found then
    raise exception 'Resource not found' using errcode = 'P0002';
  end if;
  if not private.can_manage_resource(target.subgroup_id, target.visibility) then
    raise exception 'You do not have permission to move this resource' using errcode = '42501';
  end if;
  if target.status <> 'ready' then
    raise exception 'Only items in the library can be moved. Restore it first, or finish the upload.' using errcode = '22023';
  end if;

  if p_new_parent_id is null then
    new_subgroup := p_subgroup_id;
    new_visibility := target.visibility;
  else
    if p_new_parent_id = target.id then
      raise exception 'A folder cannot be moved into itself' using errcode = '22023';
    end if;
    select * into destination from public.resources where id = p_new_parent_id for share;
    if not found then
      raise exception 'The destination folder was not found' using errcode = 'P0002';
    end if;
    if destination.node_kind <> 'folder' then
      raise exception 'Items can only be moved into a folder' using errcode = '22023';
    end if;
    if destination.status <> 'ready' then
      raise exception 'Items cannot be moved into an archived folder' using errcode = '22023';
    end if;
    new_subgroup := destination.subgroup_id;
    new_visibility := destination.visibility;
  end if;

  if not private.can_manage_resource(new_subgroup, new_visibility) then
    raise exception 'You do not have permission to add to that folder' using errcode = '42501';
  end if;
  if target.parent_id is not distinct from p_new_parent_id
     and target.subgroup_id is not distinct from new_subgroup then
    return 0;
  end if;

  -- The whole subtree takes the destination's space and visibility (the trigger would refuse it row by row).
  if target.subgroup_id is distinct from new_subgroup or target.visibility <> new_visibility then
    perform set_config('app.resource_subtree_update', 'on', true);
    with recursive tree(id) as (
      select target.id
      union all
      select child.id from public.resources child join tree on child.parent_id = tree.id
    )
    update public.resources resource
    set subgroup_id = new_subgroup, visibility = new_visibility, updated_at = now()
    from tree
    where resource.id = tree.id;
    get diagnostics changed = row_count;
    perform set_config('app.resource_subtree_update', 'off', true);
  end if;

  -- With the trigger on: depth, cycles and the parent's kind are checked here.
  update public.resources
  set parent_id = p_new_parent_id, updated_at = now()
  where id = target.id;
  return greatest(changed, 1);
end;
$$;

create or replace function public.list_resource_tree_files(p_resource_id bigint)
returns table (id bigint, storage_bucket text, storage_path text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null or not (select private.is_executive()) then
    raise exception 'Only executives can permanently delete resources' using errcode = '42501';
  end if;
  return query
  with recursive tree(id) as (
    select resource.id from public.resources resource where resource.id = p_resource_id
    union all
    select child.id from public.resources child join tree on child.parent_id = tree.id
  )
  select resource.id, resource.storage_bucket, resource.storage_path
  from public.resources resource
  join tree on tree.id = resource.id
  where resource.node_kind = 'file' and resource.storage_path is not null and resource.storage_bucket is not null
  order by resource.id;
end;
$$;

create or replace function public.delete_resource_tree(p_resource_id bigint)
returns integer
language plpgsql security definer set search_path = '' as $$
declare
  target public.resources;
  deleted integer := 0;
  step integer;
  level_ids bigint[];
begin
  if (select auth.uid()) is null or not (select private.is_executive()) then
    raise exception 'Only executives can permanently delete resources' using errcode = '42501';
  end if;
  select * into target from public.resources where id = p_resource_id for update;
  if not found then
    raise exception 'Resource not found' using errcode = 'P0002';
  end if;

  create temporary table if not exists pg_temp.resource_tree_delete (id bigint primary key, depth integer not null) on commit drop;
  truncate pg_temp.resource_tree_delete;
  insert into pg_temp.resource_tree_delete (id, depth)
  with recursive tree(id, depth) as (
    select target.id, 0
    union all
    select child.id, tree.depth + 1 from public.resources child join tree on child.parent_id = tree.id
  )
  select tree.id, tree.depth from tree;

  -- Lock the subtree so nothing is added to it or moved into it while it is deleted.
  perform 1 from public.resources resource join pg_temp.resource_tree_delete tree on tree.id = resource.id for update of resource;

  if exists (
    select 1
    from public.resources resource
    join pg_temp.resource_tree_delete tree on tree.id = resource.id
    join storage.objects object on object.bucket_id = resource.storage_bucket and object.name = resource.storage_path
    where resource.node_kind = 'file'
  ) then
    raise exception 'Some files inside are still stored. Delete the files first, then try again.' using errcode = '55000';
  end if;

  for step in select distinct depth from pg_temp.resource_tree_delete order by depth desc loop
    select array_agg(id) into level_ids from pg_temp.resource_tree_delete where depth = step;
    delete from public.resources where id = any(level_ids);
    deleted := deleted + coalesce(array_length(level_ids, 1), 0);
  end loop;
  return deleted;
end;
$$;

comment on function public.move_resource(bigint, bigint, bigint) is
  'Moves a ready item and its subtree into a folder (taking its space and visibility) or to the top level of a space. The caller must manage both ends.';
comment on function public.list_resource_tree_files(bigint) is
  'Executives: the stored files of an item and everything under it, to delete before delete_resource_tree.';
comment on function public.delete_resource_tree(bigint) is
  'Executives: deletes an item and everything under it, deepest first. Refuses while any file of the subtree is still in storage.';

revoke all on function public.move_resource(bigint, bigint, bigint) from public, anon;
revoke all on function public.list_resource_tree_files(bigint) from public, anon;
revoke all on function public.delete_resource_tree(bigint) from public, anon;
grant execute on function public.move_resource(bigint, bigint, bigint) to authenticated;
grant execute on function public.list_resource_tree_files(bigint) to authenticated;
grant execute on function public.delete_resource_tree(bigint) to authenticated;
