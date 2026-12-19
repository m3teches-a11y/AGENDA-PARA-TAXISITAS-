-- ============ ATUALIZAÇÃO 7: notificações (avisos no celular) ============
-- Depois de rodar este SQL, publique a função "push" (arquivo supabase-functions/push/index.ts).
-- Quem faz isso por você: o Claude, pelo conector do Supabase.

create extension if not exists pg_net with schema extensions;

-- Chaves do serviço de avisos (fica trancada: ninguém lê pelo app)
create table if not exists public.push_config (
  id int primary key check (id = 1),
  publica text not null, privada text not null, segredo text not null
);
alter table public.push_config enable row level security;
revoke all on public.push_config from anon, authenticated;

-- Celulares que querem receber avisos (da equipe ou de um cliente)
create table if not exists public.push_subs (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users(id) on delete cascade,
  pedido_id uuid references public.pedidos(id) on delete cascade,
  endpoint text not null, p256dh text not null, auth text not null,
  created_at timestamptz not null default now()
);
create index if not exists push_subs_user_idx on public.push_subs(user_id);
create index if not exists push_subs_pedido_idx on public.push_subs(pedido_id);
alter table public.push_subs enable row level security;
revoke all on public.push_subs from anon, authenticated;

-- Equipe liga os avisos neste celular
create or replace function public.push_assinar(p_endpoint text, p_p256dh text, p_auth text)
returns text language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or coalesce(public.meu_papel(),'pendente') = 'pendente' then return 'sem_acesso'; end if;
  delete from public.push_subs where endpoint = p_endpoint and user_id = auth.uid();
  insert into public.push_subs(user_id, endpoint, p256dh, auth) values (auth.uid(), p_endpoint, p_p256dh, p_auth);
  return 'ok';
end $$;

create or replace function public.push_cancelar(p_endpoint text)
returns text language plpgsql security definer set search_path = public as $$
begin
  delete from public.push_subs where endpoint = p_endpoint and user_id = auth.uid();
  return 'ok';
end $$;

-- Cliente liga o aviso de um pedido dele (precisa do código do pedido)
create or replace function public.push_assinar_cliente(p_pedido text, p_endpoint text, p_p256dh text, p_auth text)
returns text language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  begin v_id := p_pedido::uuid; exception when others then return 'pedido_invalido'; end;
  if not exists (select 1 from public.pedidos where id = v_id) then return 'pedido_invalido'; end if;
  if char_length(p_endpoint) > 1000 then return 'invalido'; end if;
  delete from public.push_subs where endpoint = p_endpoint and pedido_id = v_id;
  insert into public.push_subs(pedido_id, endpoint, p256dh, auth) values (v_id, p_endpoint, p_p256dh, p_auth);
  return 'ok';
end $$;

-- Quando chega pedido novo ou o status muda, chama a função "push"
create or replace function public.pedido_notificar()
returns trigger language plpgsql security definer set search_path = public, extensions, net as $$
declare seg text; tipo text;
begin
  if tg_op = 'INSERT' then tipo := 'novo';
  elsif new.status is distinct from old.status and new.status in ('aprovado','recusado') then tipo := 'status';
  else return new; end if;
  begin
    select segredo into seg from public.push_config where id = 1;
    if seg is not null then
      perform net.http_post(
        url := 'https://aillyaxcmqnvcmqkegpm.supabase.co/functions/v1/push',
        headers := jsonb_build_object('Content-Type','application/json','x-push-key',seg),
        body := jsonb_build_object('acao', tipo, 'pedido_id', new.id));
    end if;
  exception when others then null; -- aviso nunca pode travar o pedido
  end;
  return new;
end $$;

drop trigger if exists pedido_notificar_ins on public.pedidos;
create trigger pedido_notificar_ins after insert on public.pedidos for each row execute function public.pedido_notificar();
drop trigger if exists pedido_notificar_upd on public.pedidos;
create trigger pedido_notificar_upd after update of status on public.pedidos for each row execute function public.pedido_notificar();

revoke all on function public.push_assinar(text,text,text) from public;
revoke all on function public.push_cancelar(text) from public;
revoke all on function public.push_assinar_cliente(text,text,text,text) from public;
grant execute on function public.push_assinar(text,text,text) to authenticated;
grant execute on function public.push_cancelar(text) to authenticated;
grant execute on function public.push_assinar_cliente(text,text,text,text) to anon, authenticated;
