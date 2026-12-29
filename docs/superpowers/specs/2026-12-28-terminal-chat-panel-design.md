# Painel de conversa do terminal, primeiro corte (design)

Status: **aprovado pelo dono em 2026-12-28 (fatia 1). Fatia 1 (leitura, `terminal.chat`) implementada; o resto não.** Protótipo do compositor: `docs/pages/chat-composer/index.html`.

## Intenção

Hoje o agente fala com o humano por texto num TUI. O generative UI (cards) e os diagramas já existem, mas aparecem soltos ao lado do terminal, sem a conversa que os explica. Queremos uma visão de conversa ao lado do TUI: mensagens, chamadas de ferramenta, cards inline e um compositor seguro. O primeiro corte prova uma coisa: **ler a conversa de um terminal Claude e responder a ela de um lugar só, sem tocar no TUI.**

## O que já existe (não refazer)

- **Leitura da transcrição do Claude:** `ClaudeCheck` (`Sources/CollieDaemonKit/Context/ClaudeCheck.swift`) lê o `.jsonl`, devolve uma vista (`now:`, texto, ferramentas) e um cursor `next:`; `--since <cursor>` traz só o que veio depois. Desenho em `docs/superpowers/specs/2026-12-20-check-from-transcript-design.md`.
- **Digitar num terminal com guarda:** `AskCoordinator.inject(to:prompt:afterQuiet:)` escreve só quando o alvo está ocioso e com `guardsApproval: true`; o `ask` do usuário já usa esse caminho.
- **Cards:** `card.show|update|close|list|act|event` (`AgentCards.swift`, `AgentCardCommands.swift`). Ações são nomes de comandos do daemon numa lista fechada; o clique do usuário volta ao agente como aviso de dado (`card.event`).
- **Painel de doca:** o molde do `WorkPanel` (`ColliePlugins`): o painel é só cliente do daemon, sem lógica que um cliente remoto não teria.
- **Primeira tentativa, revertida em 2026-11-10 (`0f2b38b2`):** o chat *substituía* o corpo do terminal, com blocos `collie-ui` escritos no texto da resposta. O commit de revert não diz o motivo; os fixes anteriores (`terminal remontado cobre o chat`, `since=0 rejeitado`) mostram atrito com a montagem da view.

## Metas do primeiro corte

1. Um painel **Conversa** numa doca, ligado a **um terminal Claude** escolhido, que mostra: mensagens do usuário e do agente, chamadas de ferramenta recolhíveis (nome, a linha que a identifica e o estado: rodando, ok ou erro; o resultado da ferramenta não aparece, como no `check`) e os cards daquele terminal inline.
2. O painel se atualiza sozinho (evento do daemon, sem polling de tela).
3. Um **compositor** com: Enter envia, Shift+Enter quebra linha, fila visível e editável quando o agente trabalha ou há diálogo, `/status` sem tokens.
4. **Aprovação pelo chat** só quando o pedido capturado ainda está na tela.
5. O TUI real continua inteiro e ao lado. Nada some, nada é substituído.

## Não metas (ficam para depois)

- Cursor e Codex. Sem transcrição estruturada, seria raspagem de tela: foi o que falhou nos asks.
- `@agente` (enviar a outro terminal com `collie ask`), chips `--ref`, `/ask`, `/interrupt`. Entram no segundo corte, depois de provar a fila.
- Blocos de UI escritos dentro do texto da resposta. Cards entram só pelo canal `card.*`.
- Substituir o corpo do terminal ou esconder o TUI.
- Persistir a conversa em arquivo próprio: a fonte é a transcrição do Claude.
- Celular. O desenho deixa a porta aberta (o painel só chama comandos do daemon) e não faz mais que isso.

## Desenho

### Daemon: um comando de leitura e um de envio

