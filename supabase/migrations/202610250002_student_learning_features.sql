alter table public.profiles
  add column if not exists leaderboard_opt_in boolean not null default true;

create table if not exists public.achievement_catalog (
  achievement_key text primary key,
  title text not null,
  description text not null,
  category text not null,
  sort_order integer not null unique
);

insert into public.achievement_catalog (achievement_key, title, description, category, sort_order)
values
  ('first_steps', 'First Steps', 'Complete your first lesson.', 'Technical', 1),
  ('quiz_master', 'Quiz Master', 'Pass five course quizzes.', 'Technical', 2),
  ('consistent_learner', 'Consistent Learner', 'Learn on seven consecutive UTC days.', 'Special', 3),
  ('level_explorer', 'Level Explorer', 'Complete five levels in one course.', 'Technical', 4),
  ('skill_builder', 'Skill Builder', 'Complete every published level in a course.', 'Special', 5)
on conflict (achievement_key) do update
set title = excluded.title,
    description = excluded.description,
    category = excluded.category,
    sort_order = excluded.sort_order;

create table if not exists public.student_achievements (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  achievement_key text not null references public.achievement_catalog(achievement_key),
  earned_at timestamptz not null default now(),
  unique (student_id, achievement_key)
);

create table if not exists public.daily_quest_claims (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  quest_key text not null check (quest_key in ('complete_lesson', 'pass_quiz', 'revise_topic', 'complete_levels')),
  quest_date date not null,
  xp_reward integer not null check (xp_reward > 0),
  claimed_at timestamptz not null default now(),
  unique (student_id, quest_key, quest_date)
);

alter table public.achievement_catalog enable row level security;
alter table public.student_achievements enable row level security;
alter table public.daily_quest_claims enable row level security;

create policy "Authenticated users read achievement catalog" on public.achievement_catalog
  for select to authenticated using (true);
create policy "Students read own achievements" on public.student_achievements
  for select to authenticated using (student_id = (select auth.uid()) or public.is_admin());
create policy "Students read own daily quest claims" on public.daily_quest_claims
  for select to authenticated using (student_id = (select auth.uid()) or public.is_admin());

grant select on public.achievement_catalog, public.student_achievements, public.daily_quest_claims to authenticated;
grant update (leaderboard_opt_in) on public.profiles to authenticated;
revoke insert, update, delete on public.xp_transactions from public, anon, authenticated;
grant select on public.xp_transactions to authenticated;

create or replace function public.refresh_student_achievements(p_student_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from public.profiles where id = p_student_id and role = 'student') then
    return;
  end if;

  insert into public.student_achievements (student_id, achievement_key)
  select p_student_id, rules.achievement_key
  from (values
    ('first_steps'),
    ('quiz_master'),
    ('consistent_learner'),
    ('level_explorer'),
    ('skill_builder')
  ) as rules(achievement_key)
  where case rules.achievement_key
    when 'first_steps' then exists (
      select 1
      from public.lesson_progress lp
      join public.lessons l on l.id = lp.lesson_id
      join public.enrollments e on e.course_id = l.course_id
      where lp.student_id = p_student_id and lp.status = 'completed'
        and e.student_id = p_student_id and e.status = 'active'
    )
    when 'quiz_master' then (
      select count(distinct qa.quiz_id) >= 5
      from public.quiz_attempts qa
      where qa.student_id = p_student_id and qa.passed
    )
    when 'consistent_learner' then (
      select count(distinct (la.occurred_at at time zone 'UTC')::date) = 7
      from public.learning_activity la
      where la.student_id = p_student_id
        and (la.occurred_at at time zone 'UTC')::date between
          (now() at time zone 'UTC')::date - 6 and (now() at time zone 'UTC')::date
    )
    when 'level_explorer' then exists (
      select 1
      from public.enrollments e
      join public.lessons l on l.course_id = e.course_id and l.publication_status = 'published'
      join public.lesson_progress lp on lp.lesson_id = l.id and lp.student_id = p_student_id and lp.status = 'completed'
      where e.student_id = p_student_id and e.status = 'active'
      group by e.course_id
      having count(distinct l.id) >= 5
    )
    when 'skill_builder' then exists (
      select 1
      from public.enrollments e
      join public.lessons l on l.course_id = e.course_id and l.publication_status = 'published'
      where e.student_id = p_student_id and e.status = 'active'
      group by e.course_id
      having count(*) > 0 and bool_and(exists (
        select 1 from public.lesson_progress lp
        where lp.student_id = p_student_id and lp.lesson_id = l.id and lp.status = 'completed'
      ))
    )
    else false
  end
  on conflict (student_id, achievement_key) do nothing;
