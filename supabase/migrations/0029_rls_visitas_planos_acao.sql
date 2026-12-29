-- Segurança: visitas e planos_acao estavam com RLS desligado e com política
-- "allow all" (using true) para o papel public, que inclui o anon. Qualquer
-- pessoa com a URL do projeto e a chave pública podia ler, alterar e apagar
-- esses dados sem login (alerta rls_disabled_in_public do Supabase).
-- Passam a seguir o padrão das demais tabelas: só usuário autenticado.

alter table visitas enable row level security;
alter table planos_acao enable row level security;

drop policy if exists "allow_all_visitas" on visitas;
drop policy if exists "allow_all_planos" on planos_acao;

drop policy if exists "acesso autenticado" on visitas;
create policy "acesso autenticado" on visitas
  for all using (auth.uid() is not null) with check (auth.uid() is not null);

drop policy if exists "acesso autenticado" on planos_acao;
create policy "acesso autenticado" on planos_acao
  for all using (auth.uid() is not null) with check (auth.uid() is not null);

notify pgrst, 'reload schema';
