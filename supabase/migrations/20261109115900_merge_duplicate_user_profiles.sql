-- Merge duplicate profile rows, and stop sign-up from ever making a second one.
-- Owner: backend. Must apply before 20261109120000_index_gaps.sql, which adds UNIQUE "user"(supabase_id)
-- and refuses to run while any auth account has more than one public."user" row (production does).
--
-- WHAT IT DOES
--   1. private.merge_duplicate_user_profiles() folds every auth account's extra profile rows into one
--      row, the "keeper", and deletes the rest. On a database with no duplicates (every fresh replay,
--      CI, the local stack) it changes nothing.
--   2. public.handle_new_user() (the auth.users sign-up trigger) inserts a profile row only if the
--      account has none, so a second trigger, a retry or a manual insert can no longer double it.
--
-- WHICH ROW IS KEPT. The row that carries the most of the account: one point each for admin_id,
-- teacher_id and student_id being set, plus one per student."linkedUser", teacher.linked_user and
-- user_student_pair row that points at it. Ties go to the lowest id (the oldest row, normally the one
-- the sign-up trigger made). The keeper then takes any role id or name it lacks from the other rows.
--
-- WHEN IT REFUSES. If two rows of one account hold DIFFERENT non-null admin_id, teacher_id or
-- student_id, the right answer is a human decision, so the whole migration fails (nothing changes)
-- and names the account's supabase_id and row ids. Run the read-only checks in
-- docs/schema/production_read_only_checks.sql (block 2a) first to see this in advance.
--
-- REFERENCES. Every single-column foreign key that points at public."user"(id) is found from the
-- catalog at run time, not from a fixed list, so tables that exist only in production are covered too.
-- Each is repointed from the removed rows to the keeper before anything is deleted. user_student_pair
-- is merged as a set (a parent linked to the same student from two rows keeps one link). The function
-- then checks that nothing still points at a removed row and fails if anything does, because several
-- of those keys are ON DELETE CASCADE (user_student_pair, link_attempt) and a delete would otherwise
-- silently drop parent links. Points are not involved: no points table references public."user".
--
-- Destructive element: deletes the duplicate profile rows, after their data and every reference has
-- moved to the keeper. Rollback: restore public."user" and the referencing rows from the pre-push
-- backup; there is no automatic reverse (which row was which is reported as a NOTICE per account).

create schema if not exists private;
revoke all on schema private from public;

create or replace function private.merge_duplicate_user_profiles()
returns table (supabase_id uuid, kept_user_id bigint, removed_user_ids bigint[])
language plpgsql
set search_path = ''
as $$
declare
  -- The merge map, one entry per removed row: account, keeper, removed row. Arrays rather than a
  -- temp table so plpgsql_check (supabase db lint) can see every relation the function uses.
  _sids uuid[];
  _keeps bigint[];
  _drops bigint[];
  _conflict text;
  _fk record;
  _left bigint;
