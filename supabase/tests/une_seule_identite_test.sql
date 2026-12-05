-- Tests pgTAP : une seule identité Apple ou Google par compte (T12b).
-- Lancer en local : `supabase start` puis `supabase test db`.
begin;
create extension if not exists pgtap with schema extensions;

select plan(6);

insert into auth.users (id, aud, role)
values ('00000000-0000-0000-0000-0000000001a1', 'authenticated', 'authenticated'),
       ('00000000-0000-0000-0000-0000000001b1', 'authenticated', 'authenticated');

create function pg_temp.lier(uid uuid, fournisseur text, sub text)
returns void language sql as $$
  insert into auth.identities
    (provider_id, user_id, identity_data, provider, created_at, updated_at)
  values (sub, uid, jsonb_build_object('sub', sub), fournisseur, now(), now());
$$;

select lives_ok(
  $$select pg_temp.lier('00000000-0000-0000-0000-0000000001a1', 'apple', 'apple-a')$$,
  'A : première liaison (Apple) acceptée'
);
select throws_ok(
  $$select pg_temp.lier('00000000-0000-0000-0000-0000000001a1', 'google', 'google-a')$$,
  '23505', 'une seule identité Apple ou Google par compte',
  'A : Google refusé après Apple'
);
select lives_ok(
  $$select pg_temp.lier('00000000-0000-0000-0000-0000000001b1', 'google', 'google-b')$$,
  'B : Google accepté'
);
select throws_ok(
  $$select pg_temp.lier('00000000-0000-0000-0000-0000000001b1', 'apple', 'apple-b')$$,
  '23505', 'une seule identité Apple ou Google par compte',
  'B : Apple refusé après Google'
);
select lives_ok(
  $$select pg_temp.lier('00000000-0000-0000-0000-0000000001b1', 'email', 'b@exemple.fr')$$,
  'autres fournisseurs non concernés'
);
select ok(
  not has_function_privilege('authenticated', 'private.une_seule_identite()', 'execute'),
  'fonction du déclencheur non appelable par les clients'
);

select * from finish();
rollback;
