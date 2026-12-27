-- Leitura dos cardápios concluídos pelo App Pais (app dos responsáveis).
-- Aplicado no Supabase em 27/12/2026 pela integração do App Pais; este arquivo
-- registra no repositório o que está no banco (tabela, função e permissões).
--
-- Contrato com o App Pais: só semanas com status 'concluido'; a cópia de
-- gerado_em mais recente por turma e semana; dias fechados no calendario_cliente
-- saem sem pratos e viram aviso. Ao mudar cardapios.itens/avisos, turmas,
-- tipos_refeicao, pratos.categoria ou calendario_cliente, revise esta função.

-- Chaves de leitura por cliente: só o hash SHA-256 fica guardado. RLS ligada e
-- sem policy: ninguém lê a tabela pela API; só a função abaixo (security definer).
create table if not exists integracoes_leitura (
  chave_hash  text primary key,
  cliente_id  uuid not null references clientes(id) on delete cascade,
  nome        text not null,
  criado_em   timestamptz not null default now()
);

alter table integracoes_leitura enable row level security;
revoke all on table integracoes_leitura from anon, authenticated;

CREATE OR REPLACE FUNCTION public.cardapios_publicados(p_chave text, p_desde date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_cliente uuid;
begin
  select cliente_id into v_cliente from integracoes_leitura
   where chave_hash = encode(sha256(convert_to(p_chave, 'UTF8')), 'hex');
  if v_cliente is null then raise exception 'Chave inválida' using errcode = '42501'; end if;

  return jsonb_build_object(
    'turmas', (
      select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'nome', t.nome, 'ordem', t.ordem) order by t.ordem), '[]')
        from turmas t
       where t.cliente_id = v_cliente
         and exists (select 1 from cardapios c where c.turma_id = t.id)),
    'cardapios', (
      select coalesce(jsonb_agg(jsonb_build_object(
          'turma_id', c.turma_id, 'semana', c.semana_inicio,
          'itens', (
            select coalesce(jsonb_agg(r.item order by r.dia, r.ordem), '[]') from (
              select (i->>'dia')::int as dia, coalesce(tr.ordem, 99) as ordem,
                     jsonb_build_object(
                       'dia', (i->>'dia')::int,
                       'refeicao', coalesce(tr.nome, i->>'tipoRefeicaoId'),
                       'ordem', coalesce(tr.ordem, 99),
                       -- Mesma ordem da impressão para as famílias
                       'pratos', jsonb_agg(trim(i->>'pratoNome') order by coalesce(array_position(
                         array['proteina','guarnicao','acompanhamento','salada','bebida','lanche','fruta','sobremesa'],
                         coalesce(p.categoria, i->>'categoria')), 99), n)) as item
                from jsonb_array_elements(c.itens) with ordinality x(i, n)
                left join tipos_refeicao tr on tr.id = i->>'tipoRefeicaoId'
                left join pratos p on p.id::text = i->>'pratoId'
               where trim(coalesce(i->>'pratoNome', '')) !~ '^[0-9\s.\-]*$'   -- células vazias da planilha
                 and not exists (select 1 from calendario_cliente f
                                  where f.cliente_id = v_cliente
                                    and c.semana_inicio + ((i->>'dia')::int + 6) % 7 between f.inicio and f.fim)
               group by (i->>'dia')::int, i->>'tipoRefeicaoId', tr.nome, tr.ordem) r),
          'avisos', (
            select coalesce(jsonb_agg(jsonb_build_object('dia', a.dia, 'texto', a.texto) order by a.dia), '[]') from (
              -- Calendário do cliente vale mais que o aviso que veio da planilha
              select d.dia, string_agg(f.motivo || coalesce(': ' || nullif(trim(f.descricao), ''), ''), ' · ' order by f.inicio) as texto
                from generate_series(1, 7) d(dia)
                join calendario_cliente f on f.cliente_id = v_cliente
                 and c.semana_inicio + d.dia - 1 between f.inicio and f.fim
               group by d.dia
              union all
              select (v->>'dia')::int, string_agg(v->>'texto', ' · ')
                from jsonb_array_elements(c.avisos) v
               where not exists (select 1 from calendario_cliente f
                                  where f.cliente_id = v_cliente
                                    and c.semana_inicio + ((v->>'dia')::int + 6) % 7 between f.inicio and f.fim)
               group by (v->>'dia')::int) a)
        ) order by c.semana_inicio), '[]')
        from (
          -- Cópias antigas da mesma turma e semana: vale a mais recente
          select distinct on (turma_id, semana_inicio) * from cardapios
           where cliente_id = v_cliente and turma_id is not null and semana_inicio >= p_desde
           order by turma_id, semana_inicio, gerado_em desc
        ) c
       where c.status = 'concluido')
  );
end $function$;

-- Só o App Pais (chave anon + chave de leitura do cliente) chama a função.
revoke all on function public.cardapios_publicados(text, date) from public, authenticated;
grant execute on function public.cardapios_publicados(text, date) to anon, service_role;

notify pgrst, 'reload schema';
