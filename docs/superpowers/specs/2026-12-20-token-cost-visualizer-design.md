# Token cost visualizer (desenho)

Funcionalidade **pública**: vai para todos os usuários do Collie. Decisão do dono em 2026-12-20: abordagem B (livro-caixa em tempo real).

## Intenção e porquê

Depois de olhar o painel, a pessoa deve conseguir responder duas perguntas:

1. **"Esta sessão está cara?"** Quanto gastou, em relação ao que é normal para ela, e o que pesou.
2. **"O Collie vale a pena?"** O que o Collie adicionou ao contexto, o que cortou e o que evitou, num saldo honesto.

Hoje o Collie só mede tokens por trabalho de laço (`collie work usage`, "índice relativo, nunca dinheiro") e estima o que injeta (bytes ÷ 4). Não há total por sessão para um terminal comum, e nada diz se o Collie compensa.

## Metas, não metas, anti-metas

**Metas**
- Total de tokens por sessão e por turno, com entrada nova, saída, cache lido e cache escrito.
- Tamanho atual da janela de contexto da sessão.
- Comparar a sessão com o histórico do próprio usuário e apontar o que pesou.
- Saldo do Collie em três linhas: adicionou (medido), cortou (medido), evitou (estimado, marcado como estimativa).
- Painel no app, `collie tokens` na CLI e uma ferramenta MCP, para o agente também saber quanto custa.

**Não metas**
- Dinheiro, em qualquer forma: sem preço, moeda ou conversão (decisão do dono).
- Cobrir Codex e Cursor com uso real: só o Claude expõe uso por mensagem nas transcrições.
- Prever o gasto futuro.

**Anti-metas (seria uma falha mesmo funcionando)**
- Mostrar "economia" inflada ou apresentar estimativa como fato.
- Gravar ou enviar texto de prompt, de arquivo ou de saída. Só contagens.
- Qualquer dado sair da máquina.
- Atrasar um gancho do agente. Ganchos rodam em série e somam latência à sessão.

## Restrições

- Só contagens, sempre local, na mesma árvore de métricas do Collie.
- O caminho da transcrição vem do gancho e é controlado pelo agente: só é lido depois de `TranscriptChunk.allowed` (já existe).
- Texto do app em pt e en pelo `tr()`; sem texto interno.
- A camada de contexto desligada (`COLLIE_CONTEXT=off`) deve aparecer como "Collie sem camada de contexto" no saldo, e não como zero enganoso.

## Abordagens

| | O que é | Prós | Contras |
|---|---|---|---|
| A. Leitura sob demanda | O painel lê as transcrições e `context.jsonl` quando abre | Nada novo a guardar | Lento em sessões grandes; perde o histórico se a transcrição sumir; sem comparação entre sessões |
| **B. Livro-caixa** (escolhida) | A cada fim de turno o daemon grava uma linha de contagens por sessão e turno | Painel vivo e rápido, histórico próprio, comparação com as sessões do usuário | Um arquivo novo de números; a leitura da transcrição precisa ser robusta |
| C. Só estimativas do Collie | Usa só o que já é medido | O mais barato | Não responde "está cara?" em termos absolutos |

Escolhida: **B**, com a leitura de A para preencher o passado de sessões que o livro-caixa ainda não viu.

## Desenho

### 1. Livro-caixa

`<root>/metrics/tokens.jsonl`, irmão de `context.jsonl`: mesma rotação (8 MiB, um arquivo antigo `.1`), mesmo cuidado de nunca gravar texto. Uma linha por turno do agente:

`at, session` (hash curto), `agent, model, paddock` (hash curto, nunca o nome), `turn` (número), `input, output, cacheRead, cacheWrite` (tokens da mensagem), `window` (entrada + cache lido + cache escrito do último turno: o tamanho da janela), `toolOut` (tokens estimados das saídas de ferramenta do turno, só contagem), `src` (`transcript` quando vem do uso real do agente, `estimate` quando só dá para estimar).

### 2. Captura

No gancho de Stop (que já existe), o daemon **enfileira** a leitura e responde na hora; a leitura roda fora do caminho do gancho. Ela lê só o trecho novo da transcrição desde o último deslocamento guardado por sessão, soma o `usage` das mensagens do assistente e escreve a linha. Na primeira vez que vê uma sessão, lê a transcrição inteira (preenche o passado). Falha silenciosa: erro de leitura nunca vira erro de gancho, só uma linha `estimate` ou nada.

