-- Aba Tempos, regra nova: o tempo de um setor vai da SAÍDA do setor anterior até a saída do setor
-- (o limbo antes do setor conta como tempo do setor). Se a saída anterior não existe ou é posterior
-- à saída do setor (retrabalho), usa a entrada do próprio setor.
-- Ordem: Atendimento → Ficha → Pesagem → Homogeneização → Manipulação → Conferência → Rótulo.
-- Lembrete: pelo cadastro FC12540, as colunas conferencia_* guardam a Homogeneização (CDETAPA 20 = I_HOMO)
-- e as colunas homogeneizacao_* guardam a Conferência (CDETAPA 03 = I_CONF), herança do pivô do PCP_v19.
-- Também cria pcp_vazao_hora(de, ate, grupo): fórmulas que saem de cada setor em cada hora do dia,
-- média por dia útil (seg–sex, sem feriados).

create or replace function public.pcp_requisicao_calc_util()
 returns trigger
 language plpgsql
 set search_path to 'public'
as $function$
declare
  t constant text[][] := array[
    ['atendimento','atendimento_entrada','atendimento_saida'],
    ['limbo_atendimento_ficha','atendimento_saida','ficha_imp_entrada'],
    ['ficha_conf','ficha_conf_entrada','ficha_conf_saida'],
    ['ficha_imp','ficha_imp_entrada','ficha_imp_saida'],
    ['limbo_ficha_pesagem','ficha_imp_saida','pesagem_entrada'],
    ['pesagem','pesagem_entrada','pesagem_saida'],
    ['limbo_pesagem_homogeneizacao','pesagem_saida','homogeneizacao_entrada'],
    ['homogeneizacao','homogeneizacao_entrada','homogeneizacao_saida'],
    ['limbo_homogeneizacao_interno','homogeneizacao_saida','interno_entrada'],
    ['interno','interno_entrada','interno_saida'],
    ['limbo_interno_conferencia','interno_saida','conferencia_entrada'],
    ['conferencia','conferencia_entrada','conferencia_saida'],
    ['limbo_conferencia_rotulo','conferencia_saida','rotulo_conf_entrada'],
    ['rotulo','rotulo_conf_entrada','rotulo_conf_saida']];
  j jsonb := to_jsonb(new);
  i int; ini timestamp; fim timestamp;
  s text[]; se timestamp[]; sf timestamp[]; ant timestamp[];
begin
  for i in 1 .. array_length(t, 1) loop
    ini := (j ->> t[i][2])::timestamp;
    fim := (j ->> t[i][3])::timestamp;
    j := j || jsonb_build_object(
      t[i][1] || '_min', case when ini is null or fim is null then null else round(extract(epoch from (fim - ini)) / 60, 4) end,
      t[i][1] || '_min_util', public.pcp_minutos_uteis(ini, fim));
  end loop;
  new := jsonb_populate_record(new, j);

  -- setores do portal: entrada (se), saída (sf) e saída do setor anterior (ant)
  s  := array['ficha', 'pesagem', 'homog', 'manip', 'conf', 'rotulo'];
  se := array[
    coalesce(new.ficha_imp_entrada, new.ficha_conf_entrada),
    new.pesagem_entrada,
    new.conferencia_entrada,
    coalesce(new.interno_entrada, new.sache_entrada, new.diferenciados_entrada, new.externo_entrada),
    new.homogeneizacao_entrada,
    coalesce(new.rotulo_col_entrada, new.rotulo_conf_entrada)];
  sf := array[
    coalesce(new.ficha_conf_saida, new.ficha_imp_saida),
    new.pesagem_saida,
    new.conferencia_saida,
    case when new.interno_entrada is not null then new.interno_saida
         when new.sache_entrada is not null then new.sache_saida
         when new.diferenciados_entrada is not null then new.diferenciados_saida
         else new.externo_saida end,
    new.homogeneizacao_saida,
    coalesce(new.rotulo_conf_saida, new.rotulo_col_saida)];
  ant := array[
    new.atendimento_saida,
    sf[1],
    sf[2],
    coalesce(sf[3], sf[2]),   -- externo não passa pela homogeneização
    sf[4],
    sf[5]];
  j := to_jsonb(new);
  for i in 1 .. 6 loop
    fim := sf[i];
    ini := case when ant[i] is not null and (fim is null or ant[i] <= fim) then ant[i] else se[i] end;
    if ini is null or fim is null or fim < ini then
      j := j || jsonb_build_object('s_' || s[i] || '_ini', ini, 's_' || s[i] || '_min', null, 's_' || s[i] || '_util', null);
    else
      j := j || jsonb_build_object('s_' || s[i] || '_ini', ini,
        's_' || s[i] || '_min', round(extract(epoch from (fim - ini)) / 60, 4),
        's_' || s[i] || '_util', public.pcp_minutos_uteis(ini, fim));
    end if;
  end loop;
  new := jsonb_populate_record(new, j);
  return new;
