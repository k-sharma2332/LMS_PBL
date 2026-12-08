# SkillQuest AI

SkillQuest AI is a responsive React and TypeScript learning platform using Supabase for identity, course data, enrollments, lesson progress, notes, bookmarks, quiz results, and learning activity.

## Run locally

```sh
npm install
npm run dev
```

## Install as an app

SkillQuest can be installed from a supported browser as a Progressive Web App (PWA). For local testing, use `localhost`; for a deployed site, use HTTPS. In Chrome or Edge, interact with the page and keep it open for at least 30 seconds before using **Install app** in the site header or the browser menu. This adds the site as an app; it does not download an `.exe` installer. On iPhone or iPad, open the site in Safari, tap **Share**, then choose **Add to Home Screen**. The app shell and static assets are cached for loading the interface offline; signing in and loading courses or learning data still require an internet connection.

## Deploy on Netlify

You can deploy without GitHub by creating a root `.env` file with `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY`, running `npm run build`, then signing in to Netlify and choosing **Add new site → Deploy manually** to upload the generated `dist` folder. Use the Supabase project's public anon/publishable key; never use the service-role key.

If you later connect a GitHub repository, Netlify reads `netlify.toml` to build with `npm run build` and publish `dist`; add the two `VITE_SUPABASE_*` values in the Netlify site environment-variable settings before deploying.

In Supabase **Authentication → URL Configuration**, set the deployed Netlify URL as the Site URL and add it to the allowed Redirect URLs. The redirect configuration supports direct navigation and refreshes on app routes such as `/admin`.

The Netlify redirect configuration supports direct navigation and refreshes on app routes such as `/admin`.

## Connect Supabase

The app uses the public Supabase anon/publishable key in the browser. Never put a Supabase service-role key or database password in `.env` or frontend code.

1. Copy `.env.example` to `.env` in the project root.
2. In Supabase **Project Settings → API**, copy your project URL and public anon/publishable key into `.env`:

   ```dotenv
   VITE_SUPABASE_URL=https://your-project.supabase.co
   VITE_SUPABASE_ANON_KEY=your-public-anon-or-publishable-key
   ```

3. In Supabase **Authentication → Providers → Email**, enable Email. Configure local/deployed app addresses in **Authentication → URL Configuration**. To let users sign in immediately after registration, turn off **Confirm email** in the Email provider settings. This is a Supabase project setting, not something the frontend can override. Disabling it means unverified email addresses can register; admin access still requires approval by an existing administrator.
4. Apply the database migrations in order: sign in to the Supabase dashboard, open **SQL Editor → New query**, paste and run [`supabase/migrations/202610100001_initial_lms.sql`](./supabase/migrations/202610100001_initial_lms.sql), then run migrations [`002`](./supabase/migrations/202610100002_admin_quiz_authoring.sql), [`003`](./supabase/migrations/202610100003_admin_access_requests.sql), [`004`](./supabase/migrations/202610100004_assignments_reviews_course_editing.sql), [`005`](./supabase/migrations/202610250001_student_leaderboard.sql), and [`006`](./supabase/migrations/202610250002_student_learning_features.sql). Migration 006 adds student-only privacy-scoped period/course leaderboards, verified daily quest claims, and achievement rules/tables. It also makes quiz-pass XP a once-per-quiz reward while retaining existing XP records. If the initial schema is already installed, run only migrations that have not yet been applied.
5. Restart `npm run dev` after changing `.env`.

The migration is not applied automatically by this project. Until it has been run, authentication may create users but database-backed pages will show a setup/query error.

If signup shows **email rate limit exceeded**, Supabase has limited outgoing signup emails for the project. Repeated retries will not bypass that limit. In Supabase, turn off **Confirm email** under **Authentication → Providers → Email** if immediate signup is intended, or configure custom SMTP there for confirmation emails. If the limit has already been reached, wait for Supabase's email limit window to reset before retrying.

## Set up the first teacher

The first administrator must be bootstrapped by the trusted Supabase project owner; there is no existing administrator who can approve the first request.

1. Create an account using **Teacher → Create account and request teacher access** on the app start page. If email confirmation is enabled, confirm the email before signing in.
2. In Supabase **SQL Editor**, run this as the trusted project owner, replacing the email with the teacher's account email. The app uses the database's existing `admin` role internally for teacher permissions:

   ```sql
   update public.profiles
   set role = 'admin'
   where id = (
     select id from auth.users
     where email = 'admin@example.com'
   );
   ```