### 3. Saldo do Collie

Junta `tokens.jsonl` com `context.jsonl` por sessão e janela de tempo:
- **Adicionou (medido):** tokens injetados (memória, orientação, regras, checklist, foco).
- **Cortou (medido):** `tokensIn − tokensOut` das saídas embrulhadas.
- **Evitou (estimado):** rotação de contexto: (janela antes − janela depois) × turnos seguintes até o fim da sessão. Sempre rotulado "estimado".
- **Saldo:** mostrado em duas linhas, "só o medido" e "com o estimado".

### 4. "Está cara?"

- Gasto: entrada nova, saída, cache lido, cache escrito, e um **índice de custo relativo** com pesos documentados (cache lido ≈ 0,1×, cache escrito ≈ 1,25×, saída ≈ 5× a entrada nova), marcado como aproximação.
- Janela atual como fração do limite do modelo (tabela de limites por modelo no código).
- Comparação com a **mediana das últimas sessões do mesmo agente e modelo**, com no mínimo 5 sessões; abaixo disso, "sem base ainda".
- "O que pesou": os 3 turnos mais caros; cache perdido (muito cache escrito logo após uma pausa); saídas de ferramenta grandes.

### 5. Superfícies

- **Painel** (`ColliePlugins`, como o `MemoryPanel`): sessão selecionável; três cartões (Gasto, Janela, Saldo do Collie); linha do tempo por turno em barras empilhadas; lista "o que pesou"; comparação. Atualiza ao vivo.
- **CLI:** `collie tokens [--session <nome>] [--since <período>] [--json]` (esquema versionado).
- **MCP:** uma ferramenta de leitura (`token_usage`) para o agente, com saída pequena e passando pelo orçamento de saída.
- **Privacidade:** botão de apagar o livro-caixa e uma chave para desligar a captura.

### 6. Desempenho

Orçamento no gancho de Stop: fila e retorno em menos de 5 ms; a leitura é assíncrona, limitada por bytes por rodada e cancelada ao desligar o app. Nada de leitura no thread principal. Retenção de 90 dias.

## Plano de implantação

1. Leitor de uso da transcrição e livro-caixa, com fixtures de transcrições reais (sem texto).
2. Junção com `context.jsonl` e cálculo do saldo, com testes dos casos de borda (sessão sem Collie, camada de contexto desligada, rotação).
3. `collie tokens` e a ferramenta MCP.
4. Painel no app.
5. Texto público: CHANGELOG com `### Highlights`, arte `.art` para o "What's new", documentação de usuário.
6. Rodada de watcher no bundle real (precisão dos números contra o `/status` do próprio Claude).

## Minhas escolhas (o dono pode corrigir)

- **Sem dinheiro, nunca** (decisão do dono, 2026-12-20): nada de preço, moeda ou tabela de preços. Só tokens e um índice de custo relativo com pesos documentados, que não é dinheiro e é marcado como aproximação.
- **Só Claude tem uso real**; Codex e Cursor aparecem com as métricas do Collie e o rótulo "sem dados de uso do agente".
- **"Evitou" sempre estimado** e separado, para o saldo medido nunca depender de estimativa.
- **Captura assíncrona no Stop**, para não somar latência ao gancho.
- **Comparação com o próprio histórico** do usuário, e não com uma média global.

## O que fica para quem constrói

- Confirmar o formato exato do `usage` nas transcrições atuais do Claude, com amostras reais, e o que muda entre versões.
- Tabela de limite de janela por modelo e como mantê-la.
- Onde o painel mora na janela e como é aberto.
- Como achar a fronteira entre turnos numa transcrição (o que conta como um turno).
- Como Codex e Cursor guardam uso, se guardarem, para cobrir depois.

## Decisões do dono (2026-12-20)

1. **Saldo negativo: aceito.** Numa sessão curta o Collie pode ter custado mais do que cortou; o painel mostra o número com uma explicação em linguagem simples.
2. **Painel dentro da janela principal** (prévia `tokens-main-window`), e não numa janela própria.
3. **Sem dinheiro**, em nenhuma forma.
4. Abordagem **B**, o livro-caixa em tempo real.
