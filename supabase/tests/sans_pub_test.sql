-- Tests pgTAP de l'achat « sans pub » (T23) : droit `entitlements` écrit
-- par set_ads_removed (service_role), gel offert chaque semaine
-- (claim_weekly_freeze).
-- Lancer en local : `supabase start` puis `supabase test db`.
--
-- Heure fixée via private.claim_weekly_freeze : mercredi 2026-06-17
-- (semaine du lundi 2026-06-15, Europe/Paris), sauf pour la RPC publique.
begin;
create extension if not exists pgtap with schema extensions;

select plan(31);

insert into auth.users (id, aud, role)
values
  ('00000000-0000-0000-0000-0000000023a1', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-0000000023b1', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-0000000023c1', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-0000000023d1', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-0000000023e1', 'authenticated', 'authenticated');

-- A : pas de droit, 0 gel.
-- B : « sans pub », série à jour, 0 gel.
update public.profiles
   set streak = 4, freezes = 0, last_played_day = '2026-06-16'
 where id = '00000000-0000-0000-0000-0000000023b1';
-- C : « sans pub », réserve pleine.
update public.profiles
   set streak = 0, freezes = 2
 where id = '00000000-0000-0000-0000-0000000023c1';
-- D : « sans pub », 2 jours manqués, 2 gels (consommés puis 1 offert).
update public.profiles
   set streak = 9, freezes = 2, last_played_day = '2026-06-14'
 where id = '00000000-0000-0000-0000-0000000023d1';

-- Droits ---------------------------------------------------------------------

select ok(
  not has_function_privilege('anon', 'public.set_ads_removed(uuid, boolean)', 'execute')
  and not has_function_privilege('authenticated', 'public.set_ads_removed(uuid, boolean)', 'execute')
  and not has_function_privilege('public', 'public.set_ads_removed(uuid, boolean)', 'execute'),
  'seul service_role peut écrire le droit (anon, authenticated, public refusés)'
);

select ok(
  has_function_privilege('service_role', 'public.set_ads_removed(uuid, boolean)', 'execute'),
  'service_role peut appeler set_ads_removed'
);

select ok(
  not has_table_privilege('authenticated', 'public.entitlements', 'insert')
  and not has_table_privilege('authenticated', 'public.entitlements', 'update')
  and not has_table_privilege('authenticated', 'public.entitlements', 'delete')
  and not has_table_privilege('anon', 'public.entitlements', 'select'),
  'entitlements : aucune écriture client, pas de lecture anon'
);

select ok(
  not has_table_privilege('authenticated', 'public.weekly_freeze_grants', 'select')
  and not has_table_privilege('authenticated', 'public.weekly_freeze_grants', 'insert'),
  'weekly_freeze_grants : aucun accès client'
);

select ok(
  has_function_privilege('authenticated', 'public.claim_weekly_freeze()', 'execute')
  and not has_function_privilege('anon', 'public.claim_weekly_freeze()', 'execute'),
  'claim_weekly_freeze : authenticated oui, anon non'
);

select ok(
  not has_function_privilege('authenticated', 'private.claim_weekly_freeze(uuid, timestamptz)', 'execute'),
  'la version à heure fixée n''est pas appelable par le client'
);

-- set_ads_removed -----------------------------------------------------------

select is(
  public.set_ads_removed('00000000-0000-0000-0000-00000000ffff', true),
  false,
  'utilisateur inconnu : rien n''est écrit'
);

select is(
  (select count(*)::int from public.entitlements
    where user_id = '00000000-0000-0000-0000-00000000ffff'),
  0,
  'aucune ligne pour un utilisateur inconnu'
);

select is(
  public.set_ads_removed('00000000-0000-0000-0000-0000000023b1', true),
  true,
  'droit accordé à B'
);
select public.set_ads_removed('00000000-0000-0000-0000-0000000023c1', true);
select public.set_ads_removed('00000000-0000-0000-0000-0000000023d1', true);
select public.set_ads_removed('00000000-0000-0000-0000-0000000023e1', true);

-- Idempotent, puis retrait (remboursement) et nouvel accord.
select public.set_ads_removed('00000000-0000-0000-0000-0000000023b1', true);
select public.set_ads_removed('00000000-0000-0000-0000-0000000023b1', false);
select is(
  (select ads_removed from public.entitlements
    where user_id = '00000000-0000-0000-0000-0000000023b1'),
  false,
  'retrait du droit (remboursement)'
);
select public.set_ads_removed('00000000-0000-0000-0000-0000000023b1', true);
select is(
  (select count(*)::int from public.entitlements
    where user_id = '00000000-0000-0000-0000-0000000023b1'),
  1,
  'une seule ligne par joueur (upsert)'
);

select throws_ok(
  $$ select public.set_ads_removed(null, true) $$,
  '22023', null,
  'identifiant manquant refusé'
);

-- RLS : lecture de sa propre ligne seulement ----------------------------------

set local role authenticated;
set local "request.jwt.claims" to '{"sub":"00000000-0000-0000-0000-0000000023b1","role":"authenticated"}';

