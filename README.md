# Collie

Canvas para orquestrar terminais de agentes (Claude, Codex, Cursor) no macOS: daemon (`collied`), CLI (`collie`) e app
SwiftUI/AppKit. Antes chamado Orq.

![Collie: agentes Claude e Codex num canvas, com cercado, simulador iOS e navegador](docs/screenshot.png)

## O que tem

- **Canvas** com terminais, guias entre eles e cercados (worktrees git ou pastas).
- **Painéis:** Navegador, Dispositivo (Android via adb/scrcpy, Simulador iOS via AXe), Design (figcraft), Diagrama
  (draw.io), Prévia de páginas HTML com comentários, Artifacts e Trabalho.
- **Memória** em três escopos (global, projeto e lote), injetada no prompt dos agentes.
- **Rebanhos:** equipes prontas de terminais e painéis.
- **Sandbox** (Seatbelt) em todo terminal, modo aberto (padrão) ou estrito.

## Instalar

macOS 15+, só Apple Silicon. Com o [Homebrew](https://brew.sh), pelo [tap do Collie](https://github.com/ysraelmoreno/homebrew-collie):

```sh
brew install --cask ysraelmoreno/collie/collie
```

Ou baixe o [`Collie.dmg`](https://github.com/ysraelmoreno/collie/releases/latest/download/Collie.dmg) e arraste o app para
`/Applications` antes do primeiro uso (em `~/Documents` ou `~/Downloads` o daemon trava na permissão de pastas). O app é
assinado com Developer ID e notarizado pela Apple, então o Gatekeeper o abre normalmente. Todas as versões:
[Releases](https://github.com/ysraelmoreno/collie/releases/latest). O app se atualiza sozinho; use **Reiniciar serviço**
quando ele pedir.

Vindo do Orq: feche o `Orq.app`, abra o Collie (dados e serviço são migrados) e apague o `Orq.app`.

## Compilar do código

Requer macOS 15 e Swift 6.2. Instale o `build/Collie.app` gerado em `/Applications`, como acima.

```sh
scripts/fetch-weblibs.sh   # obrigatório
scripts/bundle-app.sh      # gera build/Collie.app
```

Opcionais, cada um liga um recurso:

```sh
scripts/fetch-fonts.sh          # Space Grotesk e DM Mono
scripts/fetch-scrcpy-server.sh  # vídeo do painel Android
scripts/build-drawio.sh         # painel Diagrama
scripts/build-figcraft.sh       # painel Design (precisa de rustup + wasm32-unknown-unknown)
scripts/make-signing-cert.sh    # assinatura estável, mantém permissões do macOS entre builds
```

Desenvolvimento: `swift build` e `swift test` (rode os testes fora de um terminal do Collie; o sandbox não aninha).

Release próprio (`.dmg` assinado e notarizado, precisa de conta Apple Developer): `scripts/release.sh`, configuração em
[docs/release.md](docs/release.md).

## Uso rápido

```sh
collie panel open browser --url http://localhost:3000
collie panel open device --serial <serial>
collie artifact new prototype minha-tela
collie memory search "<assunto>"
collie memory engine status      # motor de memória; `engine mode off|shadow|on` (padrão shadow)
collie work status
collie work run    # laço autônomo: um agente novo por tentativa, o check decide (docs/referencia.md)
```

⌘K abre a paleta de comandos; ⌘, abre as Preferências.

## Rebanhos em YAML

Um rebanho (time de terminais, painéis e guias) é um texto que dá para revisar e compartilhar:

```yaml
name: Feature checkout
paddock: true                          # cria um cercado novo
context: { file: docs/Context.md }     # todos os terminais
terminals:
  pastor: { agent: claude, shepherd: true }
  backend:
    agent: claude
    rules:                             # como agir
      - { file: .collie/rules/backend.md }
      - Responda ao Pastor com os arquivos alterados.
    context: |                         # no que trabalha
      Mexa apenas em services/payments.
    prompt: Leia o contrato da API e proponha o plano.
leashes: [[pastor, backend]]
```

`{file}` lê um `.md` ou `.txt` de dentro do projeto. Sem `prompt`, o terminal abre parado.

Os arquivos em `<projeto>/.collie/herds/*.{yaml,yml,json}` são os rebanhos **do repo**, lidos do projeto do cercado na
tela. Em **Rebanhos** dá para colar, abrir, criar no editor e exportar. No app, nada é criado antes de você conferir a
prévia inteira e clicar em "Aplicar". Um Pastor não aplica rebanhos do repo nem os que citam `{file}`, mas aplica um
rebanho salvo sem `{file}` **sem prévia humana**: só importe o que você deixaria um agente rodar.

## Mais

- Referência completa (sandbox, memória, painéis, backup): [docs/referencia.md](docs/referencia.md)
- API de plug-ins: [docs/plugins/api-v1.md](docs/plugins/api-v1.md), exemplo em `Examples/plugins/notas`

## Licença

MIT, veja [LICENSE](LICENSE). Componentes de terceiros: `Resources/NOTICE-*`.