- **`terminal.chat` (novo, leitura):** `{ terminal, since? }` devolve `{ entries: [ChatEntry], next: cursor, now: idle|tool|thinking|unknown }`. Reusa `ClaudeCheck.tail/read` com o cursor; difere de `check` em devolver **entradas estruturadas** (`kind: user|assistant|toolUse|toolResult`, texto, nome da ferramenta, resumo, `isError`) em vez de texto formatado. Admin/app apenas, como `check` do usuário. Terminal não Claude: erro claro ("sem transcrição estruturada").
- **Evento `chatChanged` (novo, fatia 2):** `{ terminal }` quando o arquivo da transcrição cresce. O painel responde com `terminal.chat since=next`. Sem polling de tela. Fica para a fatia 2: é um caso novo do `StreamFrame` público, que o app e a API remota decodificam, e só o painel o usa.
- **`terminal.say` (novo, envio):** `{ terminal, text }`, só o app. Chama `inject(to:prompt:afterQuiet: true)` com `guardsApproval: true`: com diálogo na tela ou turno em curso, o daemon segura, não digita. Devolve `{ queued: true }` na hora; a mensagem entra na conversa quando o Claude a grava (UserPromptSubmit), não no clique.
- **Aprovação:** reusa o caminho `work.approval*` do plano 3B: escreve a opção só se o pedido capturado ainda está na tela; senão `{ sent: false, reason: "pedido não está mais pendente" }`.
- **`/status`:** é do painel; pergunta `work.chat`-style ao registro, sem enviar nada ao agente.

### App: `ChatPanel`

- Painel de doca no molde do `WorkPanel`: `ChatPanelModel` (estado) + views SwiftUI, registrado em `PluginViews`. Um terminal por painel; o seletor lista só terminais Claude.
- Lista de entradas com id estável (`offset` da transcrição), anexando por `since`, sem reler tudo. Entradas de ferramenta recolhidas por padrão.
- **Cards inline:** `card.list` do terminal; um card aparece na posição em que foi criado. Clicar chama `card.act`; nada novo no modelo de autoridade.
- **Compositor:** a fila fica **no app** (lista de textos pendentes). O app só chama `terminal.say` quando o badge do terminal está idle, e de novo quando o diálogo fecha. O daemon mantém a guarda mesmo se o app errar o estado.
- O corpo do terminal **não é tocado**: o painel é irmão, não pai. É a diferença central da v1.

### Segurança (a lição repetida das ondas anteriores)

- Texto da transcrição é entrada hostil: limpar controle/bidi, cortar tamanho (resultado de ferramenta ~8 KiB, texto ~64 KiB, como na v1), mascarar segredos (`LotBoards.scrub` com os segredos do usuário). Rótulo "gerado por <terminal>" nos cards.
- Nenhum texto do agente vira link clicável sem validação (regras do `PushOutput.shown`).
- O painel não aprova nada que o usuário não clicou. Aprovação sempre revalida a tela.
- Mensagem enviada pelo compositor é do usuário: vai com o mesmo rótulo de um turno digitado, não como instrução de agente.

## Abordagens consideradas

1. **Chat no lugar do corpo do terminal (a v1).** Descartada: dois donos da tela, diálogos duplicados, remontagem frágil.
2. **Painel ao lado, só leitura.** Seguro, mas não prova o que mais interessa (responder de lá).
3. **Painel ao lado com leitura e compositor mínimo (escolhida).** Prova a leitura estruturada e a fila com diálogo, que é o risco real; o TUI segue intacto.

## Casos de borda a pinar com teste

- Diálogo aparece depois do clique em Enviar, antes da digitação: nada é digitado; a mensagem fica na fila.
- Aprovar depois de o usuário já ter respondido no terminal: nada escrito, "pedido não está mais pendente".
- Transcrição rotaciona (`/clear`, resume): o cursor antigo é inválido; `terminal.chat` devolve `next` novo e o painel recomeça sem duplicar.
- Resultado de ferramenta enorme ou linha maior que o limite: cortado com marca, painel não trava.
- Terminal fecha: painel mostra "encerrado", fila é descartada com aviso, nada é reenviado.
- Mensagem longa com quebras de linha e texto que parece comando (`/clear`, `!rm`): vai como texto do prompt, sem interpretação do painel além de `/status` e `/limpar` locais.
- Dois painéis no mesmo terminal: ambos leem; só um compositor por vez envia (o segundo avisa).

## Fatias (cada uma entrega algo testável)

1. **Leitura:** `ChatEntry` (CollieCore, puro) + `ChatTranscript` (transcrição → entradas, reusando `ClaudeCheck`), `terminal.chat` e `chatChanged`. Testes com transcrições de fixture (inclui rotação, linha gigante, segredo).
2. **Painel só leitura:** `ChatPanel` com entradas e cards inline.
3. **Compositor:** `terminal.say`, fila no app, `/status`. Testes: diálogo na tela, turno em curso, Enter vs Shift+Enter, ordem da fila.
4. **Aprovação pelo chat:** revalidação da tela, teste do pedido obsoleto.

A fatia 4 pode ser cortada se a 3 já bastar.

## Decisões do dono (2026-12-28)

