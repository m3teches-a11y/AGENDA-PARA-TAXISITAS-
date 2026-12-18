-- ============ ATUALIZAÇÃO 5: link para o cliente pedir uma vaga ============
-- Cole tudo no SQL Editor do Supabase e toque em Run. Pode rodar mais de uma vez.
-- O cliente NÃO vê nomes nem telefones de ninguém: só vê dia, hora, rota e quantas vagas livres.
-- O pedido do cliente chega no app e só entra na agenda quando você aprova.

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
  values (p_dono, p_viagem, d::text, trim(p_nome), v_tel, nullif(trim(coalesce(p_busca,'')),''), nullif(trim(coalesce(p_deixa,'')),''), nullif(trim(coalesce(p_obs,'')),''));
  return 'ok';
end $$;

revoke all on function public.agenda_publica(uuid,int) from public;
revoke all on function public.pedir_vaga(uuid,text,text,text,text,text,text,text) from public;
grant execute on function public.agenda_publica(uuid,int) to anon, authenticated;
grant execute on function public.pedir_vaga(uuid,text,text,text,text,text,text,text) to anon, authenticated;
