-- display_cut monthly gains (migration 20261208120000): gains only, never a drop or an earlier rank.
-- Seed school 1, timeframe 1 (started 60 days ago). Every seed score is 3 days old. This test adds one
-- event dated 40 days ago that gives a few students earlier points, so they had a standing a month ago:
--   Cora (id 3) 6, Lena (12) 5, Milo (13) 4, Nia (14) 3, Omar (15) 2, Ada (1) 1.
-- Earlier ranks: Cora 1, Lena 2, Milo 3, Nia 4, Omar 5, Ada 6.
-- Now: Ada 101 (rank 1, climbed 5), Cora 96 (rank 2, dropped 1), Ben 95 (rank 3, no earlier standing).
begin;
create extension if not exists pgtap with schema extensions;
select plan(12);

create function pg_temp.uid(n integer) returns bigint language sql as $$
  select id from public."user" where supabase_id = ('00000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;

insert into public.point_event (id, template_id, student_group_id, date, name, max_input, point_group_id)
values (900, 1, 1, now() - interval '40 days', 'Kindness last month', 100, 1);
insert into public.student_point (student_id, point_event_id, point_value, input_score) values
  (3, 900, 6, 6), (12, 900, 5, 5), (13, 900, 4, 4), (14, 900, 3, 3), (15, 900, 2, 2), (1, 900, 1, 1);

create temp table overall as
  select * from public.display_cut(1, 1, 'overall', null, pg_temp.uid(1));

select results_eq(
  $$ select display_rank, first_name, total_points, month_points, rank_rise from overall where first_name in ('Ada', 'Cora', 'Ben') order by display_rank $$,
  $$ values (1, 'Ada', 101::bigint, 100::bigint, 5), (2, 'Cora', 96::bigint, 90::bigint, null::integer), (3, 'Ben', 95::bigint, 95::bigint, null::integer) $$,
  'overall: Ada climbed 5 and shows it; Cora dropped and Ben had no standing, both null; month points are the last 30 days'
);
select is((select count(*) from overall where rank_rise is not null and rank_rise <= 0), 0::bigint, 'no zero or negative rank change is ever returned');
select is((select count(*) from overall where month_points is not null and month_points <= 0), 0::bigint, 'no zero or negative month points are returned');
select is((select count(*) from overall where rank_rise is not null), 1::bigint, 'only the climber carries a rank change');

-- Point-group cohort: Kindness, measured inside the category. Kindness now: Ben 76, Dev 68, Fay 64,
-- Hana 52, then Ada and Cora tied at 51 (rank 5). Earlier Kindness ranks are the same six as above.
select results_eq(
  $$ select first_name, display_rank, rank_rise from public.display_cut(1, 1, 'point_group', 1, pg_temp.uid(1)) where first_name in ('Ada', 'Cora') order by first_name $$,
  $$ values ('Ada', 5, 1), ('Cora', 5, null::integer) $$,
  'Kindness: Ada climbed from 6th to 5th within the category; Cora fell from 1st and shows nothing'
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