3. Sign out of the app and sign in at `/admin/login`. Teacher routes and course-management operations check the database-backed role. After this first teacher exists, users can request access from the homepage, and an existing teacher can approve or reject each request in the teacher dashboard.

Only an already trusted Supabase project owner should run this bootstrap SQL. Replace `admin@example.com` with the exact email used to create the account, then run the query. Student registration does not grant teacher privileges. After this one-time setup, other teacher requests can be approved from the teacher dashboard.

## Connected features

- Student registration, sign in, password reset, session restoration, and role-checked teacher sign in use Supabase Auth. Student and teacher workspaces have separate routes and navigation; the database continues to use the `admin` role for teacher permissions.
- The student course explorer and landing-page catalog read all published database courses. **My Courses** lists only courses the student has actively enrolled in, while dashboard and course-suggestion recommendations rank available courses against the learner's content and difficulty profile.
- The course map, lesson content, progress, notes, lesson bookmarks, quiz attempts, scores, and XP use Supabase tables/RPCs with row-level security.
- The student leaderboard uses a restricted database function to show top students by weekly, all-time, or enrolled-course XP; students can opt out. It exposes display names and opted-in avatars only.
- Daily quests verify UTC-dated lesson, quiz, and revision activity in database functions before issuing a unique reward; direct student XP writes are revoked.
- Achievement badges are awarded once from verified lesson completion, quiz-attempt, and learning-activity events. Their rules are First Steps (one completed lesson), Quiz Master (pass five distinct quizzes), Consistent Learner (activity on seven consecutive UTC dates), Level Explorer (five completed levels in one enrolled course), and Skill Builder (complete every published lesson in one enrolled course).
- Course suggestions use an on-device content-based matching algorithm to compare course titles, descriptions, categories, and difficulty with a learner's enrolled courses and quiz topics. Recommendations need no external AI API, provider key, or Edge Function; Supabase is used to load the learner's course and quiz history.
- The student AI tutor calls the authenticated `learning-coach` Supabase Edge Function. To enable it, deploy that function and configure `OPENAI_API_KEY` in Supabase **Edge Function Secrets**; the provider key is never included in the frontend. The tutor reports a configuration error if the function or provider secret is unavailable.
- Student analytics use recorded activity, lesson progress, streak/XP records, and submitted quiz attempts.
- The administrator overview reads actual account/course/enrollment activity. Admins can create and edit courses, add lessons and published multiple-choice quizzes with 1–20 questions, publish/unpublish courses, approve or reject administrator-access requests, create course assignments, and grade learner submissions with feedback. A course must have a published lesson before it can be published. Published courses appear in the student catalog and dashboard, where learners can enroll, take lesson quizzes, complete assignments, and leave course reviews.
- Students can view and update ungraded assignment submissions in **My assignments**, then view the grade and feedback when an administrator grades them. Enrolled students can leave one editable rating/review per course; admins can view recent course feedback.
- Users can request admin access from the homepage. Sign-up creates a normal student account and a pending request; only an already-approved administrator can grant the admin role from the admin dashboard.

Administrators can add lesson notes/content from the dashboard; rich video/resource editing is not implemented yet.

### Course suggestions

The course recommender runs locally in the browser. It uses TF-IDF text weighting and cosine similarity to find courses related to a learner's course history, with quiz topics and difficulty used to refine the match. For new learners without history, it shows beginner-friendly starting courses; its suggestions become personalized as they learn. This is a lightweight content-based recommender, not a trained machine-learning model, and it does not call an external service.

## Routes

| Screen | Route |
| --- | --- |
| Landing page | `/` |
| Student login | `/login` |
| Student registration | `/register` |
| Teacher login | `/admin/login` |
| Student dashboard | `/app` |
| My courses | `/my-courses` |
| Explore skills | `/courses` |
| Student leaderboard | `/leaderboard` |
| Daily quests | `/quests` |
| Achievements | `/achievements` |
| Course learning map | `/courses/:courseId/map` |
| Lesson | `/lesson/:lessonId` |
| Quiz | `/quiz/:quizId` |
| Course Suggestions | `/recommendations` |
| AI Tutor | `/coach` |
| Progress & analytics | `/analytics` |
| Student assignments | `/assignments` |
| Teacher dashboard | `/admin` |

## Checks

```sh
npm run build
npm run lint
```

## Stack

- React, TypeScript, and Vite
- React Router
- Tailwind CSS (Vite plugin) with a small custom visual system
- Supabase JS client and PostgreSQL
- Lucide React icons and Recharts
