-- display_cut monthly gains (migration 20261208120000): gains only, never a drop, and never an earlier
-- rank that was not itself published. Seed school 1, timeframe 1 (started 60 days ago); every seed score
-- is 3 days old. This test adds one Kindness event dated 40 days ago so 14 students had a standing a
-- month ago (earlier cohort 14, earlier cut 4):
--   Eli 15, Fay 14, Gus 13, Ada 12, Hana 11, Ivy 10, Jude 9, Kai 8, Lena 7, Milo 6, Nia 5, Omar 4, Pia 3, Cora 1.
-- Earlier overall ranks: Eli 1, Fay 2, Gus 3, Ada 4 (the earlier cut), ... Cora 14.
-- Now overall: Ada 112 (1), Ben 95 and Eli 95 (2), Fay 94 (4), Cora 91 (5), Dev 85, Gus 83, Hana 76, Ivy 70, Jude 64 (10).
begin;
create extension if not exists pgtap with schema extensions;
select plan(13);

create function pg_temp.uid(n integer) returns bigint language sql as $$
  select id from public."user" where supabase_id = ('00000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;

insert into public.point_event (id, template_id, student_group_id, date, name, max_input, point_group_id)
values (900, 1, 1, now() - interval '40 days', 'Kindness last month', 100, 1);
insert into public.student_point (student_id, point_event_id, point_value, input_score)
select v.sid, 900, v.pts, v.pts from (values
  (5, 15), (6, 14), (7, 13), (1, 12), (8, 11), (9, 10), (10, 9), (11, 8), (12, 7), (13, 6), (14, 5), (15, 4), (16, 3), (3, 1)
) v(sid, pts);

create temp table overall as
  select * from public.display_cut(1, 1, 'overall', null, pg_temp.uid(1));

select results_eq(
  $$ select display_rank, first_name, total_points, month_points, rank_rise from overall where first_name in ('Ada', 'Ben', 'Eli', 'Cora') order by display_rank, first_name $$,
  $$ values (1, 'Ada', 112::bigint, 100::bigint, 3), (2, 'Ben', 95::bigint, 95::bigint, null::integer),
            (2, 'Eli', 95::bigint, 80::bigint, null::integer), (5, 'Cora', 91::bigint, 90::bigint, null::integer) $$,
  'overall: Ada climbed from 4th (inside last month''s cut) and shows 3; Eli dropped, Ben had no standing, Cora climbed from 14th (below the cut): all null'
);
select is((select count(*) from overall where rank_rise is not null and display_rank + rank_rise > 4), 0::bigint,
  'display_rank + rank_rise never reaches below the earlier cut (4), so no unpublished earlier rank can be derived');
select is((select count(*) from overall where rank_rise is not null and rank_rise <= 0), 0::bigint, 'no zero or negative rank change is ever returned');
select is((select count(*) from overall where month_points is not null and month_points <= 0), 0::bigint, 'no zero or negative month points are returned');
select is((select count(*) from overall where rank_rise is not null), 1::bigint, 'only the climber from inside the earlier cut carries a rank change');

-- Point-group cohort: Kindness, measured inside the category. Kindness now: Fay 78, Ben 76, Dev 68,
-- Hana 63, Ada 62, ... Cora 46 (10th). Earlier Kindness ranks are the overall ones above (all Kindness).
select results_eq(
  $$ select first_name, display_rank, rank_rise from public.display_cut(1, 1, 'point_group', 1, pg_temp.uid(1)) where first_name in ('Fay', 'Ada', 'Cora') order by first_name $$,
  $$ values ('Ada', 5, null::integer), ('Cora', 10, null::integer), ('Fay', 1, 1) $$,
  'Kindness: Fay climbed from 2nd to 1st; Ada dropped and Cora climbed from below the cut, both null'
);

-- The month_gain cohort: ranked on the last 30 days only, with its own cut.
create temp table month_board as
  select * from public.display_cut(1, 1, 'month_gain', null, pg_temp.uid(1));
select results_eq(
  $$ select display_rank, first_name, total_points from month_board where display_rank <= 3 order by display_rank $$,
  $$ values (1, 'Ada', 100::bigint), (2, 'Ben', 95::bigint), (3, 'Cora', 90::bigint) $$,
  'month_gain: ranked on points earned in the last 30 days, ignoring the older event'
);
select is((select count(*) from month_board where month_points is not null or rank_rise is not null), 0::bigint,
  'month_gain rows carry no month_points or rank_rise');
select is((select count(*) from month_board), 9::bigint, 'month_gain applies the cut: the tie at 55 (Jude, Kai) is dropped whole');
select is((select count(*) from month_board where first_name in ('Mona', 'Nico', 'Leo', 'Kira')), 0::bigint,
  'month_gain publishes nobody below its cut');

-- Authorization is unchanged.
select is((select count(*) from public.display_cut(1, 1, 'month_gain', null, pg_temp.uid(2))), 0::bigint, 'admin of another school: no month_gain rows');
select is((select count(*) from public.display_cut(1, 1, 'month_gain', null, null, null)), 0::bigint, 'no actor: no month_gain rows');
select throws_ok(
  $$ select * from public.display_cut(1, 1, 'month_drop', null, null, null) $$,
  '22023', 'Unknown cohort kind', 'an unknown cohort kind is refused'
);

select * from finish();
rollback;