1. A fila **avisa** quando uma mensagem enfileirada durante um diálogo pode estar defasada, com a hora em que foi enfileirada. Sim.
2. O painel abre **sob demanda** no corte 1 (não abre sozinho). Assumido: o dono perguntou o que era e a sugestão ficou.
3. `/status` entra na fatia 3, não na 1: é a pergunta de status respondida pelo registro do trabalho, sem enviar nada ao agente.
4. A v1 era um substituto do corpo do terminal; este desenho não substitui nada. O dono aprovou seguir assim.

## Fatia 1, como foi feita

- `ChatEntry` (CollieCore): `kind` user | assistant | tool | notice; `id` estável; ferramenta com `tool`, `label`, `state` (running | ok | error).
- `ClaudeCheck.chat` / `readChat` (`Context/ClaudeChat.swift`): as mesmas linhas que o `check` lê, como entradas. O helper `userBody` foi extraído e agora é compartilhado com o renderer do `check`. Cada teste de golden compara o chat com o texto do `check` (usuários, ferramentas e estados).
- `terminal.chat` (app apenas, fora do MCP): `{entries, settled, next, now, reset, sidechain}`. `settled` traz o fim de ferramentas cuja linha uma leitura anterior já devolveu, para o painel atualizar a linha que já tem.
- Não feito: `chatChanged` (fatia 2), resultado de ferramenta, Cursor e Codex.

## Fatia 2, como foi feita

- Painel `chat` ("Conversa"), embutido, aberto sob demanda: menu Janela/Visualizar ao lado de Tokens ("Conversa"), ou `panel.open` com `plugin: chat`. Somente leitura.
- O aviso de mudança não virou caso novo de `StreamFrame`: é o evento de plugin `chat.changed {terminal}`, declarado em `PluginSpec.events` e emitido por `pluginEmitted` aos painéis `chat` abertos. Quem emite: o hook do Claude (`claudeHook`, que guarda o caminho da transcrição, e o hook de plugin). Evita mexer nos decodificadores do app e do remoto.
- `terminal.chat.list` (só o app) devolve `[{id, name}]` dos terminais Claude (agente `claude` ou com transcrição conhecida).
- `ChatPanelModel` (puro, testado): lê por `since`, junta entradas por id sem duplicar, aplica `settled` às ferramentas, recomeça em `reset`, limita a 1000 entradas, descarta a leitura que chega depois de trocar de terminal, junta rajadas de `chat.changed` em uma janela de 300 ms (`RefreshCoalescer`).
- Não há cartões no painel ainda (renderização real vive no `CollieApp`): fica para a fatia de cartões.

## Cursor e Codex (não verificado; precisa de spike)

- **Cursor:** os hooks nomeiam um arquivo de transcrição e o `TranscriptChunk` já lê o formato (`role` no topo, texto das mensagens). Não se sabe se traz chamadas de ferramenta nem se é gravado durante o turno. Os hooks `preToolUse`/`postToolUse` dão o início e o fim das ferramentas ao vivo. Sem hook de fim de turno: a fila do compositor seria menos confiável que no Claude.
- **Codex:** `RotationDriver` diz que não há hook de ferramenta nem transcrição para o Collie. Existem arquivos de rollout em disco (o limite de uso já lê `token_count`), mas nenhum código lê as mensagens deles.
- Próximo passo: um spike curto por agente com arquivos reais e uma fixture, antes de código de produção. O painel mostraria selo "parcial" onde faltar dado.

## Perguntas abertas (decisão do dono)

1. A fila deve **avisar** quando a mensagem enfileirada durante um diálogo pode estar defasada (o contexto mudou)? Sugestão: sim, com a hora em que foi enfileirada.
2. O painel pode ficar **aberto por padrão** ao lado de todo terminal Claude, ou só sob demanda? Sugestão: sob demanda no corte 1.
3. `/status` deve existir já no corte 1 ou esperar o `@`? Sugestão: entra, é barato e não gasta token.
4. Por que a v1 foi revertida? Se houve uma razão de produto além do atrito técnico, este desenho precisa dela.

## Como saberemos que valeu

Medido no uso, não por opinião: (a) o painel mostra a conversa certa em 100% de transcrições de fixture e no uso real de uma semana, sem divergir do TUI; (b) a fila nunca digita num diálogo (teste e uso); (c) o dono usa o compositor em vez de digitar no TUI em pelo menos metade das mensagens de um dia de trabalho. Se (c) não acontecer, o corte 2 (`@`) não se justifica.
