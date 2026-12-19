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

-- ============ ATUALIZAÇÃO 5 ============

create table if not exists public.pedidos (
  id         uuid primary key default gen_random_uuid(),
  dono       uuid not null references auth.users(id) on delete cascade,
  viagem_id  text not null,
  data       text not null,                 -- AAAA-MM-DD
  nome       text not null,
  tel        text not null,
  busca      text,
  deixa      text,
  obs        text,
  status     text not null default 'novo' check (status in ('novo','aprovado','recusado')),
  created_at timestamptz not null default now()
);
create index if not exists pedidos_dono_idx on public.pedidos(dono, status);
alter table public.pedidos enable row level security;

drop policy if exists pd_ver on public.pedidos;
create policy pd_ver on public.pedidos for select to authenticated
  using (dono = auth.uid() or public.meu_papel() in ('admin','atendente'));
drop policy if exists pd_mudar on public.pedidos;
create policy pd_mudar on public.pedidos for update to authenticated
  using (dono = auth.uid() or public.meu_papel() in ('admin','atendente'))
  with check (dono = auth.uid() or public.meu_papel() in ('admin','atendente'));
drop policy if exists pd_apagar on public.pedidos;
create policy pd_apagar on public.pedidos for delete to authenticated
  using (dono = auth.uid() or public.meu_papel() in ('admin','atendente'));
grant select, update, delete on public.pedidos to authenticated;

-- A viagem vale neste dia?
create or replace function public.viagem_vale(v jsonb, d date)
returns boolean language sql immutable as $$
  select case
    when v ? 'ex' and coalesce(v->>'ex','') not in ('','false') then false
    when jsonb_typeof(v->'dias') = 'array' then
      (v->'dias') @> to_jsonb(extract(dow from d)::int)
      and (coalesce(v->>'inicio','') = '' or d >= (v->>'inicio')::date)
      and (coalesce(v->>'fim','') = '' or d <= (v->>'fim')::date)
      and coalesce(v->'pula'->>(d::text),'') <> 'true'
    else (v->>'data') = d::text
  end
$$;

-- Quantas vagas livres tem a viagem neste dia (oc = ocupação daquele dia)
create or replace function public.vagas_livres(v jsonb, oc jsonb)
returns int language plpgsql immutable as $$
declare n int; livres int := 0; own jsonb; f jsonb;
begin
  for n in 1..coalesce((v->>'vagas')::int, 4) loop
    own := oc -> n::text;
    if own is null or own = 'null'::jsonb then
      f := v -> 'fixos' -> n::text;
      if f is null or f = 'null'::jsonb then livres := livres + 1; end if;
    elsif coalesce(own->>'livre','') = 'true' then livres := livres + 1;
    end if;
  end loop;
  return livres;
end $$;

-- Lista pública: dias com viagens e vagas livres (sem nenhum dado de passageiro)
create or replace function public.agenda_publica(p_dono uuid, p_dias int default 30)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare hoje date := (now() at time zone 'America/Sao_Paulo')::date;
        agora text := to_char(now() at time zone 'America/Sao_Paulo','HH24:MI');
        d date; v record; oc jsonb; livres int; pend int; dias jsonb := '[]'::jsonb; viag jsonb; nome text;
begin
  select coalesce(nullif(pr.nome,''), 'Táxi') into nome from public.profiles pr where pr.id = p_dono and pr.ativo and pr.role <> 'pendente';
  if nome is null then return jsonb_build_object('ok', false); end if;
  for i in 0..least(greatest(p_dias,1),60)-1 loop
    d := hoje + i; viag := '[]'::jsonb;
    for v in select id, data from public.viagens where dono = p_dono loop
      if public.viagem_vale(v.data, d) and not (i = 0 and coalesce(v.data->>'hora','00:00') <= agora) then
        select coalesce(o.data,'{}'::jsonb) into oc from (select 1) x left join public.ocupacao o on o.chave = v.id || '@' || d::text;
        livres := public.vagas_livres(v.data, coalesce(oc,'{}'::jsonb));
        select count(*) into pend from public.pedidos where viagem_id = v.id and data = d::text and status = 'novo';
        livres := greatest(livres - pend, 0);
        viag := viag || jsonb_build_array(jsonb_build_object('id', v.id, 'hora', v.data->>'hora', 'de', v.data->>'de', 'para', v.data->>'para', 'valor', v.data->>'valor', 'livres', livres, 'vagas', (v.data->>'vagas')::int));
      end if;
    end loop;
    if jsonb_array_length(viag) > 0 then
      dias := dias || jsonb_build_array(jsonb_build_object('dia', d::text, 'viagens', (select jsonb_agg(x order by x->>'hora') from jsonb_array_elements(viag) x)));
    end if;
  end loop;
  return jsonb_build_object('ok', true, 'nome', nome, 'dias', dias);
end $$;

