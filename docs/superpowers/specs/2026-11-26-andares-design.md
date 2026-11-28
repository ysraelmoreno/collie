# Andares: contextos de trabalho dentro do cercado, com landing validado — design

Status: rascunho para o dono aprovar (2026-11-26). Nada implementado. Origem: conversa de design com o dono (Ysrael Moreno), 2026-11-26.

## Intenção e porquê
Hoje um cercado (workspace) tem uma worktree e uma branch. Quando o dono muda de contexto (a feature X, depois um bug Y urgente), tudo disputa a mesma worktree, o mesmo laço e a mesma base de regras. O dono quer **andares**: um andar é uma **segunda worktree dentro do cercado**, para um **contexto de trabalho longo e separado**, com terminais, laço e estado próprios. O `field` continua existindo, mas é o recurso **interno** dos agentes (spikes, revisões, trabalho curto de um agente invocado). Quando o trabalho de um andar acaba, ele volta para a base por um **landing validado pela factory**: o dono não quer integrar à mão nem quebrar a base.

## Metas
- Criar, listar, descartar andares; cada um com worktree, branch, terminais e laço próprios; vários terminais por andar.
- **Landing validado, opt-in**, descrito só no `collie-work.json` (seção `factory`): merge temporário na base sem conflito + unit tests verdes; com verde, aprovação automática ou pergunta ao dono conforme o risco.
- Landing que falha **espera** com o motivo (`bloqueado`), sem perder o pre-check feito; base protegida leva ao botão "Abrir PR".
- Quem não quer o fluxo cria um andar comum: só uma worktree.

## Não metas
- Andar para trabalho rápido ou paralelo curto: isso é `field`.
- `kind` (tipo bug/feature): o limite de tamanho e de caminhos decide o que pode ser automático; quem decide o landing é o dono.
- Memória própria por andar (a memória do projeto vale para todos os andares; fica para depois).
- Resolver conflito de merge sozinho: zero conflito é regra dura.

## Anti-metas
- Um agente do andar aterrissar na base sem as condições do arquivo ou sem o clique do dono onde ele é exigido.
- **Push sem clique:** o push da branch do andar (que publica código fora da máquina) só acontece por clique do dono, sempre, inclusive com o landing automático ligado.
- O curador de risco **baixar** o risco (só pode subir).
- Um agente afrouxar a regra de landing mudando o `collie-work.json` (a regra vale por linha de base, como na harness hb1).

## Restrições
- Mudanças no daemon exigem bundle e instalação; revisão independente antes do bundle (regra do projeto).
- O push e a abertura do PR são comandos **admin (do app)**, não de terminal de agente.
- O terminal do agente roda em sandbox: só o daemon faz o merge temporário e o push, com o git do usuário, fora do perfil do agente.
- Uma worktree nova não tem cache de build: o primeiro build do andar é frio (minutos). Por isso andar é para trabalho longo.
- Vocabulário: cercado (paddock), andar (floor). Um andar sempre pertence a um cercado.

## O que o código já tem (lido em 2026-11-26)
- `TerminalRecord.field: FieldRef?` (`Workspace.swift`): o `field` é propriedade de um terminal invocado (`summon --field`), em `<repo>/.collie/paddocks/field-<nome>`, branch `collie/field/<nome>`, cortado do HEAD do cercado. `FieldCommands.swift` (`field list|land|drop`) e `fieldPaddockBusy` (`CommandRouter.swift`).
- **Terminais em `field` não contam como "outro trabalhando no cercado"**: o laço do cercado não pausa por eles (medido nesta sessão). O andar herda esse comportamento.
- `paddock land` com modos `merge|squash|rebase|pr` (`pr` só do usuário) e um integrador por cercado que espera até 10 min (`PaddockIntegrators`/`LaneIntegrator`).
- O laço (`collie work`) roda sobre a worktree do cercado; `factory.guardrails.land` é `"manual"` hoje.
- A harness (ondas h/h2) tem linha de base por cercado (hb1) e `collie harness check`, que registra "passou" por hash da árvore (hb5).

## Abordagens consideradas
- **A. Evoluir o `field`:** menor, mas o `field` pertence a um agente invocado; misturar com "contexto de trabalho do dono" confunde o modelo.
- **B. Entidade `Floor` do cercado (escolhida):** dona dos terminais, do laço, do estado de landing e da base da harness; reusa o código de worktree/branch/`land` do `field`.
- **C. Andar = cercado filho:** reusa tudo, mas perde "dentro do mesmo cercado" e o dono não quer cercados novos para isso.

## Design (abordagem B)

