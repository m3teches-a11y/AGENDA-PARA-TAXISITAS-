-- =====================================================================
--  AGENDA DO TÁXI — configuração do banco (Supabase)
--  Cole este arquivo inteiro em: Supabase > SQL Editor > New query > Run
--  Pode rodar de novo sem problema (não apaga dados).
-- =====================================================================

-- ---------- Perfis (um por usuário) ----------
create table if not exists public.profiles (
  id         uuid primary key references auth.users(id) on delete cascade,
  email      text not null,
  nome       text,
  role       text not null default 'pendente'
             check (role in ('pendente','motorista','atendente','admin')),
  ativo      boolean not null default true,
  logo_url   text,
  created_at timestamptz not null default now()
);

-- ---------- Convites (o administrador "cria" o usuário pelo e-mail) ----------
create table if not exists public.convites (
  email      text primary key,
  role       text not null check (role in ('motorista','atendente','admin')),
  created_at timestamptz not null default now()
);

-- ---------- Agenda ----------
create table if not exists public.viagens (
  id         text primary key,
  data       jsonb not null,
  updated_at timestamptz not null default now()
);

create table if not exists public.ocupacao (
  chave      text primary key,          -- "idDaViagem@AAAA-MM-DD"
  data       jsonb not null,
  updated_at timestamptz not null default now()
);

-- ---------- Sugestões ----------
create table if not exists public.sugestoes (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null default auth.uid() references auth.users(id) on delete cascade,
  user_nome  text,
  texto      text not null check (char_length(texto) between 3 and 2000),
  status     text not null default 'nova'
             check (status in ('nova','aprovada','recusada','feita')),
  created_at timestamptz not null default now()
);

-- ---------- Funções de apoio ----------
create or replace function public.meu_papel()
returns text language sql stable security definer set search_path = public as $$
  select case when ativo then role else 'pendente' end
  from public.profiles where id = auth.uid()
$$;

-- Novo usuário: cria o perfil; se o e-mail foi convidado, já entra com o papel combinado.
create or replace function public.novo_usuario()
returns trigger language plpgsql security definer set search_path = public as $$
declare papel text;
begin
  select role into papel from public.convites where lower(email) = lower(new.email);
  insert into public.profiles (id, email, nome, role)
  values (new.id, new.email,
          coalesce(new.raw_user_meta_data->>'nome', split_part(new.email,'@',1)),
          coalesce(papel, 'pendente'));
  if papel is not null then delete from public.convites where lower(email) = lower(new.email); end if;
  return new;
end $$;

drop trigger if exists ao_criar_usuario on auth.users;
create trigger ao_criar_usuario after insert on auth.users
  for each row execute function public.novo_usuario();

-- Só o administrador muda papel, status ou e-mail.
create or replace function public.proteger_perfil()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if coalesce(public.meu_papel(),'') <> 'admin' and auth.uid() is not null then
    if new.role is distinct from old.role
       or new.ativo is distinct from old.ativo
       or new.email is distinct from old.email
       or new.id is distinct from old.id then
      raise exception 'Somente o administrador pode mudar isso.';
    end if;
  end if;
  return new;
end $$;

drop trigger if exists proteger_perfil on public.profiles;
create trigger proteger_perfil before update on public.profiles
  for each row execute function public.proteger_perfil();

-- Carimbo de data nas gravações da agenda
create or replace function public.carimbo()
returns trigger language plpgsql as $$
begin new.updated_at = now(); return new; end $$;

drop trigger if exists carimbo_viagens on public.viagens;
create trigger carimbo_viagens before insert or update on public.viagens
  for each row execute function public.carimbo();
drop trigger if exists carimbo_ocupacao on public.ocupacao;
create trigger carimbo_ocupacao before insert or update on public.ocupacao
  for each row execute function public.carimbo();

-- ---------- Regras de acesso (RLS) ----------
alter table public.profiles  enable row level security;
alter table public.convites  enable row level security;
alter table public.viagens   enable row level security;
alter table public.ocupacao  enable row level security;
alter table public.sugestoes enable row level security;

