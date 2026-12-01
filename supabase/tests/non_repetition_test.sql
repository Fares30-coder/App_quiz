-- Tests pgTAP de la non-répétition sur 30 jours (T38) :
-- private.question_history, tirage de start_quiz (mix, catégorie), défi du
-- jour inchangé, purge, droits.
-- Lancer en local : `supabase start` puis `supabase test db`.
begin;
create extension if not exists pgtap with schema extensions;

select plan(23);

-- Données (propriétaire) -----------------------------------------------------
--
-- 26 questions « divers » (nr-01 à nr-26) + 12 « sport » (ns-01 à ns-12).
delete from public.quiz_session_questions;
delete from public.quiz_sessions;
delete from public.daily_challenges;
delete from public.questions;

insert into public.questions
  (id, category, difficulty, question, answers, correct_index, explanation)
select 'nr-' || lpad(i::text, 2, '0'), 'divers', 1, 'Question ' || i,
       array['bonne', 'b', 'c', 'd'], 0, 'Explication ' || i
from generate_series(1, 26) i
union all
select 'ns-' || lpad(i::text, 2, '0'), 'sport', 1, 'Sport ' || i,
       array['bonne', 'b', 'c', 'd'], 0, 'Explication ' || i
from generate_series(1, 12) i;

-- A : historique préparé (mix) ; E : historique préparé (catégorie) ;
-- B : autre joueur ; C : défi du jour ; D : supprimé.
insert into auth.users (id, aud, role)
values
  ('00000000-0000-0000-0000-0000000038a1', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-0000000038b1', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-0000000038c1', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-0000000038d1', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-0000000038e1', 'authenticated', 'authenticated');

create schema tests;

-- Lance start_quiz pour le joueur des claims, renvoie les 10 questions
-- tirées (ordre joué).
create function tests.start(p_mode text, p_category text default null)
returns text[]
language plpgsql
security definer
set search_path = ''
as $$
declare
  s jsonb := public.start_quiz(p_mode, p_category);
begin
  return (select array_agg(sq.question_id order by sq.position)
            from public.quiz_session_questions sq
           where sq.quiz_id = (s ->> 'quiz_id')::uuid);
end;
$$;

create function tests.as_user(uid text)
returns void
language sql
as $$
  select set_config('request.jwt.claims',
                    jsonb_build_object('sub', uid, 'role', 'authenticated')::text,
                    true);
$$;

-- Historique de A :
-- nr-01 à nr-10 vus il y a 19 à 10 jours (nr-01 le plus ancien),
-- nr-11 à nr-20 vus il y a 1 heure, nr-21 à nr-25 jamais vus,
-- nr-26 vu il y a 40 jours (hors fenêtre : comme jamais vu).
-- ns-01 à ns-10 vus il y a 1 heure, ns-11 et ns-12 jamais vus.
-- E : ns-01 à ns-10 vus il y a 1 heure ; nr-01 vu il y a 31 jours (purge).
insert into private.question_history (user_id, question_id, seen_at)
select '00000000-0000-0000-0000-0000000038a1'::uuid, 'nr-' || lpad(i::text, 2, '0'),
       now() - (20 - i) * interval '1 day'
from generate_series(1, 10) i
union all
select '00000000-0000-0000-0000-0000000038a1', 'nr-' || lpad(i::text, 2, '0'),
       now() - interval '1 hour'
from generate_series(11, 20) i
union all
select '00000000-0000-0000-0000-0000000038a1', 'nr-26', now() - interval '40 days'
union all
select '00000000-0000-0000-0000-0000000038a1', 'ns-' || lpad(i::text, 2, '0'),
       now() - interval '1 hour'
from generate_series(1, 10) i
union all
select '00000000-0000-0000-0000-0000000038e1', 'ns-' || lpad(i::text, 2, '0'),
       now() - interval '1 hour'
from generate_series(1, 10) i
union all
select '00000000-0000-0000-0000-0000000038e1', 'nr-01', now() - interval '31 days';

-- Droits ---------------------------------------------------------------------

select ok(
  not has_schema_privilege('authenticated', 'private', 'usage')
  and not has_schema_privilege('anon', 'private', 'usage'),
  'schéma private inaccessible aux clients');
select ok(
  not has_table_privilege('authenticated', 'private.question_history', 'select')
  and not has_table_privilege('authenticated', 'private.question_history', 'insert')
  and not has_table_privilege('anon', 'private.question_history', 'select'),
  'question_history : aucun droit client');
select ok(
  (select relrowsecurity from pg_class where oid = 'private.question_history'::regclass),
  'question_history : RLS activé');
select ok(
  not has_function_privilege('authenticated', 'private.purge_question_history()', 'execute')
  and not has_function_privilege('anon', 'private.purge_question_history()', 'execute')
  and not has_function_privilege('authenticated', 'private.record_question_seen()', 'execute'),
  'purge et déclencheur non exécutables par les clients');
select is(
  (select prosecdef and proconfig @> array['search_path=""']
   from pg_proc where oid = 'public.start_quiz(text, text)'::regprocedure),
  true,
  'start_quiz : security definer + search_path vide');
select ok(
  has_function_privilege('authenticated', 'public.start_quiz(text, text)', 'execute')
  and not has_function_privilege('anon', 'public.start_quiz(text, text)', 'execute'),
  'start_quiz : droits inchangés');

set local role authenticated;
set local "request.jwt.claims" to '{"sub":"00000000-0000-0000-0000-0000000038a1","role":"authenticated"}';
select throws_ok($$select * from private.question_history$$, '42501', null,
  'joueur : historique illisible');
reset role;

-- Tirage (mode mix) ----------------------------------------------------------

