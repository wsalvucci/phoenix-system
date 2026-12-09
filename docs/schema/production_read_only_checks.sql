-- Read-only checks for the product owner to run on PRODUCTION (Supabase dashboard > SQL editor).
-- Each block is a SELECT inside a READ ONLY transaction: it cannot change anything. Paste one block at a
-- time and send the result (counts, or the id columns only; no names) to backend.
-- Written 2026-11-09 for v2.1.0 and the agent/backend-wave3 migrations.


-- 1. Student teaching assistants who lost access in v2.1.0 -----------------------------------------
-- v2.1.0 checks a teaching assistant against the signed-in account's own student, which the web app
-- links through student."linkedUser". An account linked only the mobile way ("user".student_id) without
-- that link is no longer recognized as the assistant. Expected: zero rows. Each row is one assistant
-- seat that stopped working; the fix is to link the account on the web (or backend backfills
-- student."linkedUser" after the owner approves it).
begin transaction read only;
select ta.id          as teaching_assistant_id,
       ta.group_id,
       ta.full_access,
       s.id           as student_id,
       s.school_id,
       u.id           as mobile_linked_user_id,
       s."linkedUser" as web_linked_user_id
  from public.teaching_assistant ta
  join public.student s on s.id = ta.student_id
  join public."user" u on u.student_id = s.id
 where s."linkedUser" is distinct from u.id
 order by s.school_id, ta.group_id, s.id;
rollback;


-- 2. Duplicate profile rows (must be zero before 20261109120000_index_gaps.sql applies) ------------
-- 20261109115900_merge_duplicate_user_profiles.sql merges them; 2a shows what it will do, 2b and 2c
-- show where they came from and what points at them.
begin transaction read only;
select supabase_id, count(*) as rows, array_agg(id order by id) as user_ids
  from public."user"
 group by supabase_id
having count(*) > 1;
rollback;

-- 2a. Duplicate profile rows in detail. Any account whose rows show DIFFERENT non-null admin_id,
-- teacher_id or student_id makes the merge migration refuse; send those ids to backend first.
-- Ids, timestamps and counts only; no names.
-- Every row of every duplicated account, with what it holds and what points at it.
begin transaction read only;
with dup as (
  select supabase_id from public."user" group by supabase_id having count(*) > 1
)
select u.supabase_id,
       u.id                                   as user_id,
       u.created_at                           as profile_created_at,
       au.created_at                          as auth_created_at,
       u.admin_id, u.teacher_id, u.student_id,
       (u.first_name is not null)             as has_name,
       (select count(*) from public.student s where s."linkedUser" = u.id)           as students_linked,
       (select count(*) from public.teacher t where t.linked_user = u.id)            as teachers_linked,
       (select count(*) from public.user_student_pair p where p.user_id = u.id)      as parent_links,
       (select count(*) from public.link_attempt a where a.user_id = u.id)           as link_attempts
  from public."user" u
  join dup using (supabase_id)
  left join auth.users au on au.id = u.supabase_id
 order by u.supabase_id, u.id;
rollback;

-- 2b. Every trigger on auth.users. Expected: one row, on_auth_user_created -> handle_new_user.
begin transaction read only;
select t.tgname, p.proname as function_name, t.tgenabled
  from pg_trigger t join pg_proc p on p.oid = t.tgfoid
 where t.tgrelid = 'auth.users'::regclass and not t.tgisinternal;
rollback;

-- 2c. Every foreign key that points at public."user" (production may have some the repo lacks).
begin transaction read only;
select conrelid::regclass as table_name, a.attname as column_name, confdeltype as on_delete
  from pg_constraint c
  join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
 where c.contype = 'f' and c.confrelid = 'public."user"'::regclass
 order by 1, 2;
rollback;


-- 3. Mixed-school pairs that already exist (20261109120100_same_school_pairs.sql only stops new ones) --
-- Expected: zero rows. Any row is a link between two schools created before the guard existed.
begin transaction read only;
select 'student_group_pair' as pair_table, x.student_id as a_id, x.student_group_id as b_id, s.school_id as a_school, g.school_id as b_school
  from public.student_group_pair x join public.student s on s.id = x.student_id join public.student_group g on g.id = x.student_group_id
 where g.school_id <> s.school_id
union all
select 'student_group_leaders', x.student_id, x.group_id, s.school_id, g.school_id
  from public.student_group_leaders x join public.student s on s.id = x.student_id join public.student_group g on g.id = x.group_id
 where g.school_id <> s.school_id
union all
select 'teaching_assistant', x.student_id, x.group_id, s.school_id, g.school_id
  from public.teaching_assistant x join public.student s on s.id = x.student_id join public.student_group g on g.id = x.group_id
 where g.school_id <> s.school_id
union all
select 'teacher_student_group_pair', x.teacher_id, x.group_id, t.school_id, g.school_id
  from public.teacher_student_group_pair x join public.teacher t on t.id = x.teacher_id join public.student_group g on g.id = x.group_id
 where g.school_id <> t.school_id
union all
select 'ranking_group_pair', x.ranking_group_id, x.student_group_id, r.school_id, g.school_id
  from public.ranking_group_pair x join public.ranking_group r on r.id = x.ranking_group_id join public.student_group g on g.id = x.student_group_id
 where g.school_id <> r.school_id
union all
select 'teacher_ranking_group_pair', x.teacher_id, x.ranking_group_id, t.school_id, r.school_id
  from public.teacher_ranking_group_pair x join public.teacher t on t.id = x.teacher_id join public.ranking_group r on r.id = x.ranking_group_id
 where r.school_id <> t.school_id
union all
select 'point_event', e.id, e.point_group_id, g.school_id, p.school_id
  from public.point_event e join public.student_group g on g.id = e.student_group_id join public.point_group p on p.id = e.point_group_id
 where p.school_id <> g.school_id
union all
select 'student_point', sp.student_id, sp.point_event_id, s.school_id, g.school_id
  from public.student_point sp join public.student s on s.id = sp.student_id
  join public.point_event e on e.id = sp.point_event_id join public.student_group g on g.id = e.student_group_id
 where g.school_id <> s.school_id
union all
select 'shared_point', x.student_point_id, x.shared_group_id, s.school_id, g.school_id
  from public.shared_point x join public.student_point sp on sp.id = x.student_point_id
  join public.student s on s.id = sp.student_id join public.student_group g on g.id = x.shared_group_id
 where g.school_id <> s.school_id;
rollback;


-- 4. Groups with no school (the same-school guard treats them as "unknown" and allows them) --------
begin transaction read only;
select count(*) as groups_without_school from public.student_group where school_id is null;
rollback;
