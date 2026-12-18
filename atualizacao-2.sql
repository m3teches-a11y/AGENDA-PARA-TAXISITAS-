-- =====================================================================
--  ATUALIZAÇÃO 2 — quem vê quais viagens + logo do app
--  Cole este arquivo inteiro em: Supabase > SQL Editor > New query > Run
--  Pode rodar de novo sem problema.
-- =====================================================================

-- Cada pessoa pode "ver tudo" (padrão) ou "só as viagens escolhidas pelo administrador"
alter table public.profiles add column if not exists ver_tudo boolean not null default true;

create table if not exists public.acessos (
  user_id   uuid not null references auth.users(id) on delete cascade,
  viagem_id text not null,
  primary key (user_id, viagem_id)
);
alter table public.acessos enable row level security;
drop policy if exists a_admin on public.acessos;
create policy a_admin on public.acessos for all to authenticated
  using (public.meu_papel() = 'admin') with check (public.meu_papel() = 'admin');
drop policy if exists a_proprio on public.acessos;
create policy a_proprio on public.acessos for select to authenticated
  using (user_id = auth.uid());

-- Só o administrador muda papel, status, e-mail e "ver tudo".
create or replace function public.proteger_perfil()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if coalesce(public.meu_papel(),'') <> 'admin' and auth.uid() is not null then
    if new.role is distinct from old.role
       or new.ativo is distinct from old.ativo
       or new.ver_tudo is distinct from old.ver_tudo
       or new.email is distinct from old.email
       or new.id is distinct from old.id then
      raise exception 'Somente o administrador pode mudar isso.';
    end if;
  end if;
  return new;
end $$;

-- Quem pode ver uma viagem
create or replace function public.pode_ver(vid text)
returns boolean language sql stable security definer set search_path = public as $$
  select case public.meu_papel()
    when 'admin' then true
    when 'atendente' then true
    when 'motorista' then
      coalesce((select ver_tudo from public.profiles where id = auth.uid()), true)
      or exists (select 1 from public.acessos a where a.user_id = auth.uid() and a.viagem_id = vid)
    else false end
$$;

drop policy if exists v_ler on public.viagens;
create policy v_ler on public.viagens for select to authenticated
  using (public.pode_ver(id));
drop policy if exists o_ler on public.ocupacao;
create policy o_ler on public.ocupacao for select to authenticated
  using (public.pode_ver(split_part(chave, '@', 1)));

-- Configurações do app (logo do app)
create table if not exists public.config (
  chave text primary key,
  valor text
);
alter table public.config enable row level security;
drop policy if exists cfg_ler on public.config;
create policy cfg_ler on public.config for select to anon, authenticated using (true);
drop policy if exists cfg_admin on public.config;
create policy cfg_admin on public.config for all to authenticated
  using (public.meu_papel() = 'admin') with check (public.meu_papel() = 'admin');

-- Logo do app: só o administrador troca (pasta "app" do armazenamento)
drop policy if exists logos_app_enviar on storage.objects;
create policy logos_app_enviar on storage.objects for insert to authenticated
  with check (bucket_id = 'logos' and (storage.foldername(name))[1] = 'app' and public.meu_papel() = 'admin');
drop policy if exists logos_app_trocar on storage.objects;
create policy logos_app_trocar on storage.objects for update to authenticated
  using (bucket_id = 'logos' and (storage.foldername(name))[1] = 'app' and public.meu_papel() = 'admin');
drop policy if exists logos_app_apagar on storage.objects;
create policy logos_app_apagar on storage.objects for delete to authenticated
  using (bucket_id = 'logos' and (storage.foldername(name))[1] = 'app' and public.meu_papel() = 'admin');

grant select on public.config to anon;
grant select, insert, update, delete on public.acessos, public.config to authenticated;
