-- Une seule identité Apple ou Google par compte (T12b, décision du
-- 2026-12-05, audit sécurité).
--
-- L'app ne propose qu'une liaison par compte ; ce déclencheur l'impose aussi
-- au serveur, pour un appel direct à l'API Auth (`link_identity`). Raison :
-- un compte lié à Apple ne doit jamais s'ouvrir sur Android via Google, où
-- Apple ne peut pas être redemandé pour révoquer son jeton à la suppression
-- (T13, Edge Function `delete-account`).
--
-- Refus : l'API Auth renvoie une erreur serveur, l'app affiche un échec de
-- liaison. Les identités anonymes ne passent pas par `auth.identities`.

create function private.une_seule_identite()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.provider in ('apple', 'google') and exists (
    select 1
      from auth.identities i
     where i.user_id = new.user_id
       and i.provider in ('apple', 'google')
       and i.provider <> new.provider
  ) then
    raise exception 'une seule identité Apple ou Google par compte'
      using errcode = '23505';
  end if;
  return new;
end;
$$;

comment on function private.une_seule_identite() is
  'Déclencheur : refuse une 2e identité Apple/Google sur un compte. T12b.';

revoke execute on function private.une_seule_identite() from public, anon, authenticated;

create trigger une_seule_identite
  before insert on auth.identities
  for each row execute function private.une_seule_identite();