-- profiles
drop policy if exists p_ver on public.profiles;
create policy p_ver on public.profiles for select to authenticated
  using (id = auth.uid() or public.meu_papel() = 'admin');
drop policy if exists p_editar_proprio on public.profiles;
create policy p_editar_proprio on public.profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());
drop policy if exists p_admin_edita on public.profiles;
create policy p_admin_edita on public.profiles for update to authenticated
  using (public.meu_papel() = 'admin') with check (public.meu_papel() = 'admin');

-- convites (só administrador)
drop policy if exists c_admin on public.convites;
create policy c_admin on public.convites for all to authenticated
  using (public.meu_papel() = 'admin') with check (public.meu_papel() = 'admin');

-- viagens e ocupacao: todos aprovados leem; admin e atendente gravam
drop policy if exists v_ler on public.viagens;
create policy v_ler on public.viagens for select to authenticated
  using (public.meu_papel() in ('admin','atendente','motorista'));
drop policy if exists v_gravar on public.viagens;
create policy v_gravar on public.viagens for all to authenticated
  using (public.meu_papel() in ('admin','atendente'))
  with check (public.meu_papel() in ('admin','atendente'));

drop policy if exists o_ler on public.ocupacao;
create policy o_ler on public.ocupacao for select to authenticated
  using (public.meu_papel() in ('admin','atendente','motorista'));
drop policy if exists o_gravar on public.ocupacao;
create policy o_gravar on public.ocupacao for all to authenticated
  using (public.meu_papel() in ('admin','atendente'))
  with check (public.meu_papel() in ('admin','atendente'));

-- sugestões
drop policy if exists s_ver on public.sugestoes;
create policy s_ver on public.sugestoes for select to authenticated
  using (user_id = auth.uid() or public.meu_papel() = 'admin');
drop policy if exists s_enviar on public.sugestoes;
create policy s_enviar on public.sugestoes for insert to authenticated
  with check (user_id = auth.uid() and status = 'nova'
              and public.meu_papel() in ('admin','atendente','motorista'));
drop policy if exists s_admin on public.sugestoes;
create policy s_admin on public.sugestoes for update to authenticated
  using (public.meu_papel() = 'admin') with check (public.meu_papel() = 'admin');
drop policy if exists s_admin_del on public.sugestoes;
create policy s_admin_del on public.sugestoes for delete to authenticated
  using (public.meu_papel() = 'admin');

-- ---------- Logos (armazenamento de arquivos) ----------
insert into storage.buckets (id, name, public)
values ('logos', 'logos', true)
on conflict (id) do nothing;

drop policy if exists logos_ler on storage.objects;
create policy logos_ler on storage.objects for select
  using (bucket_id = 'logos');
drop policy if exists logos_enviar on storage.objects;
create policy logos_enviar on storage.objects for insert to authenticated
  with check (bucket_id = 'logos' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists logos_trocar on storage.objects;
create policy logos_trocar on storage.objects for update to authenticated
  using (bucket_id = 'logos' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists logos_apagar on storage.objects;
create policy logos_apagar on storage.objects for delete to authenticated
  using (bucket_id = 'logos' and (storage.foldername(name))[1] = auth.uid()::text);

-- ---------- Atualização em tempo real ----------
do $$ begin
  begin alter publication supabase_realtime add table public.viagens;  exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.ocupacao; exception when duplicate_object then null; end;
end $$;

grant usage on schema public to authenticated;
grant select, insert, update, delete on all tables in schema public to authenticated;

-- ============ ATUALIZAÇÃO 2 (já incluída aqui para instalações novas) ============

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

-- ============ ATUALIZAÇÃO 3 (já incluída aqui para instalações novas) ============

alter table public.profiles add column if not exists ver_tudo boolean not null default true;
alter table public.profiles add column if not exists le_tudo boolean not null default false; -- lê todas as agendas (conta de backup)

alter table public.viagens  add column if not exists dono uuid default auth.uid() references auth.users(id) on delete cascade;
alter table public.ocupacao add column if not exists dono uuid default auth.uid() references auth.users(id) on delete cascade;

-- Tudo que já existia passa a ser do primeiro administrador
update public.viagens  set dono = (select id from public.profiles where role='admin' order by created_at limit 1) where dono is null;
update public.ocupacao set dono = (select id from public.profiles where role='admin' order by created_at limit 1) where dono is null;
create index if not exists viagens_dono_idx  on public.viagens(dono);
create index if not exists ocupacao_dono_idx on public.ocupacao(dono);

create or replace function public.le_tudo()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select le_tudo and ativo from public.profiles where id = auth.uid()), false)
$$;

