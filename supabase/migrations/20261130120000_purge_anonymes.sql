-- Tâche T14 : anti-abus des comptes anonymes.
--
-- Deux protections :
-- 1. Limite de débit des créations de comptes anonymes par IP : réglée dans
--    le Dashboard (Authentication > Rate Limits), voir supabase/README.md.
-- 2. Ici : purge quotidienne (pg_cron) des comptes anonymes inactifs, pour
--    ne pas garder des milliers de comptes fantômes (base, RGPD).
--
-- Compte purgé = anonyme (`is_anonymous`), sans droit « sans pub »
-- (`entitlements`, T23 : l'achat reste rattaché à ce compte) et dont la
-- dernière activité date de plus de :
-- - 30 jours s'il n'a jamais joué (`profiles.last_quiz_at` null : aucun quiz
--   soumis ni journée hors ligne validée) : rien à perdre ;
-- - 90 jours sinon.
-- Dernière activité = la plus récente de : création, dernière connexion,
-- dernier rafraîchissement de session (l'app ouverte rafraîchit son jeton),
-- dernier quiz. Un compte lié à Apple/Google (T12) n'est plus anonyme et
-- n'est jamais purgé.
--
-- Suppression dans auth.users : les données suivent par clé étrangère, comme
-- pour delete_account() (T13). Au plus 5 000 comptes par exécution pour ne
-- pas tenir de longs verrous ; le reste part les nuits suivantes.
--
-- Côté app : le rafraîchissement du jeton d'un compte purgé échoue, la
-- session locale est effacée et AuthService recrée un compte anonyme
-- (lib/backend/auth_service.dart).

create function private.purge_inactive_anonymous_users(
  p_now timestamptz default now(),
  p_limit integer default 5000
)
returns integer
language plpgsql
volatile
set search_path = ''
as $$
declare
  v_count integer;
begin
  with activity as (
    select u.id,
           greatest(
             u.created_at,
             u.last_sign_in_at,
             p.last_quiz_at,
             (select max(greatest(s.updated_at, s.refreshed_at at time zone 'UTC'))
                from auth.sessions s
               where s.user_id = u.id)
           ) as last_seen,
           p.last_quiz_at is null as never_played
      from auth.users u
      left join public.profiles p on p.id = u.id
     where u.is_anonymous
       -- Pré-filtre (résultat identique) : aucun compte de moins de 30 j.
       and u.created_at < p_now - interval '30 days'
       and not exists (select 1 from public.entitlements e where e.user_id = u.id)
  ),
  victims as (
    select a.id
      from activity a
     where a.last_seen < p_now - case when a.never_played
                                      then interval '30 days'
                                      else interval '90 days' end
     order by a.last_seen
     limit p_limit
  )
  delete from auth.users u
   using victims v
   where u.id = v.id;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

comment on function private.purge_inactive_anonymous_users(timestamptz, integer) is
  'Supprime les comptes anonymes inactifs (30 j sans jamais jouer, 90 j sinon), hors acheteurs « sans pub ». pg_cron, T14.';

revoke execute on function private.purge_inactive_anonymous_users(timestamptz, integer)
  from public, anon, authenticated;

-- 03:40 UTC chaque jour (cron.schedule remplace un job du même nom).
select cron.schedule(
  'purge-inactive-anonymous-users',
  '40 3 * * *',
  'select private.purge_inactive_anonymous_users()'
);