select tests.as_user('00000000-0000-0000-0000-0000000038a1');

create temp table quiz1 as select tests.start('mix') as ids;

select is(
  (select array_agg(x order by x) from quiz1, unnest(ids) x),
  array['nr-01', 'nr-02', 'nr-21', 'nr-22', 'nr-23', 'nr-24', 'nr-25', 'nr-26',
        'ns-11', 'ns-12'],
  'mix : jamais vues (ou vues il y a plus de 30 j) d''abord, toutes catégories, puis les plus anciennes ; récentes exclues');

-- Question servie : enregistrée tout de suite ; les suivantes, pas encore.
select is(
  (select count(*)::int from private.question_history h, quiz1
    where h.user_id = '00000000-0000-0000-0000-0000000038a1'
      and h.question_id = quiz1.ids[1] and h.seen_at = now()),
  1,
  'question 1 servie par start_quiz : marquée vue maintenant');
select is(
  (select count(*)::int from private.question_history h, quiz1
    where h.user_id = '00000000-0000-0000-0000-0000000038a1'
      and h.question_id = any (quiz1.ids[2:10]) and h.seen_at = now()),
  0,
  'questions pas encore servies : pas marquées vues');

-- next_question sert la question 2 (après réponse à la 1).
select public.answer_question(
  (select sq.quiz_id from public.quiz_session_questions sq, quiz1
    where sq.question_id = quiz1.ids[1]
      and sq.quiz_id in (select id from public.quiz_sessions
                          where user_id = '00000000-0000-0000-0000-0000000038a1')),
  1, 0, 3000);
select public.next_question(
  (select qs.id from public.quiz_sessions qs
    where qs.user_id = '00000000-0000-0000-0000-0000000038a1'));
select is(
  (select count(*)::int from private.question_history h, quiz1
    where h.user_id = '00000000-0000-0000-0000-0000000038a1'
      and h.question_id = quiz1.ids[2] and h.seen_at = now()),
  1,
  'question 2 servie par next_question : marquée vue');
select is(
  (select count(*)::int from private.question_history
    where user_id = '00000000-0000-0000-0000-0000000038a1' and seen_at = now()),
  2,
  'seules les 2 questions servies sont marquées vues');

-- Tirage (mode catégorie) ----------------------------------------------------

select tests.as_user('00000000-0000-0000-0000-0000000038e1');
create temp table quiz2 as select tests.start('category', 'sport') as ids;
select ok(
  (select ids @> array['ns-11', 'ns-12'] from quiz2),
  'catégorie : les 2 questions jamais vues sont tirées');
select is(
  (select count(*)::int from quiz2, unnest(ids) x where x like 'ns-%'),
  10,
  'catégorie : stock épuisé, complété par des questions déjà vues de la catégorie');

-- Autre joueur : l'historique de A ne le concerne pas (tirage au hasard
-- parmi les 26 « divers » ; il peut tomber sur des questions vues par A).
select tests.as_user('00000000-0000-0000-0000-0000000038b1');
select is(
  cardinality(tests.start('mix')),
  10,
  'autre joueur : quiz complet');
select ok(
  not exists (select 1 from private.question_history
               where user_id = '00000000-0000-0000-0000-0000000038b1'
                 and question_id not in (
                   select sq.question_id from public.quiz_session_questions sq
                     join public.quiz_sessions qs on qs.id = sq.quiz_id
                    where qs.user_id = '00000000-0000-0000-0000-0000000038b1'
                      and sq.served_at is not null)),
  'autre joueur : seules ses questions servies sont dans son historique');

-- Défi du jour : inchangé ----------------------------------------------------

select tests.as_user('00000000-0000-0000-0000-0000000038c1');
select is(
  tests.start('daily'),
  public.ensure_daily_challenge((now() at time zone 'Europe/Paris')::date),
  'défi du jour : même quiz pour tous, sans tenir compte de l''historique');
select tests.as_user('00000000-0000-0000-0000-0000000038a1');
select is(
  tests.start('daily'),
  public.ensure_daily_challenge((now() at time zone 'Europe/Paris')::date),
  'défi du jour : identique pour un joueur qui a déjà vu des questions');
select ok(
  exists (select 1 from private.question_history h
           where h.user_id = '00000000-0000-0000-0000-0000000038c1'
             and h.question_id = (public.ensure_daily_challenge(
                   (now() at time zone 'Europe/Paris')::date))[1]),
  'défi du jour : la question servie compte comme vue');

-- Purge ----------------------------------------------------------------------

select private.purge_question_history();
select ok(
  not exists (select 1 from private.question_history
               where seen_at < now() - interval '30 days'),
  'purge : lignes de plus de 30 jours supprimées');
select ok(
  (select count(*) from private.question_history
    where user_id = '00000000-0000-0000-0000-0000000038e1'
      and question_id like 'ns-%') >= 10,
  'purge : lignes récentes gardées (10 préparées, + 1 si le quiz sport a servi une question neuve)');
select ok(
  exists (select 1 from cron.job
           where jobname = 'purge-question-history'
             and command = 'select private.purge_question_history()'),
  'purge planifiée chaque jour (pg_cron)');

-- Suppression du compte : historique supprimé en cascade.
insert into private.question_history (user_id, question_id, seen_at)
values ('00000000-0000-0000-0000-0000000038d1', 'nr-01', now());
delete from auth.users where id = '00000000-0000-0000-0000-0000000038d1';
select ok(
  not exists (select 1 from private.question_history
               where user_id = '00000000-0000-0000-0000-0000000038d1'),
  'compte supprimé : historique supprimé');

select * from finish();
rollback;