select is(
  (select count(*)::int from public.entitlements),
  1,
  'B ne voit que sa ligne'
);
select is(
  (select user_id from public.entitlements),
  '00000000-0000-0000-0000-0000000023b1'::uuid,
  'la ligne visible est celle de B'
);
select throws_ok(
  $$ update public.entitlements set ads_removed = true
      where user_id = '00000000-0000-0000-0000-0000000023a1' $$,
  '42501', null,
  'le client ne peut pas modifier un droit'
);
select throws_ok(
  $$ insert into public.entitlements (user_id, ads_removed)
     values ('00000000-0000-0000-0000-0000000023a1', true) $$,
  '42501', null,
  'le client ne peut pas se donner le droit'
);

reset role;

-- claim_weekly_freeze --------------------------------------------------------

-- A : pas de droit.
select is(
  private.claim_weekly_freeze('00000000-0000-0000-0000-0000000023a1', '2026-06-17 12:00:00+02')
    - 'profile',
  '{"ads_removed": false, "granted": false, "reason": "not_entitled"}'::jsonb,
  'sans droit : refus not_entitled'
);
select is(
  (select freezes::int from public.profiles where id = '00000000-0000-0000-0000-0000000023a1'),
  0,
  'sans droit : aucun gel'
);

-- B : gel offert, puis limite de la semaine, puis semaine suivante.
select is(
  private.claim_weekly_freeze('00000000-0000-0000-0000-0000000023b1', '2026-06-17 12:00:00+02')
    - 'profile',
  '{"ads_removed": true, "granted": true, "reason": null}'::jsonb,
  'sans pub : gel offert'
);
select is(
  (select freezes::int from public.profiles where id = '00000000-0000-0000-0000-0000000023b1'),
  1,
  'un gel en réserve'
);
select is(
  private.claim_weekly_freeze('00000000-0000-0000-0000-0000000023b1', '2026-06-21 23:00:00+02')
    ->> 'reason',
  'weekly_limit',
  'dimanche soir : même semaine, refusé'
);
select is(
  (select week from public.weekly_freeze_grants
    where user_id = '00000000-0000-0000-0000-0000000023b1'),
  '2026-06-15'::date,
  'semaine notée au lundi'
);
-- Lundi suivant 00 h 30 à Paris (dimanche 22 h 30 UTC) : nouvelle semaine.
-- B a joué la veille : pas de jour manqué.
update public.profiles set last_played_day = '2026-06-21'
 where id = '00000000-0000-0000-0000-0000000023b1';
select is(
  private.claim_weekly_freeze('00000000-0000-0000-0000-0000000023b1', '2026-06-21 22:30:00+00')
    ->> 'granted',
  'true',
  'lundi heure de Paris : nouveau gel'
);
select is(
  (select freezes::int from public.profiles where id = '00000000-0000-0000-0000-0000000023b1'),
  2,
  'deux gels en réserve'
);

-- C : réserve pleine, rien de noté (le gel reste disponible dans la semaine).
select is(
  private.claim_weekly_freeze('00000000-0000-0000-0000-0000000023c1', '2026-06-17 12:00:00+02')
    ->> 'reason',
  'full',
  'réserve pleine : refusé'
);
select is(
  (select count(*)::int from public.weekly_freeze_grants
    where user_id = '00000000-0000-0000-0000-0000000023c1'),
  0,
  'réserve pleine : semaine non consommée'
);

-- D : 2 jours manqués (15 et 16) couverts par 2 gels, puis 1 gel offert.
select is(
  (private.claim_weekly_freeze('00000000-0000-0000-0000-0000000023d1', '2026-06-17 12:00:00+02')
    -> 'profile') - array['xp', 'daily_goal', 'quiz_day', 'quiz_count', 'last_quiz_at'],
  '{"streak": 9, "freezes": 1, "last_played_day": "2026-06-16"}'::jsonb,
  'jours manqués appliqués, puis gel offert'
);

-- E : profil absent.
delete from public.profiles where id = '00000000-0000-0000-0000-0000000023e1';
select throws_ok(
  $$ select private.claim_weekly_freeze('00000000-0000-0000-0000-0000000023e1', '2026-06-17 12:00:00+02') $$,
  'P0002', null,
  'profil absent : erreur'
);

-- RPC publique ---------------------------------------------------------------

set local role authenticated;
set local "request.jwt.claims" to '{"sub":"00000000-0000-0000-0000-0000000023a1","role":"authenticated"}';
select is(
  public.claim_weekly_freeze() ->> 'reason',
  'not_entitled',
  'RPC publique : utilise auth.uid()'
);
reset role;

set local role authenticated;
set local "request.jwt.claims" to '{"role":"authenticated"}';
select throws_ok(
  $$ select public.claim_weekly_freeze() $$,
  '42501', null,
  'RPC publique sans utilisateur : refusée'
);
reset role;

-- Suppression de compte : cascade -------------------------------------------

delete from auth.users where id = '00000000-0000-0000-0000-0000000023b1';
select is(
  (select count(*)::int from public.entitlements
    where user_id = '00000000-0000-0000-0000-0000000023b1')
  + (select count(*)::int from public.weekly_freeze_grants
    where user_id = '00000000-0000-0000-0000-0000000023b1'),
  0,
  'droit et gels offerts supprimés avec le compte'
);

select finish();
rollback;
