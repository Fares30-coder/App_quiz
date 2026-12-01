-- T38 : non-répétition des questions sur 30 jours.
--
-- - `private.question_history` (user_id, question_id, seen_at) : dernière
--   fois qu'une question a été servie à un joueur (heure serveur). Remplie
--   par un déclencheur sur `quiz_session_questions` quand une question est
--   servie (`served_at` renseigné, par start_quiz ou next_question), défi du
--   jour compris. Une question jamais servie (quiz abandonné avant) n'est pas
--   marquée vue.
-- - start_quiz() (modes mix et catégorie) tire d'abord les questions jamais
--   vues ou vues il y a plus de 30 jours, au hasard ; si le stock est épuisé,
--   complète avec celles vues il y a le plus longtemps (par jour). Le défi du jour est
--   inchangé (même quiz pour tous).
-- - Purge quotidienne (pg_cron) des lignes de plus de 30 jours.
-- - Schéma `private` : aucun accès client (RLS sans policy, aucun droit).

-- Historique ----------------------------------------------------------------

create table private.question_history (
  user_id uuid not null references auth.users (id) on delete cascade,
  question_id text not null references public.questions (id) on delete cascade,
  -- Dernière fois que la question a été servie à ce joueur.
  seen_at timestamptz not null,
  primary key (user_id, question_id)
);

comment on table private.question_history is
  'Questions servies à chaque joueur depuis 30 jours (non-répétition, T38). Aucun accès client.';

-- Purge quotidienne.
create index question_history_seen_at_idx
  on private.question_history (seen_at);

alter table private.question_history enable row level security;
revoke all on table private.question_history from public, anon, authenticated;

-- Question servie : enregistrée (ou rafraîchie) pour le joueur du quiz.
create function private.record_question_seen()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.served_at is null
     or (tg_op = 'UPDATE' and old.served_at is not null) then
    return null;
  end if;
  insert into private.question_history (user_id, question_id, seen_at)
  select qs.user_id, new.question_id, new.served_at
    from public.quiz_sessions qs
   where qs.id = new.quiz_id
  on conflict (user_id, question_id)
    do update set seen_at = greatest(private.question_history.seen_at,
                                     excluded.seen_at);
  return null;
end;
$$;

revoke execute on function private.record_question_seen()
  from public, anon, authenticated;

create trigger quiz_session_questions_seen_insert
  after insert on public.quiz_session_questions
  for each row when (new.served_at is not null)
  execute function private.record_question_seen();

create trigger quiz_session_questions_seen_update
  after update of served_at on public.quiz_session_questions
  for each row when (old.served_at is null and new.served_at is not null)
  execute function private.record_question_seen();

-- Questions déjà servies (sessions des 2 derniers jours, pas encore purgées).
insert into private.question_history (user_id, question_id, seen_at)
select qs.user_id, sq.question_id, max(sq.served_at)
  from public.quiz_session_questions sq
  join public.quiz_sessions qs on qs.id = sq.quiz_id
 where sq.served_at is not null
 group by qs.user_id, sq.question_id
on conflict (user_id, question_id) do nothing;

-- Purge (> 30 jours) -------------------------------------------------------------

create function private.purge_question_history()
returns integer
language plpgsql
volatile
set search_path = ''
as $$
declare
  v_count integer;
begin
  delete from private.question_history h
   where h.seen_at < now() - interval '30 days';
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

revoke execute on function private.purge_question_history()
  from public, anon, authenticated;

-- 03:45 UTC chaque jour (cron.schedule remplace un job du même nom).
select cron.schedule(
  'purge-question-history',
  '45 3 * * *',
  'select private.purge_question_history()'
);

