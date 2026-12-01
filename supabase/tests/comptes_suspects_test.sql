-- Tests pgTAP du repérage des comptes suspects (T15) : temps médian par quiz
-- (private.quiz_answer_stats), private.suspicious_players(), masquage du
-- classement (private.leaderboard_hidden + weekly_leaderboard), droits,
-- et déclencheur traversé par un vrai quiz (start_quiz → submit_quiz).
-- Lancer en local : `supabase start` puis `supabase test db`.
begin;
create extension if not exists pgtap with schema extensions;

select plan(30);

-- Seules les 10 questions du test (bonne réponse « bonne ») pour le quiz réel.
delete from public.quiz_session_questions;
delete from public.quiz_sessions;
delete from public.daily_challenges;
delete from public.questions;
insert into public.questions
  (id, category, difficulty, question, answers, correct_index, explanation)
select 'cs-' || lpad(i::text, 2, '0'), 'divers', 1, 'Question ' || i,
       array['bonne', 'b', 'c', 'd'], 0, 'Explication ' || i
from generate_series(1, 10) i;

-- Comptes (id ...15xx) :
-- t  Tricheur : 6 quiz à 10/10, ~0,85 s par réponse        -> suspect
-- h  Humain   : 6 quiz à 10/10, ~6 s par réponse           -> non
-- r  Rapide   : 6 quiz rapides, dont un à 9/10             -> suspect (1 erreur tolérée)
-- m  Maladroit: 6 quiz rapides, dont trois à 7/10          -> non (3 quiz suspects)
-- p  Peu      : 3 quiz rapides à 10/10                     -> non (< 5 quiz)
-- o  Ancien   : 6 quiz rapides à 10/10 il y a 40 jours     -> non (hors fenêtre)
-- j  Joueur   : un vrai quiz (start_quiz → submit_quiz)
insert into auth.users (id, aud, role)
values
  ('00000000-0000-0000-0000-0000000015a1', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-0000000015b1', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-0000000015c1', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-0000000015d1', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-0000000015e1', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-0000000015f1', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-0000000015a9', 'authenticated', 'authenticated');

update public.profiles p
   set display_name = v.name
  from (values ('00000000-0000-0000-0000-0000000015a1'::uuid, 'Tricheur'),
               ('00000000-0000-0000-0000-0000000015b1'::uuid, 'Humain'),
               ('00000000-0000-0000-0000-0000000015c1'::uuid, 'Rapide'),
               ('00000000-0000-0000-0000-0000000015d1'::uuid, 'Peu'),
               ('00000000-0000-0000-0000-0000000015e1'::uuid, 'Ancien'),
               ('00000000-0000-0000-0000-0000000015f1'::uuid, 'Maladroit')) v (id, name)
 where p.id = v.id;

create schema tests;

-- Quiz validé : session, 10 réponses chronométrées (base + 10 ms × position,
-- médiane = base + 55), puis résultat (le déclencheur calcule la médiane).
create function tests.quiz(uid uuid, score smallint, base_ms integer, xp integer,
                           at timestamptz default now())
returns uuid
language plpgsql
as $$
declare
  qid uuid := gen_random_uuid();
begin
  insert into public.quiz_sessions (id, user_id, mode, started_at, expires_at)
  values (qid, uid, 'mix', at - interval '5 minutes', at + interval '25 minutes');
  insert into public.quiz_session_questions
    (quiz_id, position, question_id, answer_order, choice, time_ms,
     served_at, answered_at, elapsed_ms)
  select qid, i, 'cs-' || lpad(i::text, 2, '0'), array[0, 1, 2, 3], 0,
         greatest(base_ms + 10 * i, 500),
         at - interval '1 minute', at - interval '1 minute'
           + (base_ms + 10 * i) * interval '1 millisecond',
         base_ms + 10 * i
  from generate_series(1, 10) i;
  insert into public.quiz_results
    (id, user_id, day, played_at, submitted_at, score, total, xp, xp_raw)
  values (qid, uid, (at at time zone 'Europe/Paris')::date, at, at,
          score, 10, xp, xp);
  return qid;
