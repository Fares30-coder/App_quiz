-- T15 : repérage des comptes suspects et masquage du classement.
--
-- - Chaque quiz validé garde le temps médian de réponse mesuré par le
--   serveur (`elapsed_ms` : du service de la question à la réponse), dans
--   `private.quiz_answer_stats`. Les sessions (`quiz_session_questions`) sont
--   purgées après 2 jours : ce résumé, lui, vit autant que `quiz_results`.
-- - `private.suspicious_players()` liste les comptes au profil de tricheur :
--   au moins N quiz récents à 100 % (ou une seule erreur) joués avec un temps
--   médian < 2 s. On compte les quiz suspects plutôt que d'exiger que tous le
--   soient : un quiz raté exprès ne suffit pas à sortir de la liste.
-- - Masquage manuel (procédure dans supabase/README.md) : une ligne dans
--   `private.leaderboard_hidden`. Le joueur masqué disparaît du classement
--   des autres mais continue de s'y voir (masquage discret, il n'est pas
--   prévenu) ; son XP et sa progression ne changent pas.
--
-- Tout est dans le schéma `private` (non exposé par l'API, aucun droit
-- client) : un joueur ne peut ni lire ni deviner qu'il est repéré ou masqué.

-- Temps de réponse par quiz -------------------------------------------------

create table private.quiz_answer_stats (
  quiz_id uuid primary key references public.quiz_results (id) on delete cascade,
  -- Réponses chronométrées par le serveur (temps écoulé compris).
  answered smallint not null check (answered between 1 and 10),
  -- Statistiques de `quiz_session_questions.elapsed_ms` (heure serveur).
  -- Gardées dès maintenant : les sessions sont purgées après 2 jours, un
  -- critère plus fin (régularité d'un bot) ne pourrait pas être rattrapé.
  median_elapsed_ms integer not null check (median_elapsed_ms >= 0),
  min_elapsed_ms integer not null check (min_elapsed_ms >= 0),
  p90_elapsed_ms integer not null check (p90_elapsed_ms >= 0),
  stddev_elapsed_ms integer not null check (stddev_elapsed_ms >= 0)
);

comment on table private.quiz_answer_stats is
  'Temps médian de réponse (serveur) de chaque quiz validé ; lu par suspicious_players(). Aucun accès client.';

alter table private.quiz_answer_stats enable row level security;
revoke all on table private.quiz_answer_stats from public, anon, authenticated;

-- Rempli à l'insertion du résultat (dans submit_quiz(), la session et ses
-- temps sont encore là). Sans temps serveur : aucune ligne.
create function private.record_quiz_answer_stats()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into private.quiz_answer_stats
    (quiz_id, answered, median_elapsed_ms, min_elapsed_ms, p90_elapsed_ms,
     stddev_elapsed_ms)
  select new.id,
         count(*),
         round(percentile_cont(0.5) within group (order by sq.elapsed_ms))::integer,
         min(sq.elapsed_ms),
         round(percentile_cont(0.9) within group (order by sq.elapsed_ms))::integer,
         round(stddev_pop(sq.elapsed_ms))::integer
    from public.quiz_session_questions sq
   where sq.quiz_id = new.id
     and sq.elapsed_ms is not null
  having count(*) > 0
  on conflict (quiz_id) do nothing;
  return null;
end;
$$;

revoke execute on function private.record_quiz_answer_stats()
  from public, anon, authenticated;

create trigger quiz_results_answer_stats
  after insert on public.quiz_results
  for each row execute function private.record_quiz_answer_stats();

-- Quiz déjà validés dont la session n'est pas encore purgée.
insert into private.quiz_answer_stats
  (quiz_id, answered, median_elapsed_ms, min_elapsed_ms, p90_elapsed_ms,
   stddev_elapsed_ms)
select qr.id,
       count(*),
       round(percentile_cont(0.5) within group (order by sq.elapsed_ms))::integer,
       min(sq.elapsed_ms),
       round(percentile_cont(0.9) within group (order by sq.elapsed_ms))::integer,
       round(stddev_pop(sq.elapsed_ms))::integer
  from public.quiz_results qr
  join public.quiz_session_questions sq on sq.quiz_id = qr.id
 where sq.elapsed_ms is not null
 group by qr.id
on conflict (quiz_id) do nothing;

-- Joueurs masqués du classement -----------------------------------------------

create table private.leaderboard_hidden (
  user_id uuid primary key references auth.users (id) on delete cascade,
  -- Motif court (ex. « 100 % + 0,8 s sur 12 quiz »), pour se souvenir.
  reason text not null check (char_length(reason) between 1 and 200),
  hidden_at timestamptz not null default now()
);

comment on table private.leaderboard_hidden is
  'Joueurs masqués du classement des autres (masquage manuel, voir supabase/README.md). Aucun accès client.';

alter table private.leaderboard_hidden enable row level security;
revoke all on table private.leaderboard_hidden from public, anon, authenticated;