-- O cliente pede uma vaga (vira "pedido"; só entra na agenda quando o dono aprova)
create or replace function public.pedir_vaga(p_dono uuid, p_viagem text, p_data text, p_nome text, p_tel text, p_busca text, p_deixa text, p_obs text)
returns text language plpgsql security definer set search_path = public as $$
declare hoje date := (now() at time zone 'America/Sao_Paulo')::date; d date; v jsonb; oc jsonb; livres int; pend int; v_tel text := regexp_replace(coalesce(p_tel,''),'\D','','g'); v_id uuid;
begin
  begin d := p_data::date; exception when others then return 'data_invalida'; end;
  if d < hoje or d > hoje + 60 then return 'data_invalida'; end if;
  if char_length(trim(coalesce(p_nome,''))) < 2 or char_length(p_nome) > 80 then return 'nome_invalido'; end if;
  if char_length(v_tel) < 10 or char_length(v_tel) > 13 then return 'telefone_invalido'; end if;
  if char_length(coalesce(p_busca,'')) > 160 or char_length(coalesce(p_deixa,'')) > 160 or char_length(coalesce(p_obs,'')) > 300 then return 'texto_grande'; end if;
  if not exists (select 1 from public.profiles pr where pr.id = p_dono and pr.ativo and pr.role <> 'pendente') then return 'indisponivel'; end if;
  select data into v from public.viagens where id = p_viagem and dono = p_dono;
  if v is null or not public.viagem_vale(v, d) then return 'viagem_invalida'; end if;
  select data into oc from public.ocupacao where chave = p_viagem || '@' || d::text;
  livres := public.vagas_livres(v, coalesce(oc,'{}'::jsonb));
  select count(*) into pend from public.pedidos where viagem_id = p_viagem and data = d::text and status = 'novo';
  if livres - pend <= 0 then return 'lotada'; end if;
  if (select count(*) from public.pedidos where dono = p_dono and tel = v_tel and status = 'novo') >= 3 then return 'muitos_pedidos'; end if;
  if (select count(*) from public.pedidos where dono = p_dono and status = 'novo') >= 100 then return 'muitos_pedidos'; end if;
  insert into public.pedidos(dono, viagem_id, data, nome, tel, busca, deixa, obs)
  values (p_dono, p_viagem, d::text, trim(p_nome), v_tel, nullif(trim(coalesce(p_busca,'')),''), nullif(trim(coalesce(p_deixa,'')),''), nullif(trim(coalesce(p_obs,'')),''));
  return 'ok';
end $$;

revoke all on function public.agenda_publica(uuid,int) from public;
revoke all on function public.pedir_vaga(uuid,text,text,text,text,text,text,text) from public;
grant execute on function public.agenda_publica(uuid,int) to anon, authenticated;
grant execute on function public.pedir_vaga(uuid,text,text,text,text,text,text,text) to anon, authenticated;


-- ============ ATUALIZAÇÃO 6 ============
returns text language plpgsql security definer set search_path = public as $$
declare hoje date := (now() at time zone 'America/Sao_Paulo')::date; d date; v jsonb; oc jsonb; livres int; pend int; v_tel text := regexp_replace(coalesce(p_tel,''),'\D','','g');
begin
  begin d := p_data::date; exception when others then return 'data_invalida'; end;
  if d < hoje or d > hoje + 60 then return 'data_invalida'; end if;
  if char_length(trim(coalesce(p_nome,''))) < 2 or char_length(p_nome) > 80 then return 'nome_invalido'; end if;
  if char_length(v_tel) < 10 or char_length(v_tel) > 13 then return 'telefone_invalido'; end if;
  if char_length(coalesce(p_busca,'')) > 160 or char_length(coalesce(p_deixa,'')) > 160 or char_length(coalesce(p_obs,'')) > 300 then return 'texto_grande'; end if;
  if not exists (select 1 from public.profiles pr where pr.id = p_dono and pr.ativo and pr.role <> 'pendente') then return 'indisponivel'; end if;
  select data into v from public.viagens where id = p_viagem and dono = p_dono;
  if v is null or not public.viagem_vale(v, d) then return 'viagem_invalida'; end if;
  select data into oc from public.ocupacao where chave = p_viagem || '@' || d::text;
  livres := public.vagas_livres(v, coalesce(oc,'{}'::jsonb));
  select count(*) into pend from public.pedidos where viagem_id = p_viagem and data = d::text and status = 'novo';
  if livres - pend <= 0 then return 'lotada'; end if;
  if (select count(*) from public.pedidos where dono = p_dono and tel = v_tel and status = 'novo') >= 3 then return 'muitos_pedidos'; end if;
  if (select count(*) from public.pedidos where dono = p_dono and status = 'novo') >= 100 then return 'muitos_pedidos'; end if;
  insert into public.pedidos(dono, viagem_id, data, nome, tel, busca, deixa, obs)
  values (p_dono, p_viagem, d::text, trim(p_nome), v_tel, nullif(trim(coalesce(p_busca,'')),''), nullif(trim(coalesce(p_deixa,'')),''), nullif(trim(coalesce(p_obs,'')),''))
  returning id into v_id;
  return 'ok:' || v_id::text;
end $$;


-- O cliente consulta os próprios pedidos pelo código (só quem tem o código vê)
create or replace function public.status_pedidos(p_ids text[])
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id, 'data', p.data, 'status', p.status,
      'hora', v.data->>'hora', 'de', v.data->>'de', 'para', v.data->>'para', 'nome', p.nome)
    order by p.created_at desc), '[]'::jsonb)
  from (select * from public.pedidos where id::text = any(p_ids[1:20])) p
  left join public.viagens v on v.id = p.viagem_id
$$;

revoke all on function public.pedir_vaga(uuid,text,text,text,text,text,text,text) from public;
revoke all on function public.status_pedidos(text[]) from public;
grant execute on function public.pedir_vaga(uuid,text,text,text,text,text,text,text) to anon, authenticated;
grant execute on function public.status_pedidos(text[]) to anon, authenticated;
