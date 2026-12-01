-- D11 : anti-récolte des réponses après T38 (non-répétition).
--
-- Sans répétition, un compte voit toutes les questions (et leur bonne
-- réponse, renvoyée après chaque réponse) en ~56 quiz mix. Les limites de
-- start_quiz / submit_quiz (30 quiz commencés et 20 validés par heure, 10
-- abandonnés par jour) imposent déjà ~3 h à un compte. Un récolteur répond
-- au hasard : il échappe au critère « rapide et juste » de T15. On ajoute un
-- critère de volume à `private.suspicious_players()` : un compte qui valide
-- beaucoup de quiz en 7 jours est listé pour examen manuel.
--
-- Rappel : le plafond d'XP du classement (1 000 par jour, 240 au plus par
-- quiz) limite déjà ce qu'un gros volume de quiz rapporte au classement.

drop function private.suspicious_players(timestamptz, integer, integer, integer);

-- Repérage ------------------------------------------------------------------
--
-- Deux critères (un seul suffit), listés dans `reasons` :
-- - « rapide » (T15) : au moins `min_quizzes` quiz suspects depuis `since`
--   (au plus `max_errors` erreurs et temps médian < `max_median_ms`) ;
-- - « volume » (D11) : plus de `max_quizzes_7d` quiz validés sur les
--   7 derniers jours (50 par défaut, soit plus de 7 par jour, alors que
--   l'objectif du jour va de 1 à 3).
-- Les colonnes d'examen sont celles de T15, plus `quizzes_7d`.
-- Lecture seule : ne masque rien. Réservée à l'administrateur (SQL Editor ou
-- `supabase db query --remote`), aucun droit client.
create function private.suspicious_players(
  since timestamptz default now() - interval '30 days',
  min_quizzes integer default 5,
  max_median_ms integer default 2000,
  max_errors integer default 1,
  max_quizzes_7d integer default 50
)
returns table (
  user_id uuid,
  display_name text,
  reasons text[],
  suspect_quizzes integer,
  timed_quizzes integer,
  perfect_quizzes integer,
  quizzes_7d integer,
  median_ms integer,
  fastest_quiz_ms integer,
  median_stddev_ms integer,
  last_quiz_at timestamptz,
  hidden boolean
)
language sql
stable
set search_path = ''
as $$
  with timed as (
    select qr.user_id,
           count(*) filter (
             where qr.score >= qr.total - suspicious_players.max_errors
               and s.median_elapsed_ms < suspicious_players.max_median_ms)::integer
             as suspect_quizzes,
           count(*)::integer as timed_quizzes,
           count(*) filter (where qr.score = qr.total)::integer as perfect_quizzes,
           round(percentile_cont(0.5) within group (order by s.median_elapsed_ms))::integer
             as median_ms,
           min(s.median_elapsed_ms) as fastest_quiz_ms,
           round(percentile_cont(0.5) within group (order by s.stddev_elapsed_ms))::integer
             as median_stddev_ms
      from public.quiz_results qr
      join private.quiz_answer_stats s on s.quiz_id = qr.id
     where qr.submitted_at >= suspicious_players.since
     group by qr.user_id
  ),
  volume as (
    select qr.user_id, count(*)::integer as quizzes_7d
      from public.quiz_results qr
     where qr.submitted_at >= now() - interval '7 days'
     group by qr.user_id
  ),
  flagged as (
    select coalesce(t.user_id, v.user_id) as user_id,
           array_remove(array[
             case when t.suspect_quizzes >= suspicious_players.min_quizzes
                  then 'rapide' end,
             case when v.quizzes_7d > suspicious_players.max_quizzes_7d
                  then 'volume' end
           ], null) as reasons,
           t.suspect_quizzes, t.timed_quizzes, t.perfect_quizzes,
           coalesce(v.quizzes_7d, 0) as quizzes_7d,
           t.median_ms, t.fastest_quiz_ms, t.median_stddev_ms
      from timed t
      full join volume v on v.user_id = t.user_id
  )
  select f.user_id,
         p.display_name,
         f.reasons,
         coalesce(f.suspect_quizzes, 0),
         coalesce(f.timed_quizzes, 0),
         coalesce(f.perfect_quizzes, 0),
         f.quizzes_7d,
         f.median_ms,
         f.fastest_quiz_ms,
         f.median_stddev_ms,
         (select max(qr.submitted_at) from public.quiz_results qr
           where qr.user_id = f.user_id),
         private.is_leaderboard_hidden(f.user_id)
    from flagged f
    join public.profiles p on p.id = f.user_id
   where cardinality(f.reasons) > 0
   order by cardinality(f.reasons) desc, 4 desc, 7 desc;
$$;

revoke execute on function
  private.suspicious_players(timestamptz, integer, integer, integer, integer)
  from public, anon, authenticated;