-- Só o administrador muda papel, status, e-mail e "lê tudo".
create or replace function public.proteger_perfil()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if coalesce(public.meu_papel(),'') <> 'admin' and auth.uid() is not null then
    if new.role is distinct from old.role
       or new.ativo is distinct from old.ativo
       or new.ver_tudo is distinct from old.ver_tudo
       or new.le_tudo is distinct from old.le_tudo
       or new.email is distinct from old.email
       or new.id is distinct from old.id then
      raise exception 'Somente o administrador pode mudar isso.';
    end if;
  end if;
  return new;
end $$;

drop policy if exists v_ler on public.viagens;
create policy v_ler on public.viagens for select to authenticated
  using (public.meu_papel() in ('admin','atendente','motorista')
         and (dono = auth.uid() or public.meu_papel() = 'admin' or public.le_tudo()));
drop policy if exists v_gravar on public.viagens;
create policy v_gravar on public.viagens for all to authenticated
  using (public.meu_papel() in ('admin','atendente','motorista') and (dono = auth.uid() or public.meu_papel() = 'admin'))
  with check (public.meu_papel() in ('admin','atendente','motorista') and (dono = auth.uid() or public.meu_papel() = 'admin'));

drop policy if exists o_ler on public.ocupacao;
create policy o_ler on public.ocupacao for select to authenticated
  using (public.meu_papel() in ('admin','atendente','motorista')
         and (dono = auth.uid() or public.meu_papel() = 'admin' or public.le_tudo()));
drop policy if exists o_gravar on public.ocupacao;
create policy o_gravar on public.ocupacao for all to authenticated
  using (public.meu_papel() in ('admin','atendente','motorista') and (dono = auth.uid() or public.meu_papel() = 'admin'))
  with check (public.meu_papel() in ('admin','atendente','motorista') and (dono = auth.uid() or public.meu_papel() = 'admin'));

grant select, insert, update, delete on all tables in schema public to authenticated;

-- ============ ATUALIZAÇÃO 4 ============
drop policy if exists p_atendente_ver on public.profiles;
create policy p_atendente_ver on public.profiles for select to authenticated
  using (public.meu_papel() = 'atendente');

drop policy if exists v_ler on public.viagens;
create policy v_ler on public.viagens for select to authenticated
  using (public.meu_papel() in ('admin','atendente') or (public.meu_papel() = 'motorista' and (dono = auth.uid() or public.le_tudo())));
drop policy if exists v_gravar on public.viagens;
create policy v_gravar on public.viagens for all to authenticated
  using (public.meu_papel() in ('admin','atendente') or (public.meu_papel() = 'motorista' and dono = auth.uid()))
  with check (public.meu_papel() in ('admin','atendente') or (public.meu_papel() = 'motorista' and dono = auth.uid()));

drop policy if exists o_ler on public.ocupacao;
create policy o_ler on public.ocupacao for select to authenticated
  using (public.meu_papel() in ('admin','atendente') or (public.meu_papel() = 'motorista' and (dono = auth.uid() or public.le_tudo())));
drop policy if exists o_gravar on public.ocupacao;
create policy o_gravar on public.ocupacao for all to authenticated
  using (public.meu_papel() in ('admin','atendente') or (public.meu_papel() = 'motorista' and dono = auth.uid()))
  with check (public.meu_papel() in ('admin','atendente') or (public.meu_papel() = 'motorista' and dono = auth.uid()));
