-- Tests pgTAP de private.purge_inactive_anonymous_users() (T14) : seuls les
-- comptes anonymes inactifs (30 j sans jamais jouer, 90 j sinon), sans droit
-- « sans pub », sont supprimés ; droits ; job pg_cron.
-- Lancer en local : `supabase start` puis `supabase test db`.
--
-- Heure fixée : p_now = 2026-06-15 12:00 UTC.
begin;
create extension if not exists pgtap with schema extensions;

select plan(16);

-- Comptes (id ...14xx) :
-- a1 anonyme, créé il y a 40 j, jamais joué              -> purgé (> 30 j)
-- a2 anonyme, créé il y a 20 j, jamais joué              -> gardé
-- a3 anonyme, dernier quiz il y a 100 j                  -> purgé (> 90 j)
-- a4 anonyme, dernier quiz il y a 60 j                   -> gardé
-- a5 anonyme, créé il y a 200 j, session rafraîchie il y a 5 j -> gardé
-- a6 anonyme, créé il y a 200 j, acheteur « sans pub »   -> gardé
-- a7 non anonyme (lié), créé il y a 200 j                -> gardé
-- a8 anonyme, créé il y a 200 j, dernière connexion il y a 10 j -> gardé
insert into auth.users (id, aud, role, is_anonymous, created_at, last_sign_in_at)
values
  ('00000000-0000-0000-0000-0000000014a1', 'authenticated', 'authenticated', true,  '2026-05-06 12:00+00', null),
  ('00000000-0000-0000-0000-0000000014a2', 'authenticated', 'authenticated', true,  '2026-05-26 12:00+00', null),
  ('00000000-0000-0000-0000-0000000014a3', 'authenticated', 'authenticated', true,  '2025-11-27 12:00+00', null),
  ('00000000-0000-0000-0000-0000000014a4', 'authenticated', 'authenticated', true,  '2025-11-27 12:00+00', null),
  ('00000000-0000-0000-0000-0000000014a5', 'authenticated', 'authenticated', true,  '2025-11-27 12:00+00', null),
  ('00000000-0000-0000-0000-0000000014a6', 'authenticated', 'authenticated', true,  '2025-11-27 12:00+00', null),
  ('00000000-0000-0000-0000-0000000014a7', 'authenticated', 'authenticated', false, '2025-11-27 12:00+00', null),
  ('00000000-0000-0000-0000-0000000014a8', 'authenticated', 'authenticated', true,  '2025-11-27 12:00+00', '2026-06-05 12:00+00');

update public.profiles set last_quiz_at = '2026-03-07 12:00+00'
 where id = '00000000-0000-0000-0000-0000000014a3';
update public.profiles set last_quiz_at = '2026-04-16 12:00+00'
 where id = '00000000-0000-0000-0000-0000000014a4';

insert into auth.sessions (id, user_id, created_at, updated_at, refreshed_at)
values (gen_random_uuid(), '00000000-0000-0000-0000-0000000014a5',
        '2025-11-27 12:00+00', '2026-06-10 12:00+00', '2026-06-10 12:00');

insert into public.entitlements (user_id, ads_removed)
values ('00000000-0000-0000-0000-0000000014a6', true);

-- Quiz du compte a3 : doit partir avec lui (cascade).
insert into public.quiz_results (id, user_id, day, played_at, score, total, xp, xp_raw)
values (gen_random_uuid(), '00000000-0000-0000-0000-0000000014a3',
        '2026-03-07', '2026-03-07 12:00+00', 5, 10, 50, 50);

-- Droits -----------------------------------------------------------------------

select ok(
  not has_function_privilege('anon',
    'private.purge_inactive_anonymous_users(timestamptz, integer)', 'execute'),
  'anon : purge interdite'
);
select ok(
  not has_function_privilege('authenticated',
    'private.purge_inactive_anonymous_users(timestamptz, integer)', 'execute'),
  'authenticated : purge interdite'
);

-- Limite par exécution ---------------------------------------------------------

select is(
  private.purge_inactive_anonymous_users('2026-06-15 12:00+00', 1), 1,
  'limite : 1 compte au plus'
);

-- Purge ------------------------------------------------------------------------

select is(
  private.purge_inactive_anonymous_users('2026-06-15 12:00+00'), 1,
  'reste : 1 compte purgé'
);

select is((select count(*)::int from auth.users
            where id = '00000000-0000-0000-0000-0000000014a1'), 0,
          'a1 : jamais joué, 40 j : purgé');
select is((select count(*)::int from auth.users
            where id = '00000000-0000-0000-0000-0000000014a2'), 1,
          'a2 : jamais joué, 20 j : gardé');
select is((select count(*)::int from auth.users
            where id = '00000000-0000-0000-0000-0000000014a3'), 0,
          'a3 : dernier quiz il y a 100 j : purgé');
select is((select count(*)::int from public.profiles
            where id = '00000000-0000-0000-0000-0000000014a3'), 0,
          'a3 : profil supprimé');
select is((select count(*)::int from public.quiz_results
            where user_id = '00000000-0000-0000-0000-0000000014a3'), 0,
          'a3 : résultats supprimés');
select is((select count(*)::int from auth.users
            where id = '00000000-0000-0000-0000-0000000014a4'), 1,
          'a4 : dernier quiz il y a 60 j : gardé');
select is((select count(*)::int from auth.users
            where id = '00000000-0000-0000-0000-0000000014a5'), 1,
          'a5 : session rafraîchie il y a 5 j : gardé');
select is((select count(*)::int from auth.users
            where id = '00000000-0000-0000-0000-0000000014a6'), 1,
          'a6 : acheteur « sans pub » : gardé');
select is((select count(*)::int from auth.users
            where id = '00000000-0000-0000-0000-0000000014a7'), 1,
          'a7 : compte lié (non anonyme) : gardé');
select is((select count(*)::int from auth.users
            where id = '00000000-0000-0000-0000-0000000014a8'), 1,
          'a8 : connexion il y a 10 j : gardé');

select is(
  private.purge_inactive_anonymous_users('2026-06-15 12:00+00'), 0,
  'seconde exécution : plus rien à purger'
);

-- Job pg_cron ------------------------------------------------------------------

select is(
  (select schedule from cron.job where jobname = 'purge-inactive-anonymous-users'),
  '40 3 * * *',
  'job pg_cron quotidien à 03:40 UTC'
);

select * from finish();
rollback;
