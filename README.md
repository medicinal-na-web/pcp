# PCP — Portal PCP da Medicinal

Painel de produção: quantas fórmulas estão em cada setor e em cada limbo, por laboratório, data e faixa de retirada. Os dados vêm do FórmulaCerta (réplica Firebird), passam pelo n8n e ficam no Supabase **formulaCerta**. O app fica no Supabase, no mesmo molde dos outros portais da casa (`_brasa_parts_*` + `brasa_loader_*()`), e é aberto por uma página estática hospedada na **Infalltech** (CloudPanel). O servidor antigo da Brasa não é mais usado.

## Como funciona

```
FórmulaCerta (réplica Firebird)
  │  n8n "PCP - Carga da réplica para o Portal PCP (15 min)"  — só SELECT
  ▼
Supabase formulaCerta: pcp_requisicao (+ pcp_etapa, pcp_feriado)
  │  funções rpc (pcp_painel etc.), só para quem tem acesso
  ▼
Portal PCP: app em _brasa_parts_pcp, servido por brasa_loader_pcp()
  │  portal/index.html (página estática na Infalltech/CloudPanel) busca o app e o abre
  ▼
endereço do portal na Infalltech  (login por e-mail com código)
```

## Regras de negócio

- **Fonte:** FC12100 (requisições), FC12500 (eventos de etapa) e FC12540 (cadastro de etapas).
- **Etapa atual da fórmula:** regra do PCP_v19 (Power BI). Cada requisição-série conta uma vez, na etapa de **maior POSICAO** já registrada.
- **Situação na etapa:** vem da maior operação (CDOPERA) nessa posição. A **02** quer dizer "limbo": saiu da etapa e ainda não entrou na próxima. A **01** (e a **03**) conta como "no setor".
- **Laboratórios (TPFORMAFARMA):** Interno = espécie 1; Diferenciados = espécies 5 e 6; Externo = espécies 2, 3 e 4; Sachês = espécie 15.
- **Fluxo:**
  - Interno, Diferenciados e Sachês: Ficha › Pesagem › Homogeneização › Manipulação › Conferência › Rótulo.
  - Externo: Ficha › Manipulação externa › Rótulo.
- **Etapas agrupadas:**
  - Ficha = Ficha impressão + Ficha conferência + B.O.
  - Rótulo = Rótulo coleta + Rótulo conferência.
  - Manipulação = I_MANI, I_SACHE, I_DIFE e E_MANI. No bloco Externo, qualquer etapa de laboratório conta como Manipulação externa.
- **Fora da conta:** a fórmula que saiu do Rótulo conferência está pronta e sai da conta, assim como as etapas de logística (posição acima de 50).
- **Faixas fixas de retirada:** o horário é comparado até o minuto e entra na próxima faixa.

  | Faixa | Uso |
  |---|---|
  | 16h | Loja |
  | 18h | Entrega manhã |
  | 19h | Entrega tarde |
  | 20h | Sedex 67 |
  | 21h | Sedex MaisCabello |
  | 22h | Sedex (também tudo o que passar das 22h) |

- **Horas mortas:** o tempo útil conta só o expediente: seg–sex 8h–21h e sábado 8h–12h. Domingo e feriado (tabela `pcp_feriado`) não contam. A função é `pcp_minutos_uteis`. Depois de alterar feriados, rode `select pcp_recalcula_uteis();`.

## Rotina de publicação de um portal (molde da casa)

1. **Banco** (`supabase/migrations`):
   - tabela de acessos (`<x>_acesso`) e histórico append-only;
   - funções `security definer`: `<x>_email_autorizado` (anon), `<x>_vincular`, `<x>_meu_papel` e as rpc de leitura e gravação (authenticated);
   - RLS ligado e grants revogados de anon/authenticated nas tabelas.
