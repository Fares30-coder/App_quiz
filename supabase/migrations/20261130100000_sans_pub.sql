-- Tâche T23 : achat « sans pub » (ADR 0002, docs/decisions/0002-sans-pub.md).
--
-- - `entitlements` : droit « sans pub » du joueur, écrit seulement par le
--   webhook RevenueCat (Edge Function `revenuecat-webhook`, rôle
--   service_role) via `set_ads_removed()`. Le client lit sa ligne, n'écrit
--   jamais.
-- - `claim_weekly_freeze()` : 1 gel offert par semaine (ISO, Europe/Paris)
--   aux joueurs « sans pub », 2 en réserve au maximum. Le droit est lu dans
--   `entitlements`, jamais dans un paramètre client. Renvoie aussi
--   `ads_removed` : l'app s'en sert comme statut serveur (cache local).
--
-- Suppression de compte : les deux tables suivent `auth.users` (cascade).

-- Droit « sans pub » ----------------------------------------------------------

create table public.entitlements (
  user_id uuid primary key references auth.users (id) on delete cascade,
  ads_removed boolean not null default false,
  updated_at timestamptz not null default now()
);

comment on table public.entitlements is
  'Droit « sans pub » (RevenueCat, webhook). Lecture de sa ligne seulement ; écriture par set_ads_removed (service_role). T23.';

alter table public.entitlements enable row level security;
revoke all on table public.entitlements from public, anon, authenticated;
grant select on table public.entitlements to authenticated;

create policy "entitlements : lecture de sa ligne"
  on public.entitlements
  for select
  to authenticated
  using ((select auth.uid()) = user_id);

