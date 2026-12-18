-- ============ ATUALIZAÇÃO 3: cada usuário tem a sua própria agenda ============
-- Cole tudo no SQL Editor do Supabase e toque em Run. Pode rodar mais de uma vez.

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
