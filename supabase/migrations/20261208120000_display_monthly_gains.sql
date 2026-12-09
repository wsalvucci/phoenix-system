-- Monthly gains on DISPLAY: gains only (product-owner ruling of 2026-12-08, recorded in
-- docs/DATA_DISCLOSURE.md as D10a; it narrows D10 for rises only).
--
-- display_cut gains two columns and one cohort kind. Its arguments, security definer,
-- search_path = '' and grants (service_role only) are unchanged. The return type changes, so the
-- function is dropped and recreated in one transaction.
--
--   month_points  points earned in this cohort's measure in the last 30 days (inside the timeframe),
--                 only when positive; otherwise null. Never negative.
--   rank_rise     how many places the student climbed in this cohort since 30 days ago, only when
--                 they climbed AND their earlier rank was itself published, i.e. inside the cut of the
--                 cohort as it stood 30 days ago (same shrink-only tie rule). Otherwise null. Since
--                 display_rank + rank_rise is the earlier rank, this keeps that sum inside a list that
--                 was already public: a climb from below the cut, a drop, no change and no standing a
--                 month ago are all null and look the same.
--   'month_gain'  a cohort ranked by points earned in the last 30 days, school-wide, with its own
--                 publication cut (§3.3 rules 1 and 6). Its rows carry null month_points and
--                 rank_rise; total_points is the 30-day figure.
--
-- Rows are still published only above the cut, so a gain is only ever shown for a student who is
-- already on that board.

drop function if exists public.display_cut(bigint, bigint, text, bigint, bigint, uuid);

create function public.display_cut(
  p_school_id bigint,
  p_timeframe_id bigint,
  p_cohort_kind text,
  p_cohort_id bigint,
  p_actor_user_id bigint default null,
  p_display_device_id uuid default null
)
returns table (
  display_rank integer, first_name text, last_name text, grade bigint, total_points bigint,
  month_points bigint, rank_rise integer
)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  _starts timestamptz;
  _ends timestamptz;
  _since timestamptz := now() - interval '30 days';
  _authorized boolean := false;
begin
  if p_cohort_kind not in ('overall', 'grade', 'point_group', 'student_group', 'month_gain') then
    raise exception 'Unknown cohort kind' using errcode = '22023';
  end if;

  if p_actor_user_id is not null then
    _authorized := public.is_staff_of_school(p_actor_user_id, p_school_id);
  elsif p_display_device_id is not null then
    -- Unrevoked AND its pairer still staff of the school (D17 condition 1).
    _authorized := public.display_device_live(p_display_device_id, p_school_id);
  end if;
  if not _authorized then
    return;
  end if;

  select t.starts_at, t.ends_at into _starts, _ends
  from public.school_timeframes t
  where t.id = p_timeframe_id and t.school_id = p_school_id;
  if _starts is null then
    return;
  end if;

  if p_cohort_kind = 'point_group' and not exists (
    select 1 from public.point_group pg
    where pg.id = p_cohort_id and pg.school_id = p_school_id and pg.ranked
  ) then
    return;
  end if;

  if p_cohort_kind = 'student_group' and not exists (
    select 1 from public.student_group sg
    where sg.id = p_cohort_id and sg.school_id = p_school_id and not sg.archived
      and (sg.timeframe_id is null or sg.timeframe_id = p_timeframe_id)
  ) then
    return;
  end if;

  return query
  with members as (
    select s.id, s.first_name, s.last_name, s.grade
    from public.student s
    where s.school_id = p_school_id
      and (p_cohort_kind <> 'grade' or s.grade = p_cohort_id)
      and (p_cohort_kind <> 'student_group' or exists (
        select 1 from public.student_group_pair sgp
        where sgp.student_id = s.id and sgp.student_group_id = p_cohort_id
      ))
  ),
  sums as (
    select m.id, m.first_name, m.last_name, m.grade,
      sum(sp.point_value)::bigint as total,
      coalesce(sum(sp.point_value) filter (where pe.date >= _since), 0)::bigint as recent,
      coalesce(sum(sp.point_value) filter (where pe.date < _since), 0)::bigint as earlier
    from members m
    join public.student_point sp on sp.student_id = m.id
    join public.point_event pe on pe.id = sp.point_event_id
    where pe.date >= _starts and pe.date <= _ends
      and (p_cohort_kind <> 'point_group' or pe.point_group_id = p_cohort_id)
    group by m.id, m.first_name, m.last_name, m.grade
  ),
  totals as (
    select s.*, case when p_cohort_kind = 'month_gain' then s.recent else s.total end as measure
    from sums s
  ),
  -- Standing 30 days ago in the same cohort: the same rule (positive totals only) on earlier points.
  earlier_ranked as (
    select t.id,
      rank() over (order by t.earlier desc)::integer as rnk,
      count(*) over (partition by t.earlier)::integer as band,
      count(*) over ()::bigint as cohort_size
    from totals t
    where t.earlier > 0 and p_cohort_kind <> 'month_gain'
  ),
  -- Only earlier ranks that were inside that earlier cut, so the derivable earlier rank was public.
  earlier_published as (
    select e.id, e.rnk from earlier_ranked e
    where e.rnk + e.band - 1 <= public.publication_cut(e.cohort_size)
  ),
  ranked as (
    select t.*,
      rank() over (order by t.measure desc)::integer as rnk,
      count(*) over (partition by t.measure)::integer as band,
      count(*) over ()::bigint as cohort_size
    from totals t
    where t.measure > 0
  )
  select r.rnk, r.first_name, r.last_name, r.grade, r.measure,
    case when p_cohort_kind <> 'month_gain' and r.recent > 0 then r.recent end,
    case when e.rnk > r.rnk then e.rnk - r.rnk end
  from ranked r
  left join earlier_published e on e.id = r.id
  -- Shrink-only ties: a row is published only if its whole tied band ends inside the cut.
  where r.rnk + r.band - 1 <= public.publication_cut(r.cohort_size)
  order by r.rnk, r.last_name, r.first_name;
end;
$$;

revoke all on function public.display_cut(bigint, bigint, text, bigint, bigint, uuid) from public, anon, authenticated;
grant execute on function public.display_cut(bigint, bigint, text, bigint, bigint, uuid) to service_role;