end;
$$;

revoke all on function public.refresh_student_achievements(uuid) from public, anon, authenticated;

create or replace function public.track_student_achievement_progress()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.refresh_student_achievements(new.student_id);
  return new;
end;
$$;

drop trigger if exists refresh_achievements_after_lesson_progress on public.lesson_progress;
create trigger refresh_achievements_after_lesson_progress
  after update of status on public.lesson_progress
  for each row
  when (new.status = 'completed' and old.status is distinct from new.status)
  execute function public.track_student_achievement_progress();

drop trigger if exists refresh_achievements_after_quiz_attempt on public.quiz_attempts;
create trigger refresh_achievements_after_quiz_attempt
  after insert on public.quiz_attempts
  for each row execute function public.track_student_achievement_progress();

drop trigger if exists refresh_achievements_after_learning_activity on public.learning_activity;
create trigger refresh_achievements_after_learning_activity
  after insert on public.learning_activity
  for each row execute function public.track_student_achievement_progress();

do $$
declare
  student_record record;
begin
  for student_record in select id from public.profiles where role = 'student'
  loop
    perform public.refresh_student_achievements(student_record.id);
  end loop;
end;
$$;

drop function if exists public.get_student_leaderboard();
drop function if exists public.get_student_leaderboard(text, uuid);

create function public.get_student_leaderboard(p_period text default 'all_time', p_course_id uuid default null)
returns table (
  rank_position bigint,
  display_name text,
  avatar_url text,
  total_xp bigint,
  badge_keys text[],
  is_current_user boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then raise exception 'Sign in to view the leaderboard'; end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and role = 'student') then
    raise exception 'The student leaderboard is available to students only';
  end if;
  if p_period is null or p_period not in ('weekly', 'all_time', 'course') then
    raise exception 'Choose a valid leaderboard period';
  end if;
  if p_period = 'course' and p_course_id is null then
    raise exception 'Choose a course for course-wise rankings';
  end if;
  if p_period = 'course' and not exists (
    select 1 from public.enrollments
    where student_id = auth.uid() and course_id = p_course_id and status = 'active'
  ) then
    raise exception 'Choose a course you are enrolled in';
  end if;

  return query
  with xp_totals as (
    select
      p.id as student_id,
      coalesce(nullif(btrim(p.display_name), ''), 'Learner') as student_name,
      p.avatar_url as student_avatar,
      coalesce(sum(x.amount), 0)::bigint as xp
    from public.profiles p
    left join public.xp_transactions x
      on x.student_id = p.id
      and (p_period <> 'weekly' or x.created_at >= (date_trunc('week', now() at time zone 'UTC') at time zone 'UTC'))
      and (
        p_period <> 'course'
        or exists (
          select 1
          from public.lessons lesson_ref
          where lesson_ref.id = x.reference_id
            and x.reason = 'lesson_completed'
            and lesson_ref.course_id = p_course_id
          union all
          select 1
          from public.quiz_attempts attempt_ref
          join public.quizzes quiz_ref on quiz_ref.id = attempt_ref.quiz_id
          join public.lessons quiz_lesson on quiz_lesson.id = quiz_ref.lesson_id
          where attempt_ref.id = x.reference_id
            and x.reason = 'quiz_passed'
            and quiz_lesson.course_id = p_course_id
          union all
          select 1
          from public.quizzes quiz_ref
          join public.lessons quiz_lesson on quiz_lesson.id = quiz_ref.lesson_id
          where quiz_ref.id = x.reference_id
            and x.reason = 'quiz_passed'
            and quiz_lesson.course_id = p_course_id
        )
      )
    where p.role = 'student' and p.leaderboard_opt_in
    group by p.id, p.display_name, p.avatar_url
  ),
  ranked as (
    select
      row_number() over (order by totals.xp desc, totals.student_name, totals.student_id) as rank_no,
      totals.student_id,
      totals.student_name,
      totals.student_avatar,
      totals.xp
    from xp_totals totals
  )
  select
    ranked.rank_no,
    ranked.student_name,
    ranked.student_avatar,
    ranked.xp,
    coalesce((
      select array_agg(ach.achievement_key order by catalog.sort_order)
      from public.student_achievements ach
      join public.achievement_catalog catalog on catalog.achievement_key = ach.achievement_key
      where ach.student_id = ranked.student_id
    ), array[]::text[]),
    ranked.student_id = auth.uid()
  from ranked
  where ranked.rank_no <= 10 or ranked.student_id = auth.uid()
  order by ranked.rank_no;