end;
$$;

select tests.quiz('00000000-0000-0000-0000-0000000015a1', 10::smallint, 800, 200,
                  now() - i * interval '1 second')
from generate_series(1, 6) i;
select tests.quiz('00000000-0000-0000-0000-0000000015b1', 10::smallint, 6000, 100,
                  now() - i * interval '1 second')
from generate_series(1, 6) i;
select tests.quiz('00000000-0000-0000-0000-0000000015c1',
                  case when i = 3 then 9 else 10 end::smallint, 800, 50,
                  now() - i * interval '1 second')
from generate_series(1, 6) i;
select tests.quiz('00000000-0000-0000-0000-0000000015f1',
                  case when i <= 3 then 7 else 10 end::smallint, 800, 50,
                  now() - i * interval '1 second')
from generate_series(1, 6) i;
select tests.quiz('00000000-0000-0000-0000-0000000015d1', 10::smallint, 800, 50,
                  now() - i * interval '1 second')
from generate_series(1, 3) i;
select tests.quiz('00000000-0000-0000-0000-0000000015e1', 10::smallint, 800, 50,
                  now() - interval '40 days' - i * interval '1 second')
from generate_series(1, 6) i;

-- Temps médian par quiz ---------------------------------------------------------

select is(
  (select count(*)::int from private.quiz_answer_stats s
     join public.quiz_results qr on qr.id = s.quiz_id
    where qr.user_id::text like '00000000-0000-0000-0000-0000000015%'),
  33,
  'une ligne de temps par quiz validé');
select is(
  (select array_agg(distinct s.median_elapsed_ms) from private.quiz_answer_stats s
     join public.quiz_results qr on qr.id = s.quiz_id
    where qr.user_id = '00000000-0000-0000-0000-0000000015a1'),
  array[855],
  'médiane des temps serveur (elapsed_ms) du quiz');
select is(
  (select array_agg(distinct s.answered) from private.quiz_answer_stats s
     join public.quiz_results qr on qr.id = s.quiz_id
    where qr.user_id = '00000000-0000-0000-0000-0000000015a1'),
  array[10::smallint],
  'nombre de réponses chronométrées');
select is(
  (select array_agg(distinct row(s.min_elapsed_ms, s.p90_elapsed_ms, s.stddev_elapsed_ms)::text)
     from private.quiz_answer_stats s
     join public.quiz_results qr on qr.id = s.quiz_id
    where qr.user_id = '00000000-0000-0000-0000-0000000015a1'),
  array[row(810, 891, 29)::text],
  'minimum, 90e centile et écart-type des temps serveur');

-- Quiz sans aucune réponse chronométrée : pas de ligne.
insert into public.quiz_sessions (id, user_id, mode, expires_at)
values ('00000000-0000-0000-0000-0000000015f0',
        '00000000-0000-0000-0000-0000000015b1', 'mix', now() + interval '30 minutes');
insert into public.quiz_results (id, user_id, day, played_at, score, total, xp, xp_raw)
values ('00000000-0000-0000-0000-0000000015f0',
        '00000000-0000-0000-0000-0000000015b1', current_date, now(), 10, 10, 0, 0);
select ok(
  not exists (select 1 from private.quiz_answer_stats
               where quiz_id = '00000000-0000-0000-0000-0000000015f0'),
  'quiz sans temps serveur : aucune ligne');

-- Survit à la purge des sessions (2 jours).
delete from public.quiz_sessions
 where user_id = '00000000-0000-0000-0000-0000000015e1';
select is(
  (select count(*)::int from private.quiz_answer_stats s
     join public.quiz_results qr on qr.id = s.quiz_id
    where qr.user_id = '00000000-0000-0000-0000-0000000015e1'),
  6,
  'temps gardés après la purge des sessions');

