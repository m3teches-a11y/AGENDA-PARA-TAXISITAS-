-- ============ ATUALIZAÇÃO 6: o cliente vê se o pedido foi aprovado ============
-- Cole no SQL Editor do Supabase e toque em Run (depois da atualização 5). Pode rodar mais de uma vez.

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