end $function$;

-- Recalcular o histórico (o gatilho roda no update), um mês por vez:
--   update public.pcp_requisicao set carregado_em = carregado_em where dtentr >= date '2026-01-01' and dtentr < date '2026-02-01';
--   ... até dezembro.

create or replace function public.pcp_vazao_hora(p_de date, p_ate date, p_grupo text default null)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare v jsonb; n_dias int;
begin
  if public.pcp_meu_papel() = 'nenhum' then raise exception 'Sem acesso ao Portal PCP.'; end if;
  if p_ate < p_de or p_ate - p_de > 120 then raise exception 'Período inválido (até 120 dias).'; end if;
  select count(*) into n_dias
    from generate_series(p_de, p_ate, interval '1 day') g
   where extract(isodow from g) < 6 and not exists (select 1 from public.pcp_feriado f where f.dia = g::date);
  with base as (
    select r.*,
           case when r.tpformafarma = 1 then 'Interno' when r.tpformafarma in (5, 6) then 'Diferenciados'
                when r.tpformafarma in (2, 3, 4) then 'Externo' when r.tpformafarma = 15 then 'Sachês' end as grupo
      from public.pcp_requisicao r
     where r.dtentr between p_de - 60 and p_ate
  ),
  s as (
    select x.ordem, x.setor, x.fim
      from base b
      cross join lateral (values
        (1, 'Ficha', coalesce(b.ficha_conf_saida, b.ficha_imp_saida)),
        (2, 'Pesagem', b.pesagem_saida),
        (3, 'Homogeneização', b.conferencia_saida),
        (4, 'Manipulação', case when b.interno_entrada is not null then b.interno_saida
                                when b.sache_entrada is not null then b.sache_saida
                                when b.diferenciados_entrada is not null then b.diferenciados_saida
                                else b.externo_saida end),
        (5, 'Conferência', b.homogeneizacao_saida),
        (6, 'Rótulo', coalesce(b.rotulo_conf_saida, b.rotulo_col_saida))) as x(ordem, setor, fim)
     where x.fim is not null and x.fim::date between p_de and p_ate
       and extract(isodow from x.fim) < 6
       and not exists (select 1 from public.pcp_feriado f where f.dia = x.fim::date)
       and (p_grupo is null or b.grupo = p_grupo)
  )
  select coalesce(jsonb_agg(to_jsonb(a) order by a.ordem, a.hora), '[]'::jsonb) into v
    from (select ordem, setor, extract(hour from fim)::int as hora, count(*)::int as n,
                 round(count(*)::numeric / greatest(n_dias, 1), 1) as por_dia
            from s group by 1, 2, 3) a;
  return jsonb_build_object('de', p_de, 'ate', p_ate, 'grupo', p_grupo, 'dias', n_dias, 'linhas', v);
end $function$;

revoke execute on function public.pcp_vazao_hora(date, date, text) from public, anon;
grant execute on function public.pcp_vazao_hora(date, date, text) to authenticated, service_role;
