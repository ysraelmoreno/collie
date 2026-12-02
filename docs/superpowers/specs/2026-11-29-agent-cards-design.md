# Cards gerados por agentes (Generative UI, fase 2) — design

Status: **aprovado em desenho pelo dono em 2026-11-29; construção prevista para a v1.1.0 (não entra na v1.0.0). Nada implementado.**

## Intenção
Hoje só o Collie sabe desenhar um card nativo (laço, aprovação de app, cartão de land). Um agente que quer mostrar "o dev server está no ar na porta 3000, aqui estão os logs, botão parar" precisa escrever um App inteiro (manifesto, `ui/index.html`, aprovação) ou despejar texto no terminal. Queremos: **o agente descreve o card em dados; o app o desenha nativo, ao lado do terminal que o criou, e o card volta como ferramenta para o agente**.

## O que já existe (não refazer)
- **Apps do cercado**: manifesto v2, aprovação pelo dono com SHA-256 fixado, comandos `runs: "http"`, eventos SSE, `service.start` com supervisão e health (`AppServices.swift`, `PaddockApps.swift`), `collie app adopt`.
- **Card nativo flutuante**: `LoopFloat` / `LoopSection` / `AppCard` (SwiftUI, ancorado ao terminal, pílula quando recolhido).
- **Posicionamento**: `nearestFreeFrame` (terminais e prévias), `PanelPlacement` (`canvas`, `dock.*`, `headless`).
- **Quadro** (cards de kanban por MCP): outra coisa, para tarefas; não confundir.

## Metas
1. `collie ui show --spec <json|arquivo>`: abre um card nativo ao lado do terminal que o chamou. Sem manifesto, sem aprovação, **desde que a spec só use o catálogo e ações que o daemon já conhece**.
2. `collie ui update <id> --data <json>`: o agente empurra dados; o card se redesenha.
3. `collie ui close <id>`; o card some sozinho quando o terminal que o criou fecha.
4. Ações do usuário (botões, formulários) chegam ao agente como **aviso de dado** (mesmo canal dos eventos de app: nunca instrução).
5. Um tipo **`process`** pronto para dev server: nome, comando, estado (parado/subindo/no ar/falhou), porta, saúde, últimas linhas do log, botões iniciar/parar/reiniciar/abrir.
6. Escape: `collie ui show --html` num painel isolado (a abordagem C já decidida pelo dono) para o que o catálogo não cobre.

## Não metas
- O card **não** executa nada por conta própria e **não** é um App novo: não toca arquivo, rede nem comando do sistema.
- Sem persistência no cercado: o card é efêmero (some com o terminal ou no `close`). Persistência é um passo à parte.
- Sem janelas nativas de outros processos, sem WebView com rede no catálogo nativo.
- O agente nunca aprova nada pelo dono.

## Modelo de autoridade (o ponto central)
A lição repetida das ondas anteriores: **a spec do card não carrega autoridade**; quem decide o que um botão faz é o daemon.
- **Ações são nomes de comandos do daemon numa lista fechada**, não strings do agente. Cada ação do card aponta para uma *ação registrada* (`notify-agent`, `open-url-loopback`, `process.start|stop|restart`, `copy`, `dismiss`...). Um botão "rodar `rm -rf`" é impossível por construção: não há ação que receba um comando livre.
- **Processo/dev server** não nasce de um clique do agente. O `process` card **referencia um App aprovado** (`.collie/apps/<id>/`, que já tem `service.start`, aprovação e pin). Sem app aprovado, o card mostra "aguardando aprovação" e o cartão de aprovação de sempre aparece para o dono. Isso reaproveita 100% a supervisão e o ciclo de vida existentes (sem processo órfão no quit, como no proxy do host mode).
- **Ações que saem do card** (abrir URL, copiar) só funcionam para loopback e para texto limitado; `open-url` recusa qualquer host que não seja `127.0.0.1`/`localhost`/`::1`.
- **Todo texto do card vem do agente = entrada hostil.** Limpar controle/bidi, limitar comprimento e quantidade de linhas, nunca montar link clicável sem validação (as mesmas regras do `PushOutput.shown`); a UI rotula "gerado por <terminal>".
- **Limites**: no máximo N cards ativos por terminal e M por cercado, tamanho máximo da spec (ex.: 64 KiB), taxa máxima de `update` (descarta o excesso, sem acumular).
- Ação do usuário → aviso `ui.action` ao terminal criador, rotulado como **dado**; o card **só** entrega às ações do próprio criador.

