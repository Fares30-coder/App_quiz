-- Suppression de compte par l'Edge Function `delete-account` (T13).
--
-- La fonction supprime le client RevenueCat, révoque le jeton Apple
-- (TN3194) d'un compte lié, puis l'utilisateur par l'API Auth admin ; les
-- données suivent par clé étrangère, comme avant. L'ancienne RPC
-- `delete_account()` est retirée : appelée directement, elle sautait la
-- révocation Apple et la suppression RevenueCat.
drop function public.delete_account();

-- Plafond d'essais Apple (audit T13) ---------------------------------------
--
-- Chaque essai de suppression d'un compte lié à Apple appelle Apple
-- (`/auth/token`). `note_delete_attempt(uid)` (service_role seulement)
-- enregistre l'essai et renvoie faux au-delà de 5 essais en une heure : la
-- fonction répond alors 429 sans appeler Apple. Lignes supprimées avec le
-- compte (cascade) ; les plus vieilles d'une heure sont purgées à chaque
-- appel du même joueur.

create table private.delete_attempts (
  user_id uuid not null references auth.users (id) on delete cascade,
  at timestamptz not null default now()
);

create index delete_attempts_user_at on private.delete_attempts (user_id, at);

alter table private.delete_attempts enable row level security;
revoke all on table private.delete_attempts from public, anon, authenticated;

create function public.note_delete_attempt(uid uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  recent int;
begin
  if uid is null then
    raise exception 'paramètre manquant' using errcode = '22023';
  end if;
  delete from private.delete_attempts
   where user_id = uid and at < now() - interval '1 hour';
  select count(*) into recent from private.delete_attempts where user_id = uid;
  if recent >= 5 then
    return false;
  end if;
  insert into private.delete_attempts (user_id) values (uid);
  return true;
end;
$$;

comment on function public.note_delete_attempt(uuid) is
  'Essai de suppression Apple : faux au-delà de 5 par heure. service_role (Edge Function delete-account). T13.';

revoke execute on function public.note_delete_attempt(uuid) from public, anon, authenticated;
grant execute on function public.note_delete_attempt(uuid) to service_role;
