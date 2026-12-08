create or replace function public.get_student_leaderboard()
returns table (
  rank_position bigint,
  display_name text,
  total_xp bigint,
  is_current_user boolean
)
language sql
stable
security definer
set search_path = public
as $$
  with student_totals as (
    select
      p.id as student_id,
      coalesce(nullif(trim(p.display_name), ''), 'Learner') as student_name,
      coalesce(sum(x.amount), 0)::bigint as xp
    from public.profiles p
    left join public.xp_transactions x on x.student_id = p.id
    where p.role = 'student'
    group by p.id, p.display_name
  ),
  ranked_students as (
    select
      row_number() over (order by st.xp desc, st.student_name, st.student_id) as rank_position,
      st.student_id,
      st.student_name,
      st.xp
    from student_totals st
  )
  select
    rs.rank_position,
    rs.student_name,
    rs.xp,
    rs.student_id = auth.uid()
  from ranked_students rs
  where rs.rank_position <= 10 or rs.student_id = auth.uid()
  order by rs.rank_position;
$$;

revoke all on function public.get_student_leaderboard() from public, anon;
grant execute on function public.get_student_leaderboard() to authenticated;
