-- Aba Entrega: busca por número de requisição. Devolve todas as séries daquela requisição
-- (qualquer data de retirada dentro da janela carregada), com a posição atual de cada uma.
create or replace function public.pcp_busca_requisicao(p_nrrqu integer)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
begin
  if public.pcp_meu_papel() = 'nenhum' then raise exception 'Sem acesso ao Portal PCP.'; end if;
  return coalesce((select jsonb_agg(to_jsonb(x) order by x.cdfil, x.serier) from (
    select r.cdfil, r.nrrqu, r.serier, r.dtret, r.dtentr,
           to_char(r.retirada, 'HH24:MI') as hora,
           case
             when r.retirada is null then 'sem horário'
             when date_trunc('minute', r.retirada)::time <= time '16:00' then '16h · Loja'
             when date_trunc('minute', r.retirada)::time <= time '18:00' then '18h · Entrega manhã'
             when date_trunc('minute', r.retirada)::time <= time '19:00' then '19h · Entrega tarde'
             when date_trunc('minute', r.retirada)::time <= time '20:00' then '20h · Sedex 67'
             when date_trunc('minute', r.retirada)::time <= time '21:00' then '21h · Sedex MaisCabello'
             else '22h · Sedex' end as horario,
           r.tpformafarma as especie,
           case when r.tpformafarma = 1 then 'Interno' when r.tpformafarma in (5, 6) then 'Diferenciados'
                when r.tpformafarma in (2, 3, 4) then 'Externo' when r.tpformafarma = 15 then 'Sachês' else 'Outras' end as grupo,
           r.max_posicao as pos, r.max_operacao as op
      from public.pcp_requisicao r
     where r.nrrqu = p_nrrqu
  ) x), '[]'::jsonb);
end $function$;

revoke execute on function public.pcp_busca_requisicao(integer) from public, anon;
grant execute on function public.pcp_busca_requisicao(integer) to authenticated, service_role;
