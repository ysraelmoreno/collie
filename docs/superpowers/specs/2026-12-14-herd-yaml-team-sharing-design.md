# Rebanhos em YAML/JSON, compartilhados pelo repositório — design

Data: 2026-12-14 · Base: `af5570cf` (v1.2.2)

## Intenção

Um time desenha uma vez os terminais de um trabalho (quem existe, como age, o que sabe de início) e todos usam o
mesmo desenho. Escreve-se à mão, revisa-se por PR, ou cola-se o texto no app.

## Como é hoje

- Rebanho: `.collieherd` (JSON, `format: 1`) em `<CollieRoot>/herds`, mais os de fábrica (`Herd`, `HerdStore`).
- Importar e exportar por arquivo (`herd.import`/`herd.export`, só o app), com tela de conferência.
- `role` é o primeiro prompt, digitado no terminal depois que ele sobe.
- `rules` por terminal viaja no rebanho e entra no system prompt (`RulesComposer`, teto de 16 KiB no total).
- **Falha:** a conferência (`HerdPreviewList`) não mostra `rules`. Um arquivo alheio injeta instruções que
  ninguém viu.

## Objetivos

1. Autoria em YAML ou JSON, por arquivo ou texto colado.
2. Contexto inicial no rebanho (texto ou arquivo), para todos ou para um terminal.
3. Rebanhos e regras commitados no repositório do projeto e listados pelo Collie.
4. Conferência mostra tudo o que entra nos agentes.

## Não objetivos

Pacotes ou assinatura de repositórios externos; sincronização; arrastar nós no editor; persona/`role` como
conceito; atualizar terminais já abertos quando o arquivo muda; mudar `.collie/rules.md` (continua fora do git,
decisão de 2026-12-11).

## Abordagens consideradas

| Abordagem | A favor | Contra |
|---|---|---|
| Passar arquivo (hoje) + colar | barato | cópia que nunca atualiza, sem revisão |
| **Arquivos no repo do projeto** (escolhida) | `git pull` atualiza, revisão por PR, caminhos relativos funcionam | não serve entre repositórios |
| Pacote em repo git próprio, assinado | serve vários repos e gente de fora | busca, versão, confiança e cache: outro projeto |

## Formato

```yaml
name: Feature checkout
summary: Pastor e backend
paddock: true
context: { file: docs/Context.md }        # todos os terminais
terminals:
  pastor: { agent: claude, shepherd: true }
  backend:
    agent: claude
    context: |                            # só este
      Mexa apenas em services/payments.
    rules:
      - { file: .collie/rules/backend.md }
      - Responda ao Pastor com os arquivos alterados.
    prompt: Leia o contrato da API e proponha o plano.
leashes: [[pastor, backend]]
```

| Campo | Onde | Valor |
|---|---|---|
| `name` | raiz | obrigatório |
| `summary`, `paddock`, `folder` | raiz | como hoje (`paddock` é o `wantsPaddock`) |
| `context` | raiz e terminal | texto, `{file}`, ou lista dos dois |
| `terminals.<chave>` | | `agent` (os valores de `Preset`), `command` (só `custom`), `shepherd`, `rules`, `context`, `prompt`, `frame` |
| `rules` | terminal | texto, `{file}`, ou lista dos dois |
| `panels.<chave>` | | `plugin`, `placement`, `state`, `frame` |
| `leashes` | raiz | pares de chaves |

- `rules` diz como agir; `context`, no que se trabalha; `prompt`, o que fazer agora (opcional; sem ele o terminal
  abre parado). `role` é aceito como sinônimo de `prompt`.
- `.collieherd` antigo (`format: 1`, `terminals` em lista) continua aceito sem mudança.
- **Vários Pastores**, como no cercado: `HerdFormat.validate` deixa de exigir no máximo um (hoje até salvar um
  canvas com dois Pastores falha). Pastores podem ter guia entre si.
- Sem `frame`, os Pastores ficam em cima e os demais em linhas de até 4, na ordem do documento (muda o
  `withGridFrames`, que hoje põe tudo numa linha). O mapa do modal é desenhado dos terminais, painéis, guias e
  `frame` do rebanho; a mesma posição vale na aplicação, então o mapa é o que aparece no canvas.