-- set_ads_removed(uid, ads_removed) -------------------------------------------
--
-- Appelée par l'Edge Function après relecture de l'état réel du joueur dans
-- RevenueCat (jamais le contenu brut de l'événement). Idempotente : upsert.
-- Renvoie faux si l'utilisateur n'existe pas (compte supprimé, identifiant
-- inconnu) : rien n'est écrit.

create function public.set_ads_removed(uid uuid, ads_removed boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if uid is null or ads_removed is null then
    raise exception 'paramètre manquant' using errcode = '22023';
  end if;
  if not exists (select 1 from auth.users u where u.id = uid) then
    return false;
  end if;
  insert into public.entitlements as e (user_id, ads_removed, updated_at)
  values (uid, ads_removed, now())
  on conflict (user_id) do update
    set ads_removed = excluded.ads_removed,
        updated_at = excluded.updated_at;
  return true;
end;
$$;

comment on function public.set_ads_removed(uuid, boolean) is
  'Droit « sans pub », écrit par le webhook RevenueCat (service_role seulement). T23.';

revoke execute on function public.set_ads_removed(uuid, boolean)
  from public, anon, authenticated;
grant execute on function public.set_ads_removed(uuid, boolean) to service_role;

-- Gels offerts chaque semaine -------------------------------------------------

create table public.weekly_freeze_grants (
  user_id uuid not null references auth.users (id) on delete cascade,
  -- Lundi de la semaine ISO (Europe/Paris) : 1 gel par semaine.
  week date not null,
  granted_at timestamptz not null default now(),
  primary key (user_id, week)
);

comment on table public.weekly_freeze_grants is
  'Gels offerts aux joueurs « sans pub » (claim_weekly_freeze), 1 par semaine. Aucun accès client.';

alter table public.weekly_freeze_grants enable row level security;
revoke all on table public.weekly_freeze_grants from public, anon, authenticated;

-- claim_weekly_freeze() -------------------------------------------------------
--
-- Logique dans `private.claim_weekly_freeze(uid, as_of)` (heure fixée par les
-- tests), appelée par la RPC publique avec auth.uid() et now().
--
-- Même règle que grant_rewarded_freeze (voir *_gel_pub.sql) : les jours
-- manqués jusqu'à la veille sont appliqués avant d'accorder le gel ; l'app
-- envoie d'abord ses quiz et journées hors ligne en attente.
--
-- Pas de rattrapage : une semaine sans appel est perdue. Si la réserve est
-- pleine, rien n'est noté : le gel pourra être pris plus tard dans la semaine.
--
-- Erreurs : 42501 non authentifié, P0002 profil absent.
--
-- Raisons de refus (pas d'erreur) :
-- - `not_entitled` : pas de droit « sans pub » (profil inchangé) ;
-- - `weekly_limit` : gel de la semaine déjà offert ;
-- - `full` : 2 gels déjà en réserve.
--
-- Retour : { ads_removed, granted, reason,
--            profile: { xp, streak, freezes, last_played_day, daily_goal,
--                       quiz_day, quiz_count, last_quiz_at } }

create function private.claim_weekly_freeze(uid uuid, as_of timestamptz)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  max_freezes constant integer := 2;
  history_weeks constant integer := 8;

  v_today date := (as_of at time zone 'Europe/Paris')::date;
  v_week date := date_trunc('week', v_today)::date;
  v_entitled boolean;
  v_reason text;
  v_streak integer;
  v_freezes integer;
  v_last date;
  v_missed integer;
  p public.profiles%rowtype;
begin
  if uid is null then
    raise exception 'non authentifié' using errcode = '42501';
  end if;
  if as_of is null then
    raise exception 'heure de référence manquante' using errcode = '22023';
  end if;

  -- Droit lu d'abord : appelée à chaque sync, la RPC ne verrouille le
  -- profil que pour les joueurs « sans pub ».
  select coalesce(
    (select e.ads_removed from public.entitlements e where e.user_id = uid),
    false
  ) into v_entitled;

  if v_entitled then
    -- Verrou : passe après (ou avant) un submit_quiz ou un gel concurrent.
    select * into p from public.profiles where id = uid for update;
  else
    select * into p from public.profiles where id = uid;
  end if;
  if not found then
    raise exception 'profil introuvable' using errcode = 'P0002';
  end if;

  if not v_entitled then
    v_reason := 'not_entitled';
  else
    -- Jours manqués jusqu'à la veille (même règle que grant_rewarded_freeze).
    v_streak := p.streak;
    v_freezes := least(p.freezes, max_freezes);
    v_last := p.last_played_day;
    if v_streak > 0 and v_last is not null then
      v_missed := (v_today - 1) - v_last;
      if v_missed > 0 then
        if v_missed > v_freezes then
          v_streak := 0;
        else
          v_freezes := v_freezes - v_missed;
          v_last := v_today - 1;
        end if;
      end if;
    end if;

    if exists (select 1 from public.weekly_freeze_grants g
               where g.user_id = uid and g.week = v_week) then
      v_reason := 'weekly_limit';
    elsif v_freezes >= max_freezes then
      v_reason := 'full';
    end if;

    if v_reason is null then
      insert into public.weekly_freeze_grants (user_id, week, granted_at)
      values (uid, v_week, as_of)
      on conflict (user_id, week) do nothing;
      -- Course impossible (verrou sur le profil), gardé par prudence.
      if found then
        v_freezes := v_freezes + 1;
      else
        v_reason := 'weekly_limit';
      end if;

      delete from public.weekly_freeze_grants g
       where g.user_id = uid and g.week < v_week - 7 * history_weeks;
    end if;

    -- Jours manqués appliqués même en cas de refus (état équivalent).
    if v_streak is distinct from p.streak
       or v_freezes is distinct from p.freezes
       or v_last is distinct from p.last_played_day then
      update public.profiles
         set streak = v_streak,
             freezes = v_freezes,
             last_played_day = v_last,
             updated_at = as_of
       where id = uid
      returning * into p;
    end if;
  end if;

  return jsonb_build_object(
    'ads_removed', v_entitled,
    'granted', v_reason is null,
    'reason', v_reason,
    'profile', jsonb_build_object(
      'xp', p.xp,
      'streak', p.streak,
      'freezes', p.freezes,
      'last_played_day', p.last_played_day,
      'daily_goal', p.daily_goal,
      'quiz_day', p.quiz_day,
      'quiz_count', p.quiz_count,
      'last_quiz_at', p.last_quiz_at
    )
  );
end;
$$;

revoke execute on function private.claim_weekly_freeze(uuid, timestamptz)
  from public, anon, authenticated;

create function public.claim_weekly_freeze()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := (select auth.uid());
begin
  if uid is null then
    raise exception 'non authentifié' using errcode = '42501';
  end if;
  return private.claim_weekly_freeze(uid, now());
end;
$$;

comment on function public.claim_weekly_freeze() is
  'Gel offert chaque semaine aux joueurs « sans pub » (2 en réserve au maximum) ; renvoie aussi le droit. T23.';

revoke execute on function public.claim_weekly_freeze() from public, anon;
grant execute on function public.claim_weekly_freeze() to authenticated;
