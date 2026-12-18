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