- Os limites e validações de `HerdFormat.validate` continuam. No formato novo, além deles: chave desconhecida
  (`contxt:`) e chave repetida são erro; âncoras e apelidos YAML são recusados.

## Leitura

- Só o daemon lê o formato novo: comando `herd.check {text, cwd}` (só o app) devolve o rebanho já resolvido e o
  digest. O app deixa de decodificar o arquivo por conta própria.
- Biblioteca: [Yams](https://github.com/jpsim/Yams), versão fixada com `exact:`, ligada a `CollieDaemonKit`.
  Regra nova em `scripts/ci/architecture-rules.txt`: `forbid-closure CollieApp Yams`. A CLI `collie` passa a
  ligá-la junto, por depender de `CollieDaemonKit`.

## O que se guarda e onde se resolve

- Importar ou colar guarda o **texto de origem**, com as referências `{file}`; nada é copiado para o rebanho.
- Cada prévia resolve os `{file}` de novo: salvos e colados, contra a pasta escolhida no formulário; do repo,
  contra a árvore onde o próprio YAML está. Mudar a pasta refaz a prévia.
- "Do repo" é lido da pasta do cercado na tela (a worktree dele, para revisar um branch de PR); sem cercado, da
  pasta do formulário.
- Os terminais recebem o conteúdo que foi conferido, também no cercado novo (cuja worktree pode diferir).
- Um Pastor não aplica rebanho com `{file}`: o conteúdo pode ter mudado desde a última conferência humana.

## Arquivos citados (`{file}`)

- O caminho real (atalhos resolvidos) tem de ficar dentro do projeto, ser arquivo comum, `.md` ou `.txt`, até
  16 KiB. Isso barra `~/.ssh` e também um `.env` do próprio projeto.
- Faltando ou fora das regras: a conferência diz qual e a aplicação é recusada.
- O conteúdo entra no rebanho resolvido e no digest: se o arquivo mudar entre a conferência e a aplicação,
  `expect` recusa.
- Segredos conhecidos são removidos (`LotBoards.scrub`), como nas regras.

## Entrega ao agente

- Na aplicação, `rules` vai para `rules/terminals/<id>.md` (como hoje) e o contexto (raiz + terminal, nessa
  ordem) para `rules/terminals/<id>.context.md`. É uma cópia: editar o arquivo do repo não muda quem já abriu.
- `RulesComposer` acrescenta a seção `# Collie context` depois das regras. Mesmo canal para Claude
  (system prompt), Codex (`developer_instructions`) e Cursor (`collie-rules.mdc` + `additional_context`).
- Shell e `custom` não recebem nada: a conferência avisa.
- Teto: o contexto conta nos mesmos 16 KiB do `RulesComposer`, junto das regras do projeto e do terminal. A
  aplicação compõe o texto como o launch faria e, se algo fosse cortado, é recusada. (O corte do launch continua
  valendo para o que crescer depois; o contexto é o último a ser cortado.)
- Cursor: a cópia do `sessionStart` é cortada no que sobra dos 10.000 caracteres (pode sobrar perto de 3.000,
  depois da memória e do texto do Pastor). O `.mdc` leva tudo, mas o cursor-agent 2026.11 ignorou uma regra só
  em `.mdc`. A conferência avisa quando passar de 3.000. A medição manual com a versão atual foi adiada: até lá, o
  aviso é a única proteção.
- Um Pastor que aplica um rebanho faz o papel do **primeiro** Pastor do arquivo (ordem do documento) e já está
  aberto: esse não recebe `rules`, `context` nem `prompt`, e o resultado avisa. Os outros Pastores são criados,
  com os mesmos limites do `summon --shepherd` (profundidade e quantidade). (Decisão minha.)
- O revisor do laço continua sem receber nada.

## Rebanhos do repositório

- `<projeto>/.collie/herds/*.{yaml,yml,json}`, lidos do projeto do cercado na tela.
- Aparecem em `herd.list` com origem `repo` e marca "do repo". `id` = nome do arquivo (slug). Não substituem os
  de fábrica nem os salvos: id repetido aparece duas vezes, separado pela origem.
- Só o app aplica um rebanho do repo, sempre pela conferência. Um Pastor vê na lista e não aplica: senão o texto
  de um colega rodaria sem ninguém ler. (Decisão minha; dá para abrir depois com aprovação por digest.)
- Nada é executado só por abrir o projeto.

## Interface

- "Importar…" oferece arquivo (`.yaml`, `.yml`, `.json`, `.collieherd`) ou uma caixa para colar, com "Conferir".
- Conferência: avisos, contexto do rebanho e um cartão por terminal (comando, prompt, **regras**, **contexto**, texto
  integral, com o caminho de origem), depois painéis, guias e cercado. O botão continua preso a rolar até o fim.
- "Exportar…" grava o formato novo, YAML ou JSON pela extensão, com textos longos em bloco e `{file}` mantidos.
  `.collieherd` deixa de ser gerado (versões antigas não leriam o contexto); continua sendo importado.
- Desenho do modal: `docs/pages/herds-modal/index.html` — lista por origem (repo, salvos, fábrica), mapa dos
  terminais e guias, cartão por terminal com prompt, regras e contexto, caixa de colar.

## Criar no app

- "Novo rebanho" abre um editor: lista de terminais, o mapa, os campos do escolhido (nome, agente, **Pastor**,
  **guias: ligado a**, regras, contexto, prompt) e, ao lado, o arquivo, **editável**.
- Formulário e arquivo mexem no mesmo modelo e o mapa segue os dois. Com o arquivo inválido, o mapa fica no
  último válido, o erro diz a linha e não dá para salvar.
- Guia não tem direção (um par); liga terminal com terminal ou com painel, nunca painel com painel. Painéis
  entram e saem no editor como os terminais.
- Pastor é uma marca por terminal: nenhum, um ou vários. O editor não começa com um Pastor marcado.
- Mudar pelo formulário reescreve o arquivo: comentários e formatação escritos à mão se perdem (o editor avisa
  quando há comentário). `{file}` é mantido.
- O arquivo é lido pelo daemon (`herd.check`): uma chamada em voo por vez, a próxima leva o texto mais recente
  (sem temporizador).
- Parte de vazio, de um rebanho existente ou do canvas atual; este último substitui o "Salvar canvas como
  rebanho" de hoje (`SaveHerdSheet`), que passa a abrir o editor preenchido.
- Terminal novo nasce ligado ao Pastor que estiver escolhido; sem um escolhido, ao único que houver; com vários
  ou nenhum, solto. Posição é a automática; quem quer arrumar à mão arruma no canvas
  e salva de lá.
- Grava o mesmo formato novo: não há segundo modelo.

## Fatias

Cada checagem falha antes da fatia. Só `swift test --filter`.

| # | Entrega | Checagem |
|---|---|---|
| 0 | Conferência mostra `rules` (sai sozinha, numa correção) | teste: a prévia expõe o texto de `rules` de cada terminal |
| 0b | Vários Pastores no rebanho (pode sair junto da 0) | teste: rebanho com dois Pastores ligados valida, e a aplicação cria os dois como Pastores |
| 1 | `context` no modelo e na entrega | teste: terminal aplicado recebe `# Collie context` no texto composto; acima de 16 KiB é recusado |
| 2 | Formato novo, `{file}`, `herd.check` | teste: o exemplo acima vira `Herd`; chave errada, apelido, `.env` e caminho fora são recusados |
| 3 | Colar, importar e exportar no app | teste do `HerdsModel`: colar chama `herd.check` e só "Importar" grava |
| 4 | Rebanhos do repo | teste: arquivo em `.collie/herds` aparece na lista; Pastor não aplica |
| 5 | Editor com mapa ao vivo | teste: adicionar terminal no modelo do editor cria o nó e a guia ao Pastor, e o gravado é relido igual |

## Fica para quem implementar

Versão do Yams; nomes dos tipos.