2. **Login:** gatilho em `<x>_acesso` chama a edge function `<x>-provisionar-login`, que cria a conta sem senha. O app pede o código por e-mail (`/auth/v1/otp` com `create_user: false`) e valida em `/auth/v1/verify`.
3. **App:** um único fragmento HTML+CSS+JS (`portal/<x>.html`), todo escopado num `#<x>root` com `position:fixed`, para não vazar CSS no site. Ele fala com o banco só por `rpc`.
4. **Publicação do app:**
   - mandar o HTML em texto puro para `_<x>_stage` em partes, conferindo o md5 de cada parte;
   - rodar o bloco de `pcp_004_publica_portal.sql`, que confere o md5 total, grava o base64 em `_brasa_parts_<x>` e confere `md5(brasa_loader_<x>())`.
5. **Hospedagem (Infalltech/CloudPanel):** publicar uma única vez o arquivo `portal/index.html` como site estático (ex.: `pcp.medicinalnaweb.com.br`), com DNS apontando para o servidor da Infalltech e certificado Let's Encrypt. Essa página só busca o app em `brasa_loader_pcp()`. Por isso as atualizações do portal são feitas só no banco (passo 4), sem mexer no servidor.
6. **Acessos:** o administrador cadastra os e-mails na aba "Acessos" do portal.

## Painel: trava do dia e mapa de calor

- **Linha do dia (D0, D1...):** sem cor. A célula com mais fórmulas do dia é a trava: ganha uma moldura vermelha, e a coluna Total mostra "◀ trava: <setor>". Se a trava estiver num limbo, mostra "trava: fila após <setor>".
  - Só existe uma trava por dia: os setores seguintes ficam reféns dela.
  - Ela só aparece se tiver pelo menos 10 fórmulas e 30% do dia (`TRAVA_MIN`, `TRAVA_PCT`).
- **Linhas de horário:** mapa de calor. A referência é o maior horário do próprio dia, e abaixo de 25% dela a célula fica branca.
- **D-1:** fórmulas ainda em produção com retirada no último dia útil de segunda a sexta (pula sábado, domingo e feriados; sábado só tem Loja). Ex.: na segunda depois de uma sexta feriado, o D-1 é a quinta. A linha fica no topo, com fundo rosado, e começa fechada.
  - O Total mostra "⚠ N críticos" (16h Loja, 18h e 19h Entregas) e "N não críticos" (Sedex 67, MaisCabello e Sedex).
  - Ao abrir, cada horário ganha a etiqueta crítico/não crítico.
  - Retiradas mais antigas continuam em "Atrasadas", com a mesma contagem.

## Aba Entrega

- Andamento por requisição. Os dados vêm da função `pcp_entrega`, criada na migration `pcp_007_entrega.sql`. Ela traz:
  - requisições dos últimos 7 dias que ainda têm alguma série em produção;
  - todas as requisições de hoje e de D-1, inclusive as já prontas, para a coluna Prontas.
- **Como consultar:** a tela abre vazia. O usuário escolhe a **Categoria** (Entrega manhã 18h, Entrega tarde 19h, Sedex ou Loja 16h) e clica em **Consultar**. O dia vem da categoria.
- **Entrega manhã, Entrega tarde e Sedex:**
  - olham o agendamento de ontem (D-1), só depois que o horário de retirada passou;
  - colunas: **Remarcar** (alguma série ainda na área produtiva, até dentro da manipulação), **Aguardar** (todas já saíram do laboratório, estão na conferência ou no rótulo) e **Prontas** (todas as séries já passaram do rótulo).
- **Loja:**
  - olha o dia de hoje a qualquer hora, para acompanhar o andamento;
  - colunas: **Possível atraso**, **Encaminhamento normal** e **Prontas**, com a mesma regra.