begin
  -- No sign-up may add a row for an account while it is being merged.
  lock table public."user" in share row exclusive mode;

  with dup as (
    select u.supabase_id from public."user" u group by u.supabase_id having count(*) > 1
  ),
  scored as (
    select u.id, u.supabase_id,
           (u.admin_id is not null)::int + (u.teacher_id is not null)::int + (u.student_id is not null)::int
           + (select count(*) from public.student s where s."linkedUser" = u.id)
           + (select count(*) from public.teacher t where t.linked_user = u.id)
           + (select count(*) from public.user_student_pair p where p.user_id = u.id) as score
      from public."user" u join dup using (supabase_id)
  ),
  ranked as (
    select s.*, first_value(s.id) over (partition by s.supabase_id order by s.score desc, s.id) as keep_id
      from scored s
  )
  select array_agg(r.supabase_id order by r.id), array_agg(r.keep_id order by r.id), array_agg(r.id order by r.id)
    into _sids, _keeps, _drops
    from ranked r where r.id <> r.keep_id;

  if _drops is null then
    return;
  end if;

  -- Refuse accounts whose rows disagree on a role.
  select string_agg(format('%s (rows %s)', c.supabase_id, c.ids), '; ')
    into _conflict
    from (
      select u.supabase_id, array_agg(u.id order by u.id)::text as ids
        from public."user" u
       where u.supabase_id = any (_sids)
       group by u.supabase_id
      having count(distinct u.admin_id) > 1
          or count(distinct u.teacher_id) > 1
          or count(distinct u.student_id) > 1
    ) c;
  if _conflict is not null then
    raise exception 'duplicate profile rows hold different admin_id, teacher_id or student_id; merge by hand: %', _conflict;
  end if;

  -- The keeper takes any role id or name it lacks (lowest-id row that has one).
  update public."user" k
     set admin_id   = coalesce(k.admin_id,   o.admin_id),
         teacher_id = coalesce(k.teacher_id, o.teacher_id),
         student_id = coalesce(k.student_id, o.student_id),
         first_name = coalesce(k.first_name, o.first_name),
         last_name  = coalesce(k.last_name,  o.last_name)
    from (
      select m.keep_id,
             (array_agg(u.admin_id   order by u.id) filter (where u.admin_id   is not null))[1] as admin_id,
             (array_agg(u.teacher_id order by u.id) filter (where u.teacher_id is not null))[1] as teacher_id,
             (array_agg(u.student_id order by u.id) filter (where u.student_id is not null))[1] as student_id,
             (array_agg(u.first_name order by u.id) filter (where u.first_name is not null))[1] as first_name,
             (array_agg(u.last_name  order by u.id) filter (where u.last_name  is not null))[1] as last_name
        from unnest(_keeps, _drops) as m(keep_id, drop_id) join public."user" u on u.id = m.drop_id
       group by m.keep_id
    ) o
   where k.id = o.keep_id;

  -- Parent links: merge as a set, keeping the earliest link date.
  insert into public.user_student_pair (user_id, student_id, created_at)
  select m.keep_id, p.student_id, min(p.created_at)
    from public.user_student_pair p join unnest(_keeps, _drops) as m(keep_id, drop_id) on m.drop_id = p.user_id
   group by m.keep_id, p.student_id
  on conflict (user_id, student_id) do nothing;
  delete from public.user_student_pair p where p.user_id = any (_drops);

  -- Every other reference, wherever it lives.
  for _fk in
    select c.conrelid::regclass as tbl, a.attname as col
      from pg_catalog.pg_constraint c
      join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
     where c.contype = 'f'
       and c.confrelid = 'public."user"'::regclass
       and c.conrelid <> 'public."user"'::regclass
       and cardinality(c.conkey) = 1
  loop
    execute format('update %s t set %I = m.keep_id from unnest($1, $2) as m(keep_id, drop_id) where t.%I = m.drop_id',
                   _fk.tbl, _fk.col, _fk.col)
      using _keeps, _drops;
  end loop;

  -- Nothing may still point at a row about to be deleted.
  for _fk in
    select c.conrelid::regclass as tbl, a.attname as col
      from pg_catalog.pg_constraint c
      join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = any (c.conkey)
     where c.contype = 'f'
       and c.confrelid = 'public."user"'::regclass
       and c.conrelid <> 'public."user"'::regclass
  loop
    execute format('select count(*) from %s t where t.%I = any ($1)', _fk.tbl, _fk.col)
      into _left using _drops;
    if _left > 0 then
      raise exception '%.% still references % duplicate profile row(s); nothing was changed', _fk.tbl, _fk.col, _left;
    end if;
  end loop;

  delete from public."user" u where u.id = any (_drops);

  return query
    select m.supabase_id, m.keep_id, array_agg(m.drop_id order by m.drop_id)
      from unnest(_sids, _keeps, _drops) as m(supabase_id, keep_id, drop_id)
     group by m.supabase_id, m.keep_id
     order by m.supabase_id;
end;
$$;

revoke all on function private.merge_duplicate_user_profiles() from public, anon, authenticated, service_role;

-- Run it. One NOTICE per merged account (ids only).
do $$
declare
  _r record;
  _n integer := 0;
begin
  for _r in select * from private.merge_duplicate_user_profiles() loop
    _n := _n + 1;
    raise notice 'merged profile rows of %: kept %, removed %', _r.supabase_id, _r.kept_user_id, _r.removed_user_ids;
  end loop;
  raise notice 'duplicate profile merge: % account(s) merged', _n;
end;
$$;

-- Sign-up: one profile row per auth account, whatever fires this. NOT EXISTS rather than
-- ON CONFLICT so it works before 20261109120000 adds the unique index; that index then backs it.
-- CREATE OR REPLACE keeps the existing grants (supabase_auth_admin) and the trigger.
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  insert into public."user" (supabase_id)
  select new.id
   where not exists (select 1 from public."user" u where u.supabase_id = new.id);
  return new;
end;
$function$;