-- Masquage : règle commune -------------------------------------------------
--
-- Tout classement qui montre d'autres joueurs (hebdo aujourd'hui, amis et
-- ligues plus tard) doit exclure ceux pour qui cette fonction est vraie,
-- sauf le joueur qui regarde.
create function private.is_leaderboard_hidden(uid uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (select 1 from private.leaderboard_hidden h
                  where h.user_id = is_leaderboard_hidden.uid);
$$;

revoke execute on function private.is_leaderboard_hidden(uuid)
  from public, anon, authenticated;

-- Repérage ------------------------------------------------------------------
--
-- Quiz suspect : chronométré par le serveur, au plus `max_errors` erreurs
-- (1 par défaut : un bot peut rater exprès une question) et temps médian
-- inférieur à `max_median_ms`. Comptes avec au moins `min_quizzes` quiz
-- suspects depuis `since`. Les quiz sans temps serveur ne comptent pas.
-- Colonnes d'examen : quiz suspects / chronométrés, quiz à 100 %, médiane
-- des médianes, quiz le plus rapide, écart-type médian (régularité : un bot
-- répond à intervalle quasi fixe), dernier quiz, déjà masqué.
-- Lecture seule : ne masque rien. Réservée à l'administrateur (SQL Editor ou
-- `supabase db query --remote`), aucun droit client.
create function private.suspicious_players(
  since timestamptz default now() - interval '30 days',
  min_quizzes integer default 5,
  max_median_ms integer default 2000,
  max_errors integer default 1
)
returns table (
  user_id uuid,
  display_name text,
  suspect_quizzes integer,
  timed_quizzes integer,
  perfect_quizzes integer,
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
  select qr.user_id,
         p.display_name,
         count(*) filter (
           where qr.score >= qr.total - suspicious_players.max_errors
             and s.median_elapsed_ms < suspicious_players.max_median_ms)::integer,
         count(*)::integer,
         count(*) filter (where qr.score = qr.total)::integer,
         round(percentile_cont(0.5) within group (order by s.median_elapsed_ms))::integer,
         min(s.median_elapsed_ms),
         round(percentile_cont(0.5) within group (order by s.stddev_elapsed_ms))::integer,
         max(qr.submitted_at),
         private.is_leaderboard_hidden(qr.user_id)
    from public.quiz_results qr
    join private.quiz_answer_stats s on s.quiz_id = qr.id
    join public.profiles p on p.id = qr.user_id
   where qr.submitted_at >= suspicious_players.since
   group by qr.user_id, p.display_name
  having count(*) filter (
           where qr.score >= qr.total - suspicious_players.max_errors
             and s.median_elapsed_ms < suspicious_players.max_median_ms)
         >= suspicious_players.min_quizzes
   order by 3 desc, 6;
$$;

revoke execute on function private.suspicious_players(timestamptz, integer, integer, integer)
  from public, anon, authenticated;

-- weekly_leaderboard() : joueurs masqués exclus ------------------------------
--
-- Identique à la version de *_weekly_leaderboard.sql, sauf : un joueur de
-- `private.leaderboard_hidden` n'apparaît pas chez les autres (ni dans le
-- top, ni dans leurs rangs). Pour lui-même, il est classé parmi les joueurs
-- visibles, comme s'il ne l'était pas.
create or replace function public.weekly_leaderboard(max_entries integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  max_xp_per_day constant integer := 1000;
  uid uuid := (select auth.uid());
  v_start date := public.leaderboard_week_start(now());
  v_limit integer := least(greatest(coalesce(max_entries, 50), 1), 100);
  v_entries jsonb;
  v_me jsonb;
begin
  if uid is null then
    raise exception 'non authentifié' using errcode = '42501';
  end if;

  -- Plafond propre au classement : 1 000 XP par joueur et par jour au plus
  -- (l'XP du profil n'est pas touchée).
  with daily as (
    select qr.user_id,
           least(sum(qr.xp), max_xp_per_day) as xp,
           max(qr.submitted_at) filter (where qr.xp > 0) as reached_at
      from public.quiz_results qr
     where qr.day between v_start and v_start + 6
       and (qr.user_id = uid or not private.is_leaderboard_hidden(qr.user_id))
     group by qr.user_id, qr.day
  ),
  totals as (
    select d.user_id,
           sum(d.xp)::integer as xp,
           max(d.reached_at) as reached_at
      from daily d
     group by d.user_id
    having sum(d.xp) > 0
  ),
  ranked as (
    select t.user_id,
           t.xp,
           p.display_name,
           rank() over (order by t.xp desc) as rank,
           row_number() over (order by t.xp desc, t.reached_at, t.user_id) as pos
      from totals t
      join public.profiles p on p.id = t.user_id
  )
  select
    coalesce(
      jsonb_agg(jsonb_build_object(
        'rank', r.rank,
        'display_name', r.display_name,
        'xp', r.xp,
        'is_me', r.user_id = uid
      ) order by r.pos) filter (where r.pos <= v_limit),
      '[]'::jsonb
    ),
    (select jsonb_build_object('rank', m.rank, 'xp', m.xp)
       from ranked m where m.user_id = uid)
  into v_entries, v_me
  from ranked r;

  v_me := coalesce(v_me, jsonb_build_object('rank', null, 'xp', 0))
    || jsonb_build_object(
         'display_name',
         (select p.display_name from public.profiles p where p.id = uid));

  return jsonb_build_object(
    'week_start', v_start,
    'week_end', v_start + 6,
    'ends_at', ((v_start + 7)::timestamp at time zone 'Europe/Paris'),
    'entries', v_entries,
    'me', v_me
  );
end;
$$;

revoke execute on function public.weekly_leaderboard(integer) from public, anon;
grant execute on function public.weekly_leaderboard(integer) to authenticated;