-- Repérage ----------------------------------------------------------------------

select is(
  (select array_agg(display_name order by display_name)
     from private.suspicious_players()
    where user_id::text like '00000000-0000-0000-0000-0000000015%'),
  array['Rapide', 'Tricheur'],
  'repérés : au moins 5 quiz à 0 ou 1 erreur en moins de 2 s ; humain, maladroit, trop peu de quiz et hors fenêtre exclus');
select is(
  (select row(suspect_quizzes, timed_quizzes, perfect_quizzes, median_ms,
              fastest_quiz_ms, median_stddev_ms, hidden)::text
     from private.suspicious_players()
    where user_id = '00000000-0000-0000-0000-0000000015a1'),
  row(6, 6, 6, 855, 855, 29, false)::text,
  'détail : quiz suspects, chronométrés, parfaits, temps médian, plus rapide, régularité, pas encore masqué');
select is(
  (select row(suspect_quizzes, timed_quizzes, perfect_quizzes)::text
     from private.suspicious_players()
    where user_id = '00000000-0000-0000-0000-0000000015c1'),
  row(6, 6, 5)::text,
  'un quiz raté d''une question ne fait pas sortir de la liste');
select ok(
  not exists (select 1 from private.suspicious_players(min_quizzes => 6, max_errors => 0)
               where user_id = '00000000-0000-0000-0000-0000000015c1'),
  'seuil max_errors réglable');
select ok(
  exists (select 1 from private.suspicious_players(min_quizzes => 3)
           where user_id = '00000000-0000-0000-0000-0000000015d1'),
  'seuil min_quizzes réglable');
select ok(
  exists (select 1 from private.suspicious_players(since => now() - interval '60 days')
           where user_id = '00000000-0000-0000-0000-0000000015e1'),
  'fenêtre since réglable');
select ok(
  exists (select 1 from private.suspicious_players(max_median_ms => 7000)
           where user_id = '00000000-0000-0000-0000-0000000015b1'),
  'seuil max_median_ms réglable');
select ok(
  not exists (select 1 from private.suspicious_players(max_median_ms => 855)
               where user_id = '00000000-0000-0000-0000-0000000015a1'),
  'seuil strict (< max_median_ms)');

-- Masquage ----------------------------------------------------------------------

insert into private.leaderboard_hidden (user_id, reason)
values ('00000000-0000-0000-0000-0000000015a1', '100 % en 0,86 s sur 6 quiz');

select is(
  (select hidden from private.suspicious_players()
    where user_id = '00000000-0000-0000-0000-0000000015a1'),
  true,
  'suspicious_players signale le masquage');

-- Classement vu par Humain : Tricheur absent, rangs recalculés.
set local role authenticated;
set local "request.jwt.claims" to '{"sub":"00000000-0000-0000-0000-0000000015b1","role":"authenticated"}';

select ok(
  not exists (select 1 from jsonb_array_elements(public.weekly_leaderboard(100) -> 'entries') e
               where e ->> 'display_name' = 'Tricheur'),
  'autre joueur : le joueur masqué n''apparaît pas');
select is(
  (select (e ->> 'rank')::int
     from jsonb_array_elements(public.weekly_leaderboard(100) -> 'entries') e
    where e ->> 'display_name' = 'Humain'),
  (select count(*)::int + 1
     from jsonb_array_elements(public.weekly_leaderboard(100) -> 'entries') e
    where (e ->> 'xp')::int > 600),
  'autre joueur : son rang ne compte pas le joueur masqué');
select is(
  (public.weekly_leaderboard() -> 'me' ->> 'xp')::int,
  600,
  'autre joueur : son XP inchangée');

-- Classement vu par Tricheur : il s'y voit encore (masquage discret).
reset role;
set local role authenticated;
set local "request.jwt.claims" to '{"sub":"00000000-0000-0000-0000-0000000015a1","role":"authenticated"}';