-- start_quiz() ---------------------------------------------------------------
--
-- Identique à *_questions_serveur.sql, sauf le tirage des modes mix et
-- catégorie (non-répétition ci-dessus).
create or replace function public.start_quiz(mode text, category text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
-- `mode` / `category` non qualifiés (on conflict ... where mode) = colonnes.
#variable_conflict use_column
declare
  quiz_length constant integer := 10;
  max_sessions_per_hour constant integer := 30;
  max_unsubmitted_per_day constant integer := 10;
  session_ttl constant interval := interval '30 minutes';
  -- Sessions conservées 2 jours (submit_quiz accepte 6 h après la fin).
  session_retention constant interval := interval '2 days';
  -- Fenêtre de non-répétition (T38).
  v_recent_since timestamptz := now() - interval '30 days';

  uid uuid := (select auth.uid());
  v_mode text := start_quiz.mode;
  v_category text := start_quiz.category;
  v_today date := (now() at time zone 'Europe/Paris')::date;
  -- Début et fin du jour Europe/Paris (changement d'heure compris).
  v_day_start timestamptz := v_today::timestamp at time zone 'Europe/Paris';
  v_day_end timestamptz := (v_today + 1)::timestamp at time zone 'Europe/Paris';
  v_ids text[];
  v_resumed boolean := false;
  v_answered integer;
  v_position integer;
  s public.quiz_sessions%rowtype;
  r public.quiz_results%rowtype;
begin
  if uid is null then
    raise exception 'non authentifié' using errcode = '42501';
  end if;
  if v_mode is null or v_mode not in ('daily', 'category', 'mix')
     or (v_mode = 'category') <> (v_category is not null)
     or (v_category is not null and v_category not in
         ('histoire', 'geo', 'sciences', 'arts', 'sport', 'actu', 'divers')) then
    raise exception 'mode ou catégorie invalide' using errcode = '22023';
  end if;

  -- Verrou sur le profil : les départs d'un même joueur passent un à un
  -- (limites fiables, pas deux défis du jour en parallèle).
  perform 1 from public.profiles p where p.id = uid for update;
  if not found then
    raise exception 'profil introuvable' using errcode = 'P0002';
  end if;

  -- Défi du jour déjà commencé aujourd'hui : reprise (aucune limite, rien
  -- de créé).
  -- Verrou sur la session (même ordre que answer_question/next_question).
  if v_mode = 'daily' then
    select * into s from public.quiz_sessions qs
     where qs.user_id = uid and qs.mode = 'daily' and qs.challenge_day = v_today
       for update;
    v_resumed := found;
  end if;

  if not v_resumed then
    if (select count(*) from public.quiz_sessions qs
        where qs.user_id = uid and qs.started_at > now() - interval '1 hour')
       >= max_sessions_per_hour then
      raise exception 'trop de quiz commencés en une heure, réessayer plus tard'
        using errcode = 'PT429';
    end if;
    if (select count(*) from public.quiz_sessions qs
        where qs.user_id = uid and qs.submitted_at is null
          and qs.started_at >= v_day_start)
       >= max_unsubmitted_per_day then
      raise exception 'trop de quiz abandonnés aujourd''hui, réessayer demain'
        using errcode = 'PT429';
    end if;

    -- Ménage : anciennes sessions de ce joueur (purge globale :
    -- purge_quiz_sessions(), chaque nuit).
    delete from public.quiz_sessions qs
     where qs.user_id = uid and qs.started_at < now() - session_retention;

    if v_mode = 'daily' then
      v_ids := public.ensure_daily_challenge(v_today);
    else
      -- Non-répétition (T38) : d'abord les questions jamais vues ou vues
      -- il y a plus de 30 jours (au hasard), puis, si le stock est épuisé,
      -- celles vues il y a le plus longtemps (par jour, au hasard dans un
      -- même jour) ; ordre final mélangé : un quiz déjà joué ne revient pas
      -- à l'identique, dans le même ordre.
      select array_agg(t.id order by random()) into v_ids
        from (select q.id from public.questions q
                left join private.question_history h
                  on h.user_id = uid and h.question_id = q.id
               where q.active
                 and (v_category is null or q.category = v_category)
               order by coalesce(h.seen_at >= v_recent_since, false),
                        case when h.seen_at >= v_recent_since
                             then date_trunc('day', h.seen_at) end,
                        random()
               limit quiz_length) t;
    end if;
    if v_ids is null or cardinality(v_ids) <> quiz_length
       or (select count(*) from public.questions q
            where q.id = any (v_ids) and q.active) <> quiz_length then
      raise exception 'pas assez de questions pour ce quiz' using errcode = 'P0002';
    end if;

    -- Défi du jour : valable jusqu'à minuit (Europe/Paris), au moins 30 min.
    insert into public.quiz_sessions
      (user_id, mode, category, challenge_day, expires_at)
    values
      (uid, v_mode, v_category,
       case when v_mode = 'daily' then v_today end,
       case when v_mode = 'daily'
            then greatest(now() + session_ttl, v_day_end)
            else now() + session_ttl end)
    on conflict (user_id, challenge_day) where mode = 'daily' do nothing
    returning * into s;

    if found then
      -- Réponses mélangées pour ce joueur, question par question (la
      -- sous-requête dépend de `t.ord` pour être réévaluée à chaque ligne).
      insert into public.quiz_session_questions
        (quiz_id, position, question_id, answer_order)
      select s.id, t.ord, t.qid,
             (select array_agg(i::smallint order by random())
                from generate_series(0, 3) i
               where t.ord is not null)
        from unnest(v_ids) with ordinality as t (qid, ord);
    else
      -- Course (ne devrait pas arriver grâce au verrou) : défi créé
      -- entre-temps, on le reprend.
      select * into s from public.quiz_sessions qs
       where qs.user_id = uid and qs.mode = 'daily' and qs.challenge_day = v_today
         for update;
      v_resumed := true;
    end if;
  end if;

  if s.submitted_at is not null then
    select * into r from public.quiz_results qr where qr.id = s.id;
    raise exception 'défi du jour déjà joué'
      using errcode = '23505',
            detail = jsonb_build_object('score', r.score, 'total', r.total)::text;
  end if;

  -- Question en cours : la première sans réponse (réponses dans l'ordre).
  -- Servie maintenant si elle ne l'était pas ; sinon (reprise) son heure
  -- d'envoi d'origine est gardée.
  select count(*) into v_answered
    from public.quiz_session_questions x
   where x.quiz_id = s.id and x.answered_at is not null;
  if v_answered < quiz_length then
    v_position := v_answered + 1;
    update public.quiz_session_questions x
       set served_at = now()
     where x.quiz_id = s.id and x.position = v_position
       and x.served_at is null;
  end if;

  return jsonb_build_object(
    'quiz_id', s.id,
    'mode', s.mode,
    'category', s.category,
    'day', s.challenge_day,
    'expires_at', s.expires_at,
    'resumed', v_resumed,
    'total', quiz_length,
    'position', v_position,
    'seconds_left', public.question_seconds_left(s.id, v_position),
    'questions', (
      select jsonb_agg(public.served_question_json(s.id, p) order by p)
        from generate_series(1, least(v_answered + 1, quiz_length)) p
    )
  );
end;
$$;

revoke execute on function public.start_quiz(text, text) from public, anon;
grant execute on function public.start_quiz(text, text) to authenticated;