- Cada linha mostra só a série mais atrasada. Nas prontas, mostra quantas séries a requisição tem.
- **Ordem e cores por criticidade:** Ficha (inclui Atendimento) → Pesagem → Homogeneização → laboratório (interno, diferenciados, sachês, externo) → Conferência → Rótulo. Quanto mais perto do início do processo, mais para cima. Na coluna de atraso (Remarcar / Possível atraso), a etapa tem fundo claro com uma barra à esquerda, do vermelho ao amarelo; nas outras colunas, a mesma escala em tons de cinza.
- **Busca por requisição:** no canto direito dos filtros, digite o número e clique em **Ver séries** (ou tecle Enter). Aparece um quadro com cada série da requisição: espécie, onde está e o agendamento de retirada, com a mesma escala de cores. Vale para qualquer requisição carregada (desde janeiro de 2026) e usa a função `pcp_busca_requisicao`, criada na migration `pcp_008_busca_requisicao.sql`.
- A antiga aba Atrasos saiu do menu.
## Aba Tempos (tempo por setor por semana)

- Tempo de cada fórmula em cada setor do portal: da saída do setor anterior até a saída do setor (a espera antes do setor conta como tempo do setor; se não houver saída anterior, usa a entrada do próprio setor). Ordem: Atendimento → Ficha → Pesagem → Homogeneização → Manipulação → Conferência → Rótulo; o externo vem direto da Pesagem. Fica em `pcp_requisicao.s_<setor>_ini/_min/_util` e é calculado pelo gatilho da tabela.
  - Ficha = impressão + conferência.
  - Rótulo = coleta + conferência.
  - Manipulação = I_MANI, I_SACHE, I_DIFE ou E_MANI.
- Agrupamento: semana ISO (segunda a domingo) em que a fórmula entrou no setor. A função é `pcp_tempos_semana(ano, laboratório)`.
- Medidas: mediana e média em horas úteis, e mediana em horas corridas.
- **Vazão por hora:** fórmulas que saem de cada setor em cada hora do dia, média por dia útil (seg–sex, sem feriados) no período escolhido (até 120 dias). Função `pcp_vazao_hora(de, ate, laboratório)`, na migration `pcp_009_tempo_desde_saida_anterior.sql`.
- **Cuidado com os nomes das colunas:** as colunas `conferencia_*` guardam a Homogeneização (CDETAPA 20) e as `homogeneizacao_*` guardam a Conferência (CDETAPA 03), herança do pivô do PCP_v19.
- Histórico de 2026 recarregado pelo workflow `PCP - Recarga de histórico (manual)` (id `2BStJsCjY0Z9SUds`), uma quinzena por vez: um mês inteiro chegou a derrubar o n8n.

## Carga de dados (n8n, instância principal)

- **Workflow:** `PCP - Carga da réplica para o Portal PCP (15 min)` (id `ZrCGzMDq4xds1O7d`), ativo.
- **Quando roda:** nos minutos 3, 18, 33 e 48, de segunda a sábado, das 7h às 21h (America/Sao_Paulo).
- **Janela:** requisições com DTENTR nos últimos 15 dias. Duas consultas simples na réplica (FC12100 e FC12500×FC12540); o pivô é feito no nó Code.
- **Gravação:** `rpc/pcp_carga_lote` em lotes de 100, com até 5 tentativas. Lotes de 500 estouravam o tempo-limite do Supabase depois do cálculo por setor e eram perdidos sem aviso. Os tempos são calculados no banco, pelo gatilho de `pcp_requisicao`.
- **Credenciais:** réplica "Firebird (WIN1252) Replica Producao"; Supabase "Supabase FormulaCerta".
- **Lições aprendidas:**
  - uma consulta única com CTE e window function em 90 dias estourou o tempo-limite;
  - o Firebird devolve os nomes de coluna em maiúsculas;
  - nós HTTP criados pelo MCP não recebem a credencial sozinhos: use `setNodeCredential`.

## Arquivos

- `portal/pcp.html`: app do portal (fonte da publicação).
- `supabase/migrations/`: estrutura do banco, em ordem.
- `supabase/functions/pcp-provisionar-login/`: edge function de login.