select is(
  (select count(*)::int
     from jsonb_array_elements(public.weekly_leaderboard(100) -> 'entries') e
    where e ->> 'display_name' = 'Tricheur' and (e ->> 'is_me')::boolean),
  1,
  'joueur masqué : se voit toujours dans le classement');
select is(
  (public.weekly_leaderboard() -> 'me' ->> 'xp')::int,
  1000,
  'joueur masqué : son XP (plafond du jour) inchangée');
select isnt(
  public.weekly_leaderboard() -> 'me' ->> 'rank',
  null,
  'joueur masqué : son rang est renvoyé');

-- Droits ------------------------------------------------------------------------

select throws_ok($$select * from private.suspicious_players()$$, '42501', null,
  'authenticated : repérage interdit');
select throws_ok($$select * from private.leaderboard_hidden$$, '42501', null,
  'authenticated : liste des masqués illisible');
select throws_ok($$select * from private.quiz_answer_stats$$, '42501', null,
  'authenticated : temps par quiz illisibles');

reset role;
set local role anon;
set local "request.jwt.claims" to '{"role":"anon"}';
select throws_ok($$select * from private.suspicious_players()$$, '42501', null,
  'anon : repérage interdit');

reset role;
select ok(
  not has_function_privilege('authenticated', 'private.is_leaderboard_hidden(uuid)', 'execute')
  and not has_function_privilege('anon', 'private.is_leaderboard_hidden(uuid)', 'execute'),
  'is_leaderboard_hidden non exécutable par les clients');
select ok(
  not has_function_privilege('authenticated', 'private.record_quiz_answer_stats()', 'execute')
  and not has_function_privilege('anon', 'private.record_quiz_answer_stats()', 'execute'),
  'déclencheur non exécutable par les clients');

-- Vrai quiz : le déclencheur ne bloque pas submit_quiz ------------------------

create function tests.good(question jsonb)
returns integer
language sql
immutable
set search_path = ''
as $$
  select (o.n - 1)::integer
  from jsonb_array_elements_text(question -> 'answers') with ordinality as o (a, n)
  where o.a = 'bonne';
$$;

-- Quiz mix complet, toutes réponses justes ; départ reculé de 2 minutes
-- (durée plausible). Renvoie l'identifiant du quiz.
create function tests.play()
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  s jsonb := public.start_quiz('mix');
  qid uuid := (s ->> 'quiz_id')::uuid;
  v jsonb;
begin
  perform public.answer_question(qid, 1, tests.good(s -> 'questions' -> 0), 3000);
  for i in 2 .. 10 loop
    v := public.next_question(qid);
    perform public.answer_question(qid, (v ->> 'position')::int,
                                   tests.good(v -> 'question'), 3000);
  end loop;
  update public.quiz_sessions set started_at = now() - interval '2 minutes'
   where id = qid;
  perform public.submit_quiz(qid);
  return qid;
end;
$$;

set local "request.jwt.claims" to '{"sub":"00000000-0000-0000-0000-0000000015a9","role":"authenticated"}';
select lives_ok($$select tests.play()$$, 'quiz réel : submit_quiz réussit avec le déclencheur');
reset "request.jwt.claims";
select is(
  (select s.answered from private.quiz_answer_stats s
     join public.quiz_results qr on qr.id = s.quiz_id
    where qr.user_id = '00000000-0000-0000-0000-0000000015a9'),
  10::smallint,
  'quiz réel : temps enregistrés pour les 10 réponses');

-- Suppression du compte : temps et masquage partent avec lui.
delete from auth.users where id = '00000000-0000-0000-0000-0000000015a1';
select ok(
  not exists (select 1 from private.leaderboard_hidden
               where user_id = '00000000-0000-0000-0000-0000000015a1')
  and not exists (select 1 from private.quiz_answer_stats s
                   left join public.quiz_results qr on qr.id = s.quiz_id
                   where qr.id is null),
  'compte supprimé : masquage et temps supprimés en cascade');

select * from finish();
rollback;
