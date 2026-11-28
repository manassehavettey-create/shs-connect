# Connect SHS Connect to Supabase

The browser uses only the project's publishable key in `supabase-client.js`. Do not put a Supabase secret or service-role key in the website.

## 1. Create the database tables and policies

1. Open the **SHS Student** project in Supabase.
2. Go to **SQL Editor**, create a new query, paste the contents of `supabase/setup.sql`, and run it.
3. This safely adds the fields the app needs to an existing `public.schools` table, keeps its `code` and `region` columns, widens school slug/name/code fields for long directory entries, and sets up the current 692-school CSSPS directory, private account profiles, one-time registration codes, learning tables, file storage, and row-level security. If the existing `profiles` or `classes` schema is incompatible, it and the related learning tables are renamed with a `_legacy` suffix and access is revoked; their rows are preserved, but are not automatically converted into the new login or learning schema.
4. Confirm the Email provider is enabled under **Authentication → Sign In / Providers**. The registration function confirms accounts only after validating their one-time school code.
5. Disable public self-sign-up in Supabase Auth settings. New users should only be created through the registration function, which checks school-issued codes.

The school selector uses active school rows in Supabase, not a hard-coded list in the web page. The seeded directory comes from the official [CSSPS school vacancies directory](https://www.cssps.gov.gh/vacancies), which lists SHS/TVET placement options by region. Akraka Academy and Accra Academy are also seeded as school entries. The selector displays each school's region to distinguish similar names.

Students register through `indexing.html`. The school supplies a one-time registration code tied to the student's existing school number and class year. The student is assigned a school-issued index number from the administrator-approved pool for the selected class year and 2026/2027 academic year; that index number and password are used to sign in. Each number can be assigned only once per school. If the pool has no approved number for that school and class year, registration asks the student to contact the administrator rather than generating a substitute. Student email and parent/guardian phone are stored as private contact details; email is not currently verified or used to sign in.

The learning schema includes:

- `classes` and `class_members` for school classes and student rosters.
- `learning_materials` plus the private `class-files` Storage bucket for slides, documents, videos, and links. Store file paths as `school-slug/class-uuid/file-name`.
- `assignments` and `assignment_submissions`.
- The private `assignment-submissions` bucket for student work. Store file paths as `school-slug/class-uuid/student-user-uuid/file-name`; students can only access their own files, while their class teacher can review them.
- `quizzes`, `quiz_questions`, `quiz_choices`, private `quiz_answer_keys`, and `quiz_attempts`.
- `grade_entries`, visible only to the student concerned and their class teacher.
- `announcements`, `class_questions`, and `class_answers`.

The SQL prepares secure storage and access rules; it does not yet connect the sample portal buttons to these tables. Teachers and students will need working forms in the website before they can enter or submit this data there. The Supabase dashboard can be used to manage records while those forms are being built.

## 2. Deploy the registration functions

The student indexing page and teacher sign-up form call `register-account`. For students, it checks the school-issued code against the existing student number and class year, reserves an approved school index number, creates the Auth user, and stores the student and parent contact details in the private profile. Teachers continue to sign up with an invitation code and school email. The `school-admin` function lets approved teachers issue student codes and manage index numbers only for their assigned schools. Both functions use privileged keys only from Supabase's Edge Function environment; they are not in this website.

Install the Supabase CLI by following the [official Windows instructions](https://supabase.com/docs/guides/local-development/cli/getting-started), then run these commands from this project folder:

```powershell
supabase login
supabase link --project-ref dnsbekdpzsylgyfycusk
supabase functions deploy register-account school-admin school-info --remote=dnsbekdpzsylgyfycusk
```

`supabase/config.toml` lets the public registration endpoint skip JWT verification because it requires a high-entropy, one-use code checked server-side. The `school-admin` endpoint requires a signed-in user and checks their school-admin grant on every request.

## 3. Approve a school administrator

Only a verified staff account should receive school-admin access. First, issue a separate `school_admin` invitation code for the approved administrator's school email using the owner-only SQL method below. Have the administrator register through `signup.html` by choosing **School admin**. Then, as the project owner, grant that administrator access to the matching school:

```sql
insert into public.school_admins (user_id, school_slug)
select p.user_id, p.school_slug
from public.profiles as p
where p.role = 'school_admin'
  and p.school_slug = 'accra-academy'
  and lower(p.email) = lower('APPROVED_ADMIN_EMAIL')
on conflict do nothing
returning user_id, school_slug;
```

Replace the school slug and email with the verified teacher's details. The administrator will see **Manage student registrations** and **Manage official index numbers** on their account page after signing in. The platform owner can revoke access by deleting that administrator's matching row from `public.school_admins`.

## 4. Issue a one-time registration code

Approved school administrators can issue student codes at `school-admin.html`. Each code is tied to one school, existing student number, and class year, expires after 14 days, and is displayed only once. Issuing a replacement invalidates earlier unused codes for that school number.

For many students, the same page accepts a CSV upload with these headers:

```csv
student_number,full_name,class_year,registration_code
AA-001,Student Name,shs1,FORM-ABC123
AA-002,Another Student,shs2,FORM-XYZ789
```

The page previews all rows before confirmation, rejects duplicate or invalid entries, verifies the list in the `student_rosters` table, and activates the printed code for each uploaded student in batches of up to 500. Use `shs1`, `shs2`, or `shs3`; the uploader also accepts `1`, `2`, `3`, `form1`, `form2`, `form3`, and `SHS 1`-style values for preview.

School administrators can open **Manage official index numbers** from their account page. Upload a CSV with these headers, then approve each pending number before students can receive it:

```csv
index_number,academic_year,class_year
AK-001,2026/2027,shs1
AK-002,2026/2027,shs1
```

Index numbers are unique across all academic years within a school. Assigned numbers remain reserved for that student; use **Release** only when an assigned number should no longer be used. If a signup fails before the student account is completed, the reserved number returns to the approved pool.

Students enter the code printed on their purchased form at `indexing.html`. The registration function confirms that the code exists, belongs to the verified student roster, matches the selected school and class year, and has not already been used.

The project owner can also issue a code in the Supabase **SQL Editor**. Each call returns a code once; give it privately to the approved person.

For a student, replace the example school slug, existing school number, and year with the approved student's details. The code must match the details entered on `indexing.html`:

```sql
select public.issue_registration_code('accra-academy', 'student', 'EXISTING-SCHOOL-NUMBER', 'shs1');
```

For a teacher invitation, use the exact school email that will be used to sign in:

```sql
select public.issue_registration_code('akraka', 'teacher', 'teacher@school.edu.gh', null);
```

For a separate school administrator invitation, use the exact administrator email:

```sql
select public.issue_registration_code('accra-academy', 'school_admin', 'ADMIN_OFFICIAL_EMAIL', null);
```

Never put a real student's registration code in website source code or share it publicly. Issue one code per approved student or teacher.

## 5. Run the site

Open the site over `localhost` or HTTPS, not by opening the HTML files directly. For example, with Python installed:

```powershell
py -m http.server 8000
```

Then open `http://localhost:8000`. Students use their school-issued index number and password to sign in; teachers use their invited school email and password. Password resets must currently be handled by the school administrator because accounts do not yet have a reset flow.

## Before launch

- Revoke the Supabase secret key that was shared in chat and keep its replacement private.
- Configure the project to require at least 12-character passwords.
- Set up backups and monitoring before adding real student accounts.
- Add each real school's approved staff/student codes and confirm the school’s data-protection requirements before entering real student data.
- The signed-in account page verifies authentication and school membership. The learning portal is still a sample preview; its lesson, grade, and submission screens are not yet wired to these tables.
