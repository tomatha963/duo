-- Duo : budget de couple
-- Un foyer (household) réunit deux personnes au plus.
-- items         : données partagées du foyer (dépenses, objectifs, abonnements…), lisibles par les membres du foyer.
-- private_items : données privées d'une personne (dépenses secrètes, détails des surprises), lisibles par elle seule.

create table public.households (
  id uuid primary key default gen_random_uuid(),
  code text unique not null,
  created_at timestamptz not null default now()
);

create table public.household_members (
  household_id uuid not null references public.households on delete cascade,
  user_id uuid not null unique references auth.users on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (household_id, user_id)
);

create table public.items (
  household_id uuid not null references public.households on delete cascade,
  col text not null check (col in ('members','tx','goals','subs','wish','feed','cfg')),
  id text not null check (length(id) between 1 and 80),
  data jsonb not null,
  updated_at timestamptz not null default now(),
  primary key (household_id, col, id)
);

create table public.private_items (
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  id text not null check (length(id) between 1 and 80),
  data jsonb not null,
  updated_at timestamptz not null default now(),
  primary key (user_id, id)
);

create table public.push_subs (
  endpoint text primary key,
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  sub jsonb not null,
  created_at timestamptz not null default now()
);

create or replace function public.touch() returns trigger language plpgsql as $$
begin new.updated_at = now(); return new; end $$;
create trigger items_touch before update on public.items for each row execute function public.touch();
create trigger private_touch before update on public.private_items for each row execute function public.touch();

-- Foyer de l'utilisateur connecté (security definer pour éviter la récursion des règles)
create or replace function public.my_household() returns uuid
language sql stable security definer set search_path = public as $$
  select household_id from public.household_members where user_id = auth.uid()
$$;

alter table public.households enable row level security;
alter table public.household_members enable row level security;
alter table public.items enable row level security;
alter table public.private_items enable row level security;
alter table public.push_subs enable row level security;

create policy "foyer lisible par ses membres" on public.households
  for select to authenticated using (id = public.my_household());
create policy "membres lisibles par le foyer" on public.household_members
  for select to authenticated using (household_id = public.my_household());
create policy "données du foyer" on public.items
  for all to authenticated
  using (household_id = public.my_household())
  with check (household_id = public.my_household());
create policy "données privées" on public.private_items
  for all to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());
create policy "mes appareils" on public.push_subs
  for all to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());

-- Créer un foyer : renvoie le code à donner à son ou sa partenaire
create or replace function public.create_household() returns text
language plpgsql security definer set search_path = public as $$
declare hid uuid; c text;
begin
  if auth.uid() is null then raise exception 'Non connecté'; end if;
  if exists (select 1 from household_members where user_id = auth.uid()) then
    raise exception 'Vous avez déjà un foyer';
  end if;
  c := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));
  insert into households (code) values (c) returning id into hid;
  insert into household_members (household_id, user_id) values (hid, auth.uid());
  return c;
end $$;

-- Rejoindre un foyer avec son code (deux personnes au plus)
create or replace function public.join_household(p_code text) returns uuid
language plpgsql security definer set search_path = public as $$
declare hid uuid;
begin
  if auth.uid() is null then raise exception 'Non connecté'; end if;
  if exists (select 1 from household_members where user_id = auth.uid()) then
    raise exception 'Vous avez déjà un foyer';
  end if;
  select id into hid from households where code = upper(trim(p_code));
  if hid is null then raise exception 'Code inconnu'; end if;
  if (select count(*) from household_members where household_id = hid) >= 2 then
    raise exception 'Ce foyer est déjà complet';
  end if;
  insert into household_members (household_id, user_id) values (hid, auth.uid());
  return hid;
end $$;

revoke execute on function public.create_household() from public, anon;
revoke execute on function public.join_household(text) from public, anon;
revoke execute on function public.my_household() from public, anon;
grant execute on function public.create_household() to authenticated;
grant execute on function public.join_household(text) to authenticated;
grant execute on function public.my_household() to authenticated;

-- Droits explicites (les règles RLS ci-dessus filtrent ensuite ligne par ligne)
revoke all on public.households, public.household_members, public.items, public.private_items, public.push_subs from anon;
grant select on public.households, public.household_members to authenticated;
grant select, insert, update, delete on public.items, public.private_items, public.push_subs to authenticated;

-- Temps réel : synchronisation instantanée entre vos deux téléphones
alter publication supabase_realtime add table public.items, public.private_items;
