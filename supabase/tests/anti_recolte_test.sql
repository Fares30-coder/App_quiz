-- Tests pgTAP du critère de volume de private.suspicious_players() (D11) :
-- un compte qui valide beaucoup de quiz en 7 jours est listé, même en
-- répondant au hasard et lentement (récolte des réponses).
-- Lancer en local : `supabase start` puis `supabase test db`.
begin;
create extension if not exists pgtap with schema extensions;

select plan(10);

insert into public.questions
  (id, category, difficulty, question, answers, correct_index, explanation)
select 'ar-' || lpad(i::text, 2, '0'), 'divers', 1, 'Question ' || i,
       array['a', 'b', 'c', 'd'], 0, 'Explication ' || i
from generate_series(1, 10) i;

-- Comptes (id ...11xx) :
-- v  Récolteur : 60 quiz en 3 jours, 3/10, ~8 s par réponse  -> volume
-- n  Normal    : 20 quiz en 7 jours, 7/10, ~8 s              -> non
-- a  Ancien    : 60 quiz il y a 10 jours                     -> non (hors 7 j)
-- t  Tricheur  : 60 quiz rapides à 10/10                     -> rapide + volume
insert into auth.users (id, aud, role)
values
  ('00000000-0000-0000-0000-0000000011a1', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-0000000011b1', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-0000000011c1', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-0000000011d1', 'authenticated', 'authenticated');

update public.profiles p
   set display_name = v.name
  from (values ('00000000-0000-0000-0000-0000000011a1'::uuid, 'Recolteur'),
               ('00000000-0000-0000-0000-0000000011b1'::uuid, 'Normal'),
               ('00000000-0000-0000-0000-0000000011c1'::uuid, 'Ancien'),
               ('00000000-0000-0000-0000-0000000011d1'::uuid, 'Tricheur')) v (id, name)
 where p.id = v.id;

create schema tests;

-- Quiz validé avec 10 réponses chronométrées (temps `ms` chacune).
create function tests.quiz(uid uuid, score smallint, ms integer, at timestamptz)
returns void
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
  select qid, i, 'ar-' || lpad(i::text, 2, '0'), array[0, 1, 2, 3], 0, ms,
         at - interval '1 minute', at - interval '1 minute' + ms * interval '1 millisecond', ms
  from generate_series(1, 10) i;
  insert into public.quiz_results
    (id, user_id, day, played_at, submitted_at, score, total, xp, xp_raw)
  values (qid, uid, (at at time zone 'Europe/Paris')::date, at, at, score, 10, 30, 30);
end;
$$;

select tests.quiz('00000000-0000-0000-0000-0000000011a1', 3::smallint, 8000,
                  now() - i * interval '1 hour')
from generate_series(1, 60) i;
select tests.quiz('00000000-0000-0000-0000-0000000011b1', 7::smallint, 8000,
                  now() - i * interval '8 hours')
from generate_series(1, 20) i;
select tests.quiz('00000000-0000-0000-0000-0000000011c1', 3::smallint, 8000,
                  now() - interval '10 days' - i * interval '1 hour')
from generate_series(1, 60) i;
select tests.quiz('00000000-0000-0000-0000-0000000011d1', 10::smallint, 800,
                  now() - i * interval '1 hour')
from generate_series(1, 60) i;

-- Critère de volume --------------------------------------------------------------

select is(
  (select array_agg(display_name order by display_name)
     from private.suspicious_players()
    where user_id::text like '00000000-0000-0000-0000-0000000011%'),
  array['Recolteur', 'Tricheur'],
  'listés : plus de 50 quiz en 7 jours ; joueur normal et volume ancien exclus');
select is(
  (select reasons from private.suspicious_players()
    where user_id = '00000000-0000-0000-0000-0000000011a1'),
  array['volume'],
  'récolteur (faux et lent) : motif volume seulement');
select is(
  (select reasons from private.suspicious_players()
    where user_id = '00000000-0000-0000-0000-0000000011d1'),
  array['rapide', 'volume'],
  'tricheur rapide et prolifique : les deux motifs');
select is(
  (select row(quizzes_7d, suspect_quizzes, perfect_quizzes)::text
     from private.suspicious_players()
    where user_id = '00000000-0000-0000-0000-0000000011a1'),
  row(60, 0, 0)::text,
  'détail : quiz sur 7 jours, aucun quiz suspect ni parfait');
select is(
  (select display_name from private.suspicious_players() limit 1),
  'Tricheur',
  'tri : deux motifs en premier');
select ok(
  exists (select 1 from private.suspicious_players(max_quizzes_7d => 15)
           where user_id = '00000000-0000-0000-0000-0000000011b1'),
  'seuil max_quizzes_7d réglable');
select ok(
  not exists (select 1 from private.suspicious_players(max_quizzes_7d => 60)
               where user_id = '00000000-0000-0000-0000-0000000011a1'),
  'seuil strict (> max_quizzes_7d)');

-- Droits ------------------------------------------------------------------------

select ok(
  not has_function_privilege('authenticated',
    'private.suspicious_players(timestamptz, integer, integer, integer, integer)', 'execute')
  and not has_function_privilege('anon',
    'private.suspicious_players(timestamptz, integer, integer, integer, integer)', 'execute'),
  'suspicious_players non exécutable par les clients');
select ok(
  not exists (select 1 from pg_proc
               where proname = 'suspicious_players'
                 and pronargs = 4),
  'ancienne signature supprimée');

set local role authenticated;
set local "request.jwt.claims" to '{"sub":"00000000-0000-0000-0000-0000000011a1","role":"authenticated"}';
select throws_ok($$select * from private.suspicious_players()$$, '42501', null,
  'joueur : repérage interdit');

select * from finish();
rollback;
