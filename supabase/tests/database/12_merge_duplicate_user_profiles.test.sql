-- Duplicate profile merge and idempotent sign-up (migration 20261109115900).
-- Seed accounts: uid 1 admin (admin 1), 3 teacher (teacher 1 linked), 5 student (student 7 linked,
-- "user".student_id 7), 9 parent of student 7, 10 newcomer with no role.
-- Duplicates cannot exist after 20261109120000, so the test drops that unique index inside its own
-- transaction to rebuild the production situation, and restores it before the sign-up checks.
begin;
create extension if not exists pgtap with schema extensions;
select plan(24);

create function pg_temp.uid(n integer) returns uuid language sql as $$
  select ('00000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;
create function pg_temp.rows_of(n integer) returns bigint language sql as $$
  select count(*) from public."user" where supabase_id = pg_temp.uid(n)
$$;
create function pg_temp.row_of(n integer) returns bigint language sql as $$
  select id from public."user" where supabase_id = pg_temp.uid(n) order by id limit 1
$$;

select ok(not has_function_privilege('authenticated', 'private.merge_duplicate_user_profiles()', 'execute'),
  'authenticated cannot run the merge');
select ok(not has_function_privilege('service_role', 'private.merge_duplicate_user_profiles()', 'execute'),
  'service_role cannot run the merge');

drop index public.user_supabase_id_key;

-- ---------------------------------------------------------------------------------------------
-- No duplicates: nothing to do.
select is((select count(*) from private.merge_duplicate_user_profiles()), 0::bigint, 'no duplicates, no merge');

-- ---------------------------------------------------------------------------------------------
-- Rows that disagree on a role are refused, and nothing changes.
insert into public."user" (supabase_id, admin_id) values (pg_temp.uid(1), 2);
select throws_like('select * from private.merge_duplicate_user_profiles()',
  'duplicate profile rows hold different admin_id%', 'conflicting admin_id is refused');
select is(pg_temp.rows_of(1), 2::bigint, 'a refused merge leaves both rows');
delete from public."user" where supabase_id = pg_temp.uid(1) and admin_id = 2;

-- ---------------------------------------------------------------------------------------------
-- Build duplicates.
create temp table orig as
  select n, pg_temp.row_of(n) as id from unnest(array[3, 5, 9, 10]) as n;

-- Teacher and student: the extra row is bare, so the original (holding the links) is kept.
insert into public."user" (supabase_id) values (pg_temp.uid(3)), (pg_temp.uid(5));

-- Parent: the extra row has two parent links, one of them the same child, so it outranks the original.
with d as (insert into public."user" (supabase_id) values (pg_temp.uid(9)) returning id)
insert into public.user_student_pair (user_id, student_id) select d.id, s from d, unnest(array[7, 40]) as s;

-- Newcomer: the extra row holds the student link; the original has the name, a paired display and a
-- link attempt, which must move to the keeper.
with d as (insert into public."user" (supabase_id, student_id) values (pg_temp.uid(10), 39) returning id)
update public.student set "linkedUser" = d.id from d where public.student.id = 39;
insert into public.display_device (school_id, label, token_hash, paired_by_user_id, revoked_by_user_id)
  select 1, 'Merge test display', extensions.digest('merge-test', 'sha256'), id, id from orig where n = 10;
insert into public.link_attempt (user_id, purpose) select id, 'preview' from orig where n = 10;

create temp table dup as
  select u.supabase_id, max(u.id) as id from public."user" u
   where u.supabase_id in (select pg_temp.uid(n) from unnest(array[3, 5, 9, 10]) as n)
   group by u.supabase_id;

-- ---------------------------------------------------------------------------------------------
create temp table result as select * from private.merge_duplicate_user_profiles();
select is((select count(*) from result), 4::bigint, 'four accounts merged');

select is(pg_temp.rows_of(3), 1::bigint, 'teacher has one row');
select is(pg_temp.row_of(3), (select id from orig where n = 3), 'teacher keeps the linked original');
select is((select linked_user from public.teacher where id = 1), (select id from orig where n = 3), 'teacher link unchanged');

select is(pg_temp.rows_of(5), 1::bigint, 'student has one row');
select is(pg_temp.row_of(5), (select id from orig where n = 5), 'student keeps the linked original');
select is((select "linkedUser" from public.student where id = 7), (select id from orig where n = 5), 'student link unchanged');

select is(pg_temp.rows_of(9), 1::bigint, 'parent has one row');
select is(pg_temp.row_of(9), (select id from dup where supabase_id = pg_temp.uid(9)), 'parent keeps the row with more links');
select is((select array_agg(student_id order by student_id) from public.user_student_pair where user_id = pg_temp.row_of(9)),
  array[7, 40]::bigint[], 'parent links merged as a set');
select is((select first_name::text from public."user" where id = pg_temp.row_of(9)), 'Pat', 'parent keeper takes the name');

select is(pg_temp.rows_of(10), 1::bigint, 'newcomer has one row');
select is(pg_temp.row_of(10), (select id from dup where supabase_id = pg_temp.uid(10)), 'newcomer keeps the student-linked row');
select is((select student_id from public."user" where id = pg_temp.row_of(10)), 39::bigint, 'keeper student_id kept');
select is((select first_name::text from public."user" where id = pg_temp.row_of(10)), 'Nia', 'newcomer keeper takes the name');
select ok((select bool_and(paired_by_user_id = pg_temp.row_of(10) and revoked_by_user_id = pg_temp.row_of(10))
             from public.display_device where label = 'Merge test display'), 'display references moved to the keeper');
select is((select count(*) from public.link_attempt where user_id = pg_temp.row_of(10)), 1::bigint, 'link attempt moved, not cascaded away');

select is((select count(*) from private.merge_duplicate_user_profiles()), 0::bigint, 'a second run merges nothing');

-- ---------------------------------------------------------------------------------------------
-- Sign-up: one row per account, even with a second trigger calling handle_new_user.
create unique index user_supabase_id_key on public."user" (supabase_id);
create trigger zz_second_signup_trigger after insert on auth.users
  for each row execute function public.handle_new_user();
insert into auth.users (instance_id, id, aud, role, email, created_at, updated_at, raw_app_meta_data, raw_user_meta_data,
    confirmation_token, recovery_token, email_change_token_new, email_change, email_change_token_current, phone_change, phone_change_token, reauthentication_token)
  values ('00000000-0000-0000-0000-000000000000', pg_temp.uid(900), 'authenticated', 'authenticated', 'merge900@example.test',
    now(), now(), '{}', '{}', '', '', '', '', '', '', '', '');
select is(pg_temp.rows_of(900), 1::bigint, 'sign-up with two triggers makes one profile row');

select * from finish();
rollback;
