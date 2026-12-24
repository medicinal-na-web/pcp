-- Aba Entrega: uma linha por série das requisições com retirada até hoje (últimos 7 dias)
-- que ainda têm alguma série sem terminar, mais todas as de hoje e de D-1 (inclusive as já prontas,
-- para o bloco de conferência). A decisão (remarcar / aguardar / pronta) é feita no portal.
create or replace function public.pcp_entrega()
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
    'agora', now(),
    'dia_anterior', d_ant,
    'linhas', coalesce((select jsonb_agg(to_jsonb(x) order by x.dtret, x.retirada, x.cdfil, x.nrrqu, x.serier) from (
      select r.cdfil, r.nrrqu, r.serier, r.dtret,
             to_char(r.retirada, 'HH24:MI') as hora,
             case
               when r.retirada is null then 'sem horário'
               when date_trunc('minute', r.retirada)::time <= time '16:00' then '16h · Loja'
               when date_trunc('minute', r.retirada)::time <= time '18:00' then '18h · Entrega manhã'
               when date_trunc('minute', r.retirada)::time <= time '19:00' then '19h · Entrega tarde'
               when date_trunc('minute', r.retirada)::time <= time '20:00' then '20h · Sedex 67'
               when date_trunc('minute', r.retirada)::time <= time '21:00' then '21h · Sedex MaisCabello'
               else '22h · Sedex' end as horario,
             r.retirada,
             r.tpformafarma as especie,
             case when r.tpformafarma = 1 then 'Interno' when r.tpformafarma in (5, 6) then 'Diferenciados'
                  when r.tpformafarma in (2, 3, 4) then 'Externo' when r.tpformafarma = 15 then 'Sachês' else 'Outras' end as grupo,
             r.max_posicao as pos, r.max_operacao as op
        from public.pcp_requisicao r
       where r.dtret between d_hoje - 7 and d_hoje
         and (r.dtret in (d_hoje, d_ant)            -- hoje e D-1 completos (inclui as já prontas, para conferência)
              or exists (select 1 from public.pcp_requisicao p
                          where p.cdfil = r.cdfil and p.nrrqu = r.nrrqu
                            and p.max_posicao <= 50 and not (p.max_posicao = 50 and p.max_operacao = 2)))
    ) x), '[]'::jsonb)
  ) into v;
  return v;
end $function$;

revoke execute on function public.pcp_entrega() from public, anon;
grant execute on function public.pcp_entrega() to authenticated, service_role;
