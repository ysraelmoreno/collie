# Rules.md por terminal — design

Data: 2026-12-11 · Bay: `rules-for-new-terminals`

## Problema

Um usuário repete as mesmas especializações a cada agente que cria ou delega: como agir, como delegar,
que regras passar a cada novo agente. Ele quer escrever isso uma vez, em markdown, no momento de criar o
terminal, sem commitar arquivo no repositório.

## Decisões (do usuário, 2026-12-11)

1. **Injeção nativa por agente**, não pelo SessionStart.
2. **Regras do projeto** = Rules.md do cercado (dados do Collie) **+** arquivo opcional do repo `.collie/rules.md`.
3. **Herança no summon**: o filho recebe só as regras que o Pastor passar em `--rules` **+** as do projeto
   (se "somar" estiver ligado). As regras pessoais do Pastor nunca passam ao filho.

## Camadas

| Camada | Onde fica | Quem edita |
|---|---|---|
| Projeto (cercado) | `<CollieRoot>/rules/paddocks/<paddockId>.md` (pasto: `rules/pasture.md`) | App (cercado → Regras) |
| Projeto (repo, opcional) | `<projectRoot>/.collie/rules.md` | Usuário, à mão |
| Terminal | `<CollieRoot>/rules/terminals/<terminalId>.md` | App (sheet → Avançado), `summon --rules` |

- Nada disso vai para o git. Para o arquivo do repo, o Collie acrescenta `.collie/rules.md` ao
  `.git/info/exclude` (exclusão local, não commitada) na primeira vez que o lê ou que o app o cria.
- `<CollieRoot>/rules/` fica fora do perfil de escrita do sandbox: o agente não altera as próprias regras.
- `TerminalRecord` ganha `rulesInheritProject: Bool?` (nil = true). O texto não entra no workspace.json, só o arquivo.

## Composição (no launch)

`RulesComposer.compose(terminal:, paddock:, projectRoot:) -> String?`, na ordem:

```
# Collie rules: project            (se inheritProject e houver conteúdo)
<cercado>
<repo .collie/rules.md>
# Collie rules: this terminal      (se houver)
<terminal>
```

Vazio → nil (nenhuma flag é passada). Limite: 16 KiB no total; acima disso trunca linhas inteiras do fim
da camada do projeto primeiro e avisa no log do daemon. Segredos conhecidos (`auth.secrets()`) são removidos (`scrubbed`).
O texto composto vai para `<hooksDir>/<id>.rules.md` (0600), ao lado de `<id>.claude.json`, e é apagado em `removeHooks`.

## Injeção (AgentLaunch.launchSpec)

- **Claude**: `--append-system-prompt-file '<hooksDir>/<id>.rules.md'`. Conferir com o `claude --help` instalado;
  se a flag não existir no modo interativo, usar `--append-system-prompt "$(cat …)"`.
- **Cursor**: `rules/collie-rules.mdc` no plugin (`alwaysApply: true`), igual ao `collie-delegate.mdc`.
  Também entra no `additional_context` do sessionStart (o cursor-agent 2026.11 ignorou regra sozinha;
  ver `delegateBrief`), dentro do teto de 10 000.
- **Codex**: `-c` com a chave de instruções da versão instalada (0.173: conferir `developer_instructions`
  ou `model_instructions_file` em `codex --help`/docs). Sem suporte: registrar no log e seguir sem.
- **Shell/custom sem agente**: ignora.
- Revisor do loop (`reviewerNoMcp`/`reviewerHooksBare`): **nunca** recebe regras (texto que o julgado pode escrever).

Regras mudam só no próximo launch: o sheet de edição mostra "vale depois de reiniciar", como Pastor/preset.

## Delegação (summon)

- `summon` ganha `rules` (.string, texto markdown) e `rules-file` (.string, caminho dentro do projeto do chamador)
  e `no-project-rules` (.flag → `rulesInheritProject = false`). CLI e MCP.
- O daemon grava `rules/terminals/<novoId>.md` antes do launch.
- A orientação do Pastor ganha uma linha: "Give a summoned agent its own rules with `--rules`; it never sees yours."
  (curta: a orientação tem teto de 1500.)
- `herd_save`/`herd_apply`: as regras do terminal viajam com o herd (campo `rules` opcional por terminal).

## UI

- **TerminalSheet** (criar e editar): `DisclosureGroup("Avançado")` no fim do formulário, fechado por padrão
  (aberto na edição se já houver regras). Dentro:
  - `TextEditor` mono, ~10 linhas, placeholder com exemplo ("## Como agir…", "## Ao delegar…").
  - Toggle "Somar às regras do projeto" (padrão ligado) + legenda com quantas linhas o projeto tem e um link "Editar regras do projeto".
  - Na criação, o texto não é lembrado em UserDefaults (como `free`).
- **Regras do projeto**: sheet `ProjectRulesSheet` aberto pelo link acima e pelo menu do cercado. Edita o arquivo do cercado;
  mostra (somente leitura) se existe `.collie/rules.md` no repo, com botão "Abrir no editor".
- Protocolo: `spawn` e `update` ganham `rules: String?` e `rulesInheritProject: Bool?`; novos comandos
  `rules.get` / `rules.set` (`scope: terminal|paddock`, `target`) — só o app (não MCP, não terminais).

## Testes (só os novos/alterados, via `--filter`)

- `RulesComposerTests`: ordem, inherit off, vazio → nil, truncamento a 16 KiB, scrub.
- `AgentLaunchTests`: flag do Claude presente/ausente; `.mdc` do Cursor criado/removido; revisor sem regras.
- `SummonRulesTests`: `--rules` grava o arquivo do filho; filho não herda o arquivo do Pastor; `--no-project-rules`.
- `WorkspaceTests`: decode de record antigo → `rulesInheritProject == nil` (= true).

## Fora de escopo

Templates/biblioteca de regras reutilizáveis; regras por lote; edição ao vivo sem reiniciar.