### Entidade
`Floor` no workspace do daemon (sobrevive ao reinício): `id`, `name`, `paddockId`, `path` (`<repo>/.collie/paddocks/andar-<nome>`), `branch` (`collie/andar/<nome>`), `base` (branch e commit de onde foi cortado), `createdAt`, `state`, `blockedReason?`, `precheck?` (resultado do último pre-check: par `baseCommit`/`floorHead`, veredito, hora), `prURL?`. Terminais ganham `floorId?` (hoje têm `field?`).

### Estados
`ativo → pronto → verificando → (aprovando | bloqueado(motivo)) → aterrissando → aterrissado`; `bloqueado → ativo|pronto`; `aguardandoPR → aterrissado`; `descartado`. Motivos de `bloqueado`: `conflito` (com a lista de arquivos), `testes` (o que falhou), `base-mudou` (refaz sozinho), `integrador-ocupado` (espera, como o land de hoje), `base-suja` (avisa, nunca mexe), `base-protegida`, `harness` (uma regra recusou o land).

### Comandos (nomes são do construtor)
`collie floor new <nome> [--from <ref>]`, `list`, `get`, `drop` (guarda um patch, como `field drop`), `land` (dispara o fluxo; só do dono ou do app) e, só do app (admin), `floor.pr` (o clique). Terminais de agente convocados dentro de um andar nascem na worktree dele.

### O laço e a harness por andar
Cada andar pode ter o próprio laço (`collie work` sobre a worktree do andar), com tarefas e orçamento próprios. A pausa "outro trabalhando" conta só terminais **do mesmo andar** (hoje: do mesmo cercado, menos os `field`). A linha de base da harness (hb1) passa a ser **por andar**, copiada da do cercado na criação; um andar não afrouxa a base do cercado.

### Laços de vários andares ao mesmo tempo (o que quebra e como se fecha)
Hoje o laço assume **uma worktree por cercado**. Lido em 2026-11-26: o `Work` (`Work.swift`) tem `paddockId` e `terminalId` (o terminal que iniciou, `WorkStore.active(terminal:)`); `othersWorking` e `harnessLoopRunning` perguntam pelo **cercado**; o integrador (`PaddockIntegrators`) é um por cercado. Com andares isso vira:
1. **Identidade do laço.** O `Work` e o estado do laço ganham `floorId?`; a worktree do laço, o reset entre tentativas, o `othersWorking` e o `harnessLoopRunning` passam a valer **por andar** (sem `floorId`, o comportamento de hoje). Sem isso, o laço do andar 1 liberaria a harness dos terminais do andar 2 e o reset pegaria a worktree errada.
2. **Dois integradores, dois papéis.** O integrador das lanes de um laço integra na **branch do andar**; o landing do andar para a base usa o **integrador do cercado** (um só, serializa os landings, espera até 10 min). Não se misturam.
3. **Criação de worktree concorrente.** `git worktree add` simultâneo no mesmo repositório falha ("failed to read commondir", armadilha já medida). Um **lock do daemon por repositório** serializa criação e remoção de worktrees (andares, lanes, temporárias do pre-check).
4. **CPU e memória.** Dois laços rodando `swift test` ao mesmo tempo estouram os prazos (medido: paralelo em runner de 3 núcleos deu ~43 s por teste). O daemon ganha um **limite global de checks simultâneos** (padrão 1 por máquina; `andares.maxChecks` no `collie-work.json`); um check na fila espera e o tempo de espera **não conta** no `timeout` do turno.
5. **Dispositivos e portas.** Dois andares não usam o mesmo simulador/emulador ao mesmo tempo: um **lease por dispositivo** (quem pegou primeiro); o outro espera ou recebe erro claro. (O construtor confere como os painéis de device já reservam o aparelho.)
6. **A memória do projeto.** A regra de hoje "não escrever no worktree nem `memory save` com laço rodando" existe porque o reset apaga arquivos. **Em aberto para o construtor:** onde a memória é gravada (por worktree ou central). Se for por worktree, um `memory save` num andar pode sumir no reset do laço desse andar; o design exige que a memória do projeto **seja única por cercado** (gravada fora das worktrees dos andares) antes da etapa 2.

**Decisão do dono (2026-11-26): um laço por andar.** Features em paralelo no mesmo cercado = **um andar por feature, cada um com o próprio laço** (`work` e tarefas próprios), rodando ao mesmo tempo sem pausar os outros. Não há estrutura nova parecida com o `field`:

| | O que é | Vida | Laço |
|---|---|---|---|
| field | worktree efêmera de um terminal | curta | não |
| lane (`work run --parallel N`) | worktree de uma tarefa dentro de um laço | uma tentativa | é o `--parallel` |
| andar | worktree de um contexto de trabalho | longa | **um por andar** |

