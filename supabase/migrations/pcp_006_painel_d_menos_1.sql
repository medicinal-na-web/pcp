-- Painel: D-1 separado das atrasadas.
-- D-1 = fórmulas ainda em produção com retirada no último dia útil antes de hoje
-- (pula domingo e feriados de pcp_feriado). Retiradas mais antigas seguem em 'Atrasada'.
-- O painel devolve também 'dia_anterior' (a data do D-1), para o rótulo da linha.
create or replace function public.pcp_painel()
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare v jsonb; d_hoje date; d_ant date;
begin
  if public.pcp_meu_papel() = 'nenhum' then raise exception 'Sem acesso ao Portal PCP.'; end if;
  d_hoje := (now() at time zone 'America/Sao_Paulo')::date;
  select max(g)::date into d_ant
    from generate_series(d_hoje - 10, d_hoje - 1, interval '1 day') g
   where extract(isodow from g) <> 7
     and not exists (select 1 from public.pcp_feriado f where f.dia = g::date);
  select jsonb_build_object(
    'atualizado_em', (select max(carregado_em) from public.pcp_requisicao),
    'agora', now(),
    'dia_anterior', d_ant,
    'linhas', coalesce((select jsonb_agg(to_jsonb(x)) from (
with base as (
  select r.dtret - d_hoje as dias,
         r.dtret = d_ant as ontem,
         case
           when r.retirada is null then null
           when date_trunc('minute', r.retirada)::time <= time '16:00' then '16h · Loja'
           when date_trunc('minute', r.retirada)::time <= time '18:00' then '18h · Entrega manhã'
           when date_trunc('minute', r.retirada)::time <= time '19:00' then '19h · Entrega tarde'
           when date_trunc('minute', r.retirada)::time <= time '20:00' then '20h · Sedex 67'
           when date_trunc('minute', r.retirada)::time <= time '21:00' then '21h · Sedex MaisCabello'
           else '22h · Sedex' end as horario,
         r.tpformafarma as especie,
         case when r.tpformafarma = 1 then 'Interno' when r.tpformafarma in (5, 6) then 'Diferenciados' when r.tpformafarma in (2, 3, 4) then 'Externo' else 'Sachês' end as grupo,
         r.max_posicao as pos, r.max_operacao as op
    from pcp_requisicao r
   where r.dtret >= d_hoje - 7
     and r.tpformafarma in (1, 2, 3, 4, 5, 6, 15)
     and r.max_posicao between 11 and 50
     and not (r.max_posicao = 50 and r.max_operacao = 2)
),
mapa as (
  select b.*,
         case
           when pos in (11, 20, 21) then 'Ficha'
           when pos in (41, 50) then 'Rótulo'
           when grupo = 'Externo' then 'Manip. externo'
           when pos = 30 then 'Pesagem'
           when pos = 31 then 'Homogeneiz.'
           when pos = 35 then 'Conferência'
           else 'Manipulação' end as setor,
         case
           when pos in (11, 20, 21) then 1
           when pos in (41, 50) then 9
           when grupo = 'Externo' then 2
           when pos = 30 then 2
           when pos = 31 then 3
           when pos = 35 then 5
           else 4 end as col_ordem,
         case
           when pos in (41, 50) then 'setor'
           when pos = 11 then 'setor'
           when op = 2 then 'limbo'
           else 'setor' end as tipo
    from base b
)
select grupo, case grupo when 'Interno' then 1 when 'Diferenciados' then 2 when 'Externo' then 3 else 4 end as grupo_ordem,
       case when ontem then 'D-1' when dias < 0 then 'Atrasada' when dias > 5 then 'D6+' else 'D' || dias end as retirada,
       case when ontem then -1 when dias < 0 then 7 when dias > 5 then 6 else dias end as ordem,
       coalesce(horario, 'sem horário') as horario, col_ordem, setor, tipo, count(*)::int as n
  from mapa
 group by 1, 2, 3, 4, 5, 6, 7, 8
 order by 2, 4, 5, 6, 8
    ) x), '[]'::jsonb),
    'especies', coalesce((select jsonb_agg(to_jsonb(y)) from (
select case when r.tpformafarma = 1 then 'Interno' when r.tpformafarma in (5, 6) then 'Diferenciados' when r.tpformafarma in (2, 3, 4) then 'Externo' else 'Sachês' end as grupo,
       r.tpformafarma as especie, count(*)::int as n
  from pcp_requisicao r
 where r.dtret >= d_hoje - 7
   and r.tpformafarma in (1, 2, 3, 4, 5, 6, 15)
   and r.max_posicao between 11 and 50
   and not (r.max_posicao = 50 and r.max_operacao = 2)
 group by 1, 2
 order by 1, 2
    ) y), '[]'::jsonb)
  ) into v;
  return v;
end $function$;
