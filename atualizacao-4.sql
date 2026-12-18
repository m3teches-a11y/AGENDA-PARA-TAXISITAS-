-- ============ ATUALIZAÇÃO 4: atendente também escolhe de quem é a agenda ============
-- Cole no SQL Editor do Supabase e toque em Run. Pode rodar mais de uma vez.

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