- Na primeira entrega da etapa 2 cada andar roda com `--parallel 1`. `--parallel` dentro de um andar (lanes dentro de andar) fica **fora até** o limite global de checks e o lease de dispositivo estarem funcionando; depois é uma entrega à parte.
- Os itens 1 a 6 acima são o pré-requisito, na ordem: identidade do laço, integradores, lock por repositório, `andares.maxChecks`, lease de dispositivo, memória única por cercado.
- Aceite extra: dois andares com laço ao mesmo tempo, cada um com seu `work`; parar ou falhar o laço de um não toca o outro; `collie work status` lista os dois.

### Fluxo de landing (`factory.land` no `collie-work.json`)
Esboço (nomes finais do construtor; parser estrito como o resto do arquivo):
```json
"factory": { "land": {
  "tests": "smoke",
  "mode": "merge",
  "auto": { "maxFiles": 10, "maxLines": 300, "allowPaths": ["docs/**"], "denyPaths": ["scripts/ci/**", ".github/**"] },
  "curator": true
}}
```
1. **Pre-check (merge temporário):** o daemon cria uma worktree temporária sua, no tip atual da base, faz o merge da branch do andar; **qualquer conflito recusa** (`bloqueado: conflito`, lista os arquivos; o andar refaz o merge com a base e pede de novo; nunca resolve sozinho). Sem conflito, roda `land.tests` (`smoke`, `areas` das mudanças, ou um comando) no runner sandboxado (o mesmo dos checks do `ask`). Vermelho: `bloqueado: testes`. A worktree temporária some. **O verde vale só para o par (commit da base, commit do andar)**: se a base mudou, o pre-check roda de novo antes de aterrissar.
2. **Decisão de risco depois do verde:** `auto` ausente = **sempre pergunta** (card no app, o dono aprova). Com `auto`, o landing pode ser automático só se o diff cabe nos limites e não toca `denyPaths`. O **curador** (um agente que lê o diff e devolve um JSON de veredito, como as personas; roda em worktree de cópia, só julga) **só pode subir** o risco (`ask`), nunca baixar. Qualquer falha ou resposta inválida do curador vira `ask`.
   **`allowPaths` (r5-10):** o `auto` só vale se **todo** caminho do diff (remoções e os dois lados de renomeação inclusive) casar um `allowPaths` do dono (globs no dialeto de `denyPaths`; a primeira parte tem um caractere literal e nenhum `**`, nunca `.collie`, `.git` ou `collie-work.json`); sem `allowPaths`, sempre pergunta. `denyPaths`, `collie-work.json`/`.collie/**`, symlink, submódulo e binário ganham do allow. O pre-check roda os arquivos do próprio andar: liste só caminhos que **não** são testes, scripts, build ou configuração (ex.: `docs/**`, `Sources/Feature/**` de conteúdo). Quem lista `Package.swift`, `Tests/**` ou `scripts/**` aceita que o andar reescreva o próprio teste.
3. **Aterrissagem:** com aprovação, o integrador faz o landing no `mode` configurado. Falha: `bloqueado` com o motivo, **pre-check preservado**. Uma regra da harness do cercado que proíba o `land` também vira `bloqueado: harness`.
4. **Base protegida:** quando o landing/push for recusado por proteção da base (erro do servidor ou `land.base: "protected"` configurado), o andar vira `bloqueado: base-protegida` e o app mostra **"Abrir PR"**. O clique (admin) faz o **push só da branch do andar** e abre a página de PR: lê a URL das linhas `remote:` do `git push` (GitHub e GitLab imprimem o link quando a branch é nova); se não vier, **monta a URL** a partir do remoto (GitHub `…/pull/new/<branch>`, Azure DevOps `…/pullrequestcreate?sourceRef=<branch>&targetRef=<base>`, GitLab `…/-/merge_requests/new?merge_request[source_branch]=<branch>`); provedor desconhecido: mostra a saída do git e a página do remoto, sem adivinhar. O andar fica `aguardandoPR` até a base conter o commit do andar (conferido em `git fetch` por pedido do dono ou por um botão "já foi mergeado"; não vigia em segundo plano).

### Canvas e CLI
O canvas agrupa terminais por andar (nome, branch, estado em um chip, botões Aterrissar, Abrir PR, Descartar). `collie list` e `floor list` mostram o andar. Card de decisão no app para o landing que pergunta e para o clique do PR.