end;
$$;

revoke all on function public.get_student_leaderboard(text, uuid) from public, anon;
grant execute on function public.get_student_leaderboard(text, uuid) to authenticated;

create or replace function public.get_student_achievements()
returns table (
  achievement_key text,
  title text,
  description text,
  category text,
  earned_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    catalog.achievement_key,
    catalog.title,
    catalog.description,
    catalog.category,
    earned.earned_at
  from public.achievement_catalog catalog
  left join public.student_achievements earned
    on earned.achievement_key = catalog.achievement_key
    and earned.student_id = auth.uid()
  where auth.uid() is not null
    and exists (select 1 from public.profiles where id = auth.uid() and role = 'student')
  order by catalog.sort_order;
$$;

revoke all on function public.get_student_achievements() from public, anon;
grant execute on function public.get_student_achievements() to authenticated;

create or replace function public.get_daily_quests()
returns table (
  quest_key text,
  title text,
  description text,
  target_count integer,
  current_count integer,
  xp_reward integer,
  claimed boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  today_utc date := (now() at time zone 'UTC')::date;
begin
  if auth.uid() is null then raise exception 'Sign in to view daily quests'; end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and role = 'student') then
    raise exception 'Daily quests are available to students only';
  end if;

  return query
  with quest_definitions(quest_key, title, description, target_count, xp_reward, sort_order) as (
    values
      ('complete_lesson', 'Complete one lesson', 'Finish a lesson in one of your enrolled courses.', 1, 50, 1),
      ('pass_quiz', 'Pass one quiz', 'Pass a published quiz in an enrolled course.', 1, 50, 2),
      ('revise_topic', 'Revise a weak topic', 'Revisit a lesson whose quiz you have not passed.', 1, 75, 3),
      ('complete_levels', 'Complete two levels', 'Finish two different lessons in your enrolled courses today.', 2, 100, 4)
  ),
  quest_progress as (
    select
      definitions.*,
      case definitions.quest_key
        when 'complete_lesson' then (
          select count(distinct lp.lesson_id)::integer
          from public.lesson_progress lp
          join public.lessons lesson on lesson.id = lp.lesson_id and lesson.publication_status = 'published'
          join public.enrollments enrollment on enrollment.course_id = lesson.course_id
            and enrollment.student_id = auth.uid() and enrollment.status = 'active'
          where lp.student_id = auth.uid() and lp.status = 'completed'
            and lp.completed_at >= (today_utc::timestamp at time zone 'UTC')
            and lp.completed_at < ((today_utc + 1)::timestamp at time zone 'UTC')
        )
        when 'pass_quiz' then (
          select count(distinct qa.quiz_id)::integer
          from public.quiz_attempts qa
          join public.quizzes quiz on quiz.id = qa.quiz_id and quiz.published
          join public.lessons lesson on lesson.id = quiz.lesson_id and lesson.publication_status = 'published'
          join public.enrollments enrollment on enrollment.course_id = lesson.course_id
            and enrollment.student_id = auth.uid() and enrollment.status = 'active'
          where qa.student_id = auth.uid() and qa.passed
            and qa.submitted_at >= (today_utc::timestamp at time zone 'UTC')
            and qa.submitted_at < ((today_utc + 1)::timestamp at time zone 'UTC')
        )
        when 'revise_topic' then (
          select least(count(distinct activity.reference_id), 1)::integer
          from public.learning_activity activity
          join public.lessons lesson on lesson.id = activity.reference_id
            and lesson.publication_status = 'published'
          join public.enrollments enrollment on enrollment.course_id = lesson.course_id
            and enrollment.student_id = auth.uid() and enrollment.status = 'active'
          where activity.student_id = auth.uid()
            and activity.activity_type = 'lesson_started'
            and activity.occurred_at >= (today_utc::timestamp at time zone 'UTC')
            and activity.occurred_at < ((today_utc + 1)::timestamp at time zone 'UTC')
            and exists (
              select 1 from public.quizzes quiz
              join public.quiz_attempts attempt on attempt.quiz_id = quiz.id
              where quiz.lesson_id = lesson.id and attempt.student_id = auth.uid()
                and not attempt.passed and attempt.submitted_at >= now() - interval '90 days'
            )
        )
        when 'complete_levels' then (
          select count(distinct lp.lesson_id)::integer
          from public.lesson_progress lp
          join public.lessons lesson on lesson.id = lp.lesson_id and lesson.publication_status = 'published'
          join public.enrollments enrollment on enrollment.course_id = lesson.course_id
            and enrollment.student_id = auth.uid() and enrollment.status = 'active'
          where lp.student_id = auth.uid() and lp.status = 'completed'
            and lp.completed_at >= (today_utc::timestamp at time zone 'UTC')
            and lp.completed_at < ((today_utc + 1)::timestamp at time zone 'UTC')
        )
      end as progress
    from quest_definitions definitions
  )
  select
    progress.quest_key,
    progress.title,
    progress.description,
    progress.target_count,
    coalesce(progress.progress, 0),
    progress.xp_reward,
    exists (
      select 1 from public.daily_quest_claims claim
      where claim.student_id = auth.uid()
        and claim.quest_key = progress.quest_key
        and claim.quest_date = today_utc
    )
  from quest_progress progress
  order by progress.sort_order;
end;
$$;

revoke all on function public.get_daily_quests() from public, anon;
grant execute on function public.get_daily_quests() to authenticated;

create or replace function public.claim_daily_quest(p_quest_key text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  today_utc date := (now() at time zone 'UTC')::date;
  reward integer;
  claim_id uuid;
  eligible boolean := false;
begin
  if auth.uid() is null then raise exception 'Sign in to claim a daily quest'; end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and role = 'student') then
    raise exception 'Daily quests are available to students only';
  end if;

  case p_quest_key
    when 'complete_lesson' then
      reward := 50;
      select exists (
        select 1 from public.lesson_progress lp
        join public.lessons lesson on lesson.id = lp.lesson_id and lesson.publication_status = 'published'
        join public.enrollments enrollment on enrollment.course_id = lesson.course_id
          and enrollment.student_id = auth.uid() and enrollment.status = 'active'
        where lp.student_id = auth.uid() and lp.status = 'completed'
          and lp.completed_at >= (today_utc::timestamp at time zone 'UTC')
          and lp.completed_at < ((today_utc + 1)::timestamp at time zone 'UTC')
      ) into eligible;
    when 'pass_quiz' then
      reward := 50;
      select exists (
        select 1 from public.quiz_attempts qa
        join public.quizzes quiz on quiz.id = qa.quiz_id and quiz.published
        join public.lessons lesson on lesson.id = quiz.lesson_id and lesson.publication_status = 'published'
        join public.enrollments enrollment on enrollment.course_id = lesson.course_id
          and enrollment.student_id = auth.uid() and enrollment.status = 'active'
        where qa.student_id = auth.uid() and qa.passed
          and qa.submitted_at >= (today_utc::timestamp at time zone 'UTC')
          and qa.submitted_at < ((today_utc + 1)::timestamp at time zone 'UTC')
      ) into eligible;
    when 'revise_topic' then
      reward := 75;
      select exists (
        select 1 from public.learning_activity activity
        join public.lessons lesson on lesson.id = activity.reference_id
          and lesson.publication_status = 'published'
        join public.enrollments enrollment on enrollment.course_id = lesson.course_id
          and enrollment.student_id = auth.uid() and enrollment.status = 'active'
        where activity.student_id = auth.uid()
          and activity.activity_type = 'lesson_started'
          and activity.occurred_at >= (today_utc::timestamp at time zone 'UTC')
          and activity.occurred_at < ((today_utc + 1)::timestamp at time zone 'UTC')
          and exists (
            select 1 from public.quizzes quiz
            join public.quiz_attempts attempt on attempt.quiz_id = quiz.id
            where quiz.lesson_id = lesson.id and attempt.student_id = auth.uid()
              and not attempt.passed and attempt.submitted_at >= now() - interval '90 days'
          )
      ) into eligible;
    when 'complete_levels' then
      reward := 100;
      select count(distinct lp.lesson_id) >= 2 into eligible
      from public.lesson_progress lp
      join public.lessons lesson on lesson.id = lp.lesson_id and lesson.publication_status = 'published'
      join public.enrollments enrollment on enrollment.course_id = lesson.course_id
        and enrollment.student_id = auth.uid() and enrollment.status = 'active'
      where lp.student_id = auth.uid() and lp.status = 'completed'
        and lp.completed_at >= (today_utc::timestamp at time zone 'UTC')
        and lp.completed_at < ((today_utc + 1)::timestamp at time zone 'UTC');
    else
      raise exception 'Choose a valid daily quest';
  end case;

  if not coalesce(eligible, false) then
    raise exception 'Complete the verified quest activity before claiming its reward';
  end if;

  insert into public.daily_quest_claims (student_id, quest_key, quest_date, xp_reward)
  values (auth.uid(), p_quest_key, today_utc, reward)
  on conflict (student_id, quest_key, quest_date) do nothing
  returning id into claim_id;
  if claim_id is null then raise exception 'This daily quest reward has already been claimed'; end if;

  insert into public.xp_transactions (student_id, amount, reason, reference_id)
  values (auth.uid(), reward, 'daily_quest_completed', claim_id);

  return reward;
end;
$$;

revoke all on function public.claim_daily_quest(text) from public, anon;
grant execute on function public.claim_daily_quest(text) to authenticated;

create or replace function public.submit_quiz(p_quiz_id uuid, p_answers jsonb)
returns public.quiz_attempts
language plpgsql
security definer
set search_path = ''
as $$
declare
  quiz_record public.quizzes;
  total_questions integer;
  correct integer;
  attempt_no integer;
  result public.quiz_attempts;
begin
  if auth.uid() is null then raise exception 'Sign in to submit this quiz'; end if;
  select * into quiz_record from public.quizzes where id = p_quiz_id and published;
  if quiz_record.id is null then raise exception 'Quiz is unavailable'; end if;
  if not exists (
    select 1 from public.lessons l
    join public.enrollments e on e.course_id = l.course_id
    where l.id = quiz_record.lesson_id and e.student_id = auth.uid() and e.status = 'active'
  ) then raise exception 'Enroll in this course before taking the quiz'; end if;

  select count(*) into total_questions from public.quiz_questions where quiz_id = p_quiz_id;
  if total_questions = 0 then raise exception 'This quiz has no questions'; end if;
  if jsonb_typeof(p_answers) <> 'object' then raise exception 'Answers must be a JSON object'; end if;

  select count(*) into correct
  from public.quiz_questions question
  join public.quiz_answer_keys answer_key on answer_key.question_id = question.id
  where question.quiz_id = p_quiz_id
    and p_answers -> question.id::text = answer_key.correct_answer;

  select coalesce(max(attempt_number), 0) + 1 into attempt_no
  from public.quiz_attempts where student_id = auth.uid() and quiz_id = p_quiz_id;
  if quiz_record.attempt_limit is not null and attempt_no > quiz_record.attempt_limit then
    raise exception 'You have reached the attempt limit for this quiz';
  end if;

  insert into public.quiz_attempts (
    student_id, quiz_id, attempt_number, answers, score, percentage, correct_count, passed, submitted_at
  ) values (
    auth.uid(), p_quiz_id, attempt_no, p_answers, correct,
    round((correct::numeric / total_questions) * 100, 2), correct,
    (correct::numeric / total_questions) * 100 >= quiz_record.passing_percentage, now()
  ) returning * into result;

  insert into public.learning_activity (student_id, activity_type, reference_id)
  values (auth.uid(), 'quiz_submitted', p_quiz_id);
  if result.passed and not exists (
    select 1
    from public.xp_transactions earned
    where earned.student_id = auth.uid()
      and earned.reason = 'quiz_passed'
      and (
        earned.reference_id = p_quiz_id
        or exists (
          select 1 from public.quiz_attempts old_attempt
          where old_attempt.id = earned.reference_id and old_attempt.quiz_id = p_quiz_id
        )
      )
  ) then
    insert into public.xp_transactions (student_id, amount, reason, reference_id)
    values (auth.uid(), 15, 'quiz_passed', p_quiz_id)
    on conflict (student_id, reason, reference_id) do nothing;
  end if;
  return result;
end;
$$;

revoke all on function public.submit_quiz(uuid, jsonb) from public, anon;
grant execute on function public.submit_quiz(uuid, jsonb) to authenticated;