## Catálogo v1 (declarativo, versão 1)
`text`, `status` (rótulo + estado + cor semântica), `list`, `table`, `code` (mono, com limite), `progress`, `chart` (linha/barras simples), `form` (campos tipados), `buttons`, e o tipo composto `process`. Cada nó tem `id` estável; `update` troca dados por `id` (não redesenha tudo). Tema, acessibilidade (rótulos, ordem de foco) e modo escuro vêm do tema nativo, o motivo de preferir spec a HTML.

Exemplo (dev server):
```json
{ "v": 1, "kind": "process", "title": "Servidor de desenvolvimento",
  "app": "devserver",
  "show": ["state", "port", "health", "log"], "logLines": 20,
  "actions": ["process.start", "process.stop", "process.restart", "open-url"] }
```
Exemplo (checklist de release, sem processo):
```json
{ "v": 1, "kind": "card", "title": "Antes do v1.0.0",
  "nodes": [ {"id":"ci","type":"status","label":"CI da main","state":"running"},
             {"id":"run","type":"buttons","actions":[{"id":"recheck","label":"Reler CI","do":"notify-agent"}]} ] }
```

## Posição e ciclo de vida
Nasce com `createdBy` = terminal que chamou, em `nearestFreeFrame`, recolhível em pílula (como o `LoopFloat`). Fecha: `close`, terminal fechado, daemon reiniciado (card não sobrevive: efêmero). O `process` card sobrevive ao fechamento do card porque o processo é do App.

## Por onde começar (fatias pequenas, cada uma com revisão)
1. **Núcleo puro**: schema da spec v1, validação e limites (texto → valor, sem UI). Testes de hostilidade (spec enorme, controle/bidi, ação desconhecida, URL fora do loopback).
2. **Daemon**: `ui.show|update|close`, registro por terminal, avisos `ui.action`, limites e taxa. Sem app ainda.
3. **App**: renderer SwiftUI do catálogo, ancorado como o `LoopFloat`.
4. **`process` card** ligado aos Apps (sem criar modelo de processo novo).
5. **Escape HTML** (`--html`): painel isolado, CSP fechada, só a ponte `window.collie`; por último.

## Riscos e perguntas ao dono
- **Spam e distração**: cards demais. Limites por terminal/cercado resolvem o pior caso; o resto é política (ex.: o card do laço tem prioridade).
- **Superfície de ataque nova**: o renderer processa dado do agente. Mitigação: spec fechada, validação pura, fuzz/hostilidade nos testes, nenhum nó executa nada.

## Decisoes do dono (2026-11-29)
1. O card `process` **exige o App aprovado** na v1 (sem "dev server efemero aprovado so pelo clique do card").
2. Os cards sao **efemeros** (somem com o terminal, no `close` ou ao reiniciar o daemon); persistencia no cercado fica para depois.
3. O card do laco atual (`LoopFloat`) **nao migra** para a spec; fica como esta.

## Esclarecimento do dono (2026-11-29): os cards sao de uso livre
Dev server era **so um exemplo**. Os cards podem ser qualquer coisa: uma lista de tarefas que nao e do laco, um painel de revisao, um roteiro de teste manual, um quadro de decisao, um comparador, um relatorio vivo etc. Consequencias para o design:
- O **catalogo generico** (`kind: "card"` com `nodes`) e o nucleo; `process` e um tipo **especializado** (so ele exige App aprovado porque so ele sobe processo).
- O catalogo precisa de **interacao generica segura**: marcar item, escolher opcao, enviar formulario, copiar, dispensar; tudo volta ao agente como **dado** (`ui.action`), e o agente decide o que fazer.
- A **autoridade nao muda**: spec = dado; botoes = acoes registradas; texto sanitizado e limitado; limites por terminal/cercado; o agente nunca aprova nada. Quanto mais livre o conteudo, mais importante esse limite.
- A fatia 1 (nucleo puro) valida o **catalogo todo** (nodes, estado, acoes), nao so o `process`.

## Decisoes finais (2026-11-29)
- Pilha de cards por terminal: o card do **laco fica sempre no topo**; os livres entram abaixo, em ordem de criacao; com mais de 2, os mais antigos recolhem em pilulas; cada card diz quem o gerou; limite de cards por terminal.
- Escopo: **v1.1.0**. As previas (mockups) feitas no Collie: "Collie completo com cards" e "Laco e card no mesmo terminal".

## Decisoes do plano (2026-11-29, `cards-1/plano.md`)
- Limites: 4 cards por terminal, 16 por cercado; o excedente e recusado.
- Escape HTML (fatia 5) fica para a **v1.2**; a v1.1.0 entrega as fatias 1 a 4.
- Card dispensado pelo dono avisa o criador com `ui.action` de `dismiss` (dado).
- No fio: `card.show|update|close|act` (`ui.*` e stream de admin); o CLI segue `collie ui ...`.
- `process.restart` so aparece quando o App declara `service.start`.