## Entrega em etapas (cada uma útil sozinha)
0. **Memória do projeto compartilhada:** hoje `.collie/memory/` fica dentro da worktree do cercado (verificado: diretório não versionado, ausente no checkout principal); um andar nasceria sem a memória e um `memory save` nele não chegaria aos outros. Antes de tudo, a memória do projeto passa a ser resolvida pela **raiz do cercado**, não pela worktree em que o terminal roda (o construtor confere antes se os terminais `field` já fazem isso; se sim, a etapa some).
1. **Entidade e ciclo de vida:** `Floor`, `floor new|list|get|drop`, terminais convocados no andar, canvas agrupado, pausa do laço por andar.
2. **Laço e harness por andar:** `collie work` na worktree do andar, **um laço por andar, vários andares em paralelo** (`--parallel 1` em cada); linha de base da harness por andar.
3. **Landing:** pre-check por merge temporário, estados `bloqueado`, `floor land`, integrador.
4. **Risco:** `auto` com limites, curador que só sobe, card de decisão.
5. **PR:** `floor.pr` (push da branch + página) e `aguardandoPR`.

## Riscos
- O merge temporário e os testes custam tempo e CPU; o andar mostra "verificando" e o dono pode cancelar.
- Muitos andares = muitas worktrees frias (disco e primeiro build).
- Conflito entre andares: dois andares verdes aterrissam em sequência; o segundo refaz o pre-check porque a base mudou.
- O curador pode errar para o lado de perguntar demais; erra sempre para o lado seguro (só sobe).

## Nomes
No código, `floorId` já foi o nome antigo do cercado (`Work.swift` decodifica `floorId` legado como `paddockId`). O construtor **não reusa o identificador `floor`** em tipos e chaves persistidas: usa `Andar`/`andarId` (ou `level`) para evitar colisão com registros antigos.

## Validação (aceite)
- Etapa 1: criar dois andares, abrir um terminal em cada, rodar um laço num andar enquanto o outro tem terminal ativo: o laço não pausa; `drop` guarda um patch.
- Etapa 2: dois andares com laço ao mesmo tempo: cada um reseta só a própria worktree; a harness de um não libera o outro; a criação concorrente de worktrees não falha; o limite de checks serializa; o lease de dispositivo recusa o segundo.
- Etapa 3: andar com conflito recusa e lista os arquivos; andar com teste vermelho recusa; base que mudou entre o verde e o land força novo pre-check; falha de landing deixa `bloqueado` com o pre-check.
- Etapa 4: sem `auto`, todo landing pergunta; com `auto` dentro dos limites, aterrissa sozinho; um curador que responde "ok" não derruba um `denyPaths`; curador com saída inválida pergunta.
- Etapa 5: base protegida mostra "Abrir PR"; o push só ocorre depois do clique; a URL do GitHub vem da saída do git, a do Azure é montada.

## Decisões que tomei (o dono pode trocar)
Respostas às perguntas do construtor; nada disso foi dito pelo dono.
- **O landing estende o código que existe, não cria um pipeline paralelo.** O pre-check roda **antes** de o andar entrar na fila do integrador do cercado. Ao chegar a vez, o integrador confere que o tip da base é o do pre-check; se mudou, devolve o andar a `verificando` (`base-mudou`) e refaz sozinho, no máximo 2 vezes seguidas, depois `bloqueado`.
- **O pre-check simula o `mode` configurado** (`merge`, `squash` ou `rebase`) na worktree temporária e guarda o **hash da árvore resultante**; na aterrissagem, o hash da árvore que vai entrar tem de ser igual ao testado, senão refaz. Assim "verde" garante a árvore que entrou. O modo `pr` não aterrissa localmente (é o botão "Abrir PR").
- **A regra `factory.land` é lida da base do cercado** (o commit em que o dono controla o arquivo), nunca da worktree do andar, e um andar copia a linha de base da harness na criação. Uma mudança em `factory.land` feita dentro de um andar só passa a valer depois de aterrissar (o dono a revê nesse landing). Contra o afrouxamento por commit do agente, como na hb1.
- **Estados:** `ativo → pronto` é decisão do dono (botão ou `floor ready`), ou implícita quando ele pede `land`. `verificando` é cancelável: o cancelamento remove a worktree temporária e mantém o último pre-check válido. `bloqueado → pronto` por um novo pedido de land; `base-mudou` volta sozinho.
- **Sandbox e `cwd`:** o andar usa o mesmo caminho e o mesmo perfil estrito do `field` (`.collie/paddocks/andar-<nome>`); o construtor confirma que cabe nas regras do sandbox sem perfil novo.
- **Nome para o usuário:** `collie andar …` e "andar" nos textos e no app; a chave persistida é `andar`/`andarId`. Sem alias `floor` (colide com o legado).
- **Limite de checks (`andares.maxChecks`):** por máquina, todos os cercados. Cobre os checks de laço e o `land.tests`; a **fila dá prioridade ao pre-check de landing** sobre os checks de laço, para não ser barrado atrás de um check longo. O curador (chamada de modelo, não roda comando) não ocupa vaga.

## Deixado ao construtor
Nomes dos comandos e do bloco `land`; formato do card; como detectar "base protegida" além do erro do servidor; onde guardar o pre-check; forma do JSON do curador; layout do canvas.
