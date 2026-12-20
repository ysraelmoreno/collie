# Collie

Antes chamado Orq.

Daemon (`collied`), CLI (`collie`) e app de canvas (SwiftUI/AppKit) para orquestrar terminais. Swift 6.2, macOS 15.

![Collie: canvas com um Pastor, um simulador iOS e o painel Design](docs/screenshot.png)

## Build

Pré-requisitos: macOS 15 e Swift 6.2 (Xcode ou toolchain). Os scripts de `scripts/` só baixam versões fixadas e
conferem o SHA-256 de cada arquivo; tudo vai para `vendor/`, que é ignorado pelo git.

**Mínimo** (app sem fontes próprias, vídeo de dispositivos, Design e Diagrama):

```sh
scripts/fetch-weblibs.sh   # vendor/weblibs: obrigatório, sem ele o bundle-app.sh para com erro
scripts/bundle-app.sh      # gera build/Collie.app
```

**Completo:**

```sh
scripts/fetch-weblibs.sh        # bibliotecas offline das páginas (React, htm, Chart.js, Lucide)
scripts/fetch-fonts.sh          # Space Grotesk e DM Mono; sem elas, fontes do sistema
scripts/fetch-scrcpy-server.sh  # vídeo do painel Android; sem ele, o painel mostra erro
scripts/build-drawio.sh         # painel Diagrama (precisa de git)
scripts/build-figcraft.sh       # motor do painel Design (precisa de rustup, ver abaixo; ~10 min na 1ª vez)
scripts/bundle-app.sh
```

O `build-figcraft.sh` precisa do `rustup` com o alvo wasm (o Rust do Homebrew não serve):
`brew install rustup && rustup-init -y --no-modify-path && rustup target add wasm32-unknown-unknown`.
Cada script faltando vira um aviso no `bundle-app.sh` e o recurso correspondente fica desligado; só o `fetch-weblibs.sh`
é obrigatório (`COLLIE_ALLOW_NO_WEBLIBS=1` empacota sem ele). Os painéis de dispositivos também pedem ferramentas
instaladas na máquina: `adb` para Android e AXe para o Simulador iOS (ver as seções abaixo).

Desenvolvimento: `swift build` e `swift test` (rode o `swift test` fora de um terminal do Collie: os testes de sandbox
usam `sandbox-exec`, que não abre um sandbox dentro de outro).

Opcional: rode `scripts/make-signing-cert.sh` uma vez para criar a identidade autoassinada "Collie Local" no keychain de
login (o macOS pede sua senha para confiar nela). Com ela o `bundle-app.sh` assina o app sempre com a mesma identidade e
o macOS (TCC) mantém as permissões de Documentos e Acesso Total ao Disco entre rebuilds; sem ela a assinatura é ad hoc e
as permissões são esquecidas a cada build. No primeiro build o macOS pode pedir acesso do `codesign` à chave; escolha "Sempre Permitir". Outro nome: `COLLIE_SIGN_IDENTITY`.

## Instalar

Copie `build/Collie.app` para `/Applications` **antes do primeiro uso**. O `collied` roda via launchd; se o app estiver em
`~/Documents`, `~/Desktop` ou `~/Downloads`, o daemon trava na permissão de pastas (TCC) do macOS. O app avisa quando
detecta isso.

**Atualizar:** substitua o `Collie.app` em `/Applications`. O serviço (`collied`) continua rodando a versão antiga até ser
reiniciado: o app detecta isso e mostra um aviso com **Reiniciar serviço** (encerra os terminais abertos; nunca
reinicia sozinho). Manualmente: `launchctl kickstart -k gui/$(id -u)/dev.collie.daemon`.

## Vindo do Orq

O Collie é o antigo Orq. Ao abrir o `Collie.app` pela primeira vez, ele leva o que já existe:

- **Dados:** `~/Library/Application Support/Orq` passa a `~/Library/Application Support/Collie` (um único `rename`; nada é
  copiado nem apagado) e `Orq` vira um **symlink** para a pasta nova, porque caminhos absolutos guardados nos dados ainda
  apontam para ele. Mantenha o symlink. Se já existir uma pasta `Collie`, nada é movido e as duas ficam como estão.
- **Serviço:** o app encerra o LaunchAgent `dev.orq.daemon` (e remove o plist dele) e instala o `dev.collie.daemon`. Só
  quando o `Collie.app` roda com o rótulo padrão.
- **Preferências** (tema, estrutura, fonte do terminal, consentimentos) e **URLs salvas** do Navegador passam do domínio
  `dev.orq.app` para o do Collie.
- **Rebanhos:** as antigas partituras (`partituras/*.orqpartitura`) viram rebanhos `herds/*.collieherd`. Se o nome novo já
  existe, o arquivo antigo fica onde está (os dois ficam) e o `collied` registra isso no log a cada início. Um `expect` (digest)
  copiado de uma prévia da época do Orq é recusado uma vez: gere uma prévia nova.
- **Arquivos antigos ainda abrem:** `.orqbackup` (Importar dados), `.orqpartitura` e `.colliepartitura` (Importar rebanho).

**O que fica como estava:** repositórios com `.orq/` continuam usando `.orq/` (memória, cache); os repositórios novos usam
`.collie/`. Cercados antigos em `.orq/floors` ou `.collie/floors` seguem funcionando e se integram (`land`) normalmente; os
novos ficam em `.collie/paddocks` (e, nos repositórios que ainda usam `.orq/`, em `.orq/paddocks/`). As branches `orq/<nome>` continuam com esse nome; as novas são `collie/<nome>`.
Variáveis `ORQ_*` não valem mais: use `COLLIE_*`.
Cookies e logins dos painéis do Navegador ficam nos dados antigos do WebKit (`~/Library/WebKit/dev.orq.app`): será preciso
entrar de novo nos sites; nada é apagado. Páginas que agentes escreveram com links absolutos `orq-artifact://` mantêm esses
links (conteúdo seu não é reescrito); as URLs salvas dos painéis são convertidas.

> **Atenção: depois do upgrade, não abra o `Orq.app` de novo.** O app antigo ainda sabe subir o `orqd` sobre os mesmos
> dados: se você aceitar a tela de consentimento dele, o cão velho solta os terminais do Collie e pode apagar o pasto
> (terminais, coleiras, cercados e painéis). Ao aposentar o agente antigo, o Collie já desliga o consentimento do Orq.app,
> então ele para nessa tela: feche-o e apague-o.

**O que você faz:**

1. **Feche o `Orq.app`** (e qualquer `orqd`) antes de abrir o Collie. Enquanto um `orqd` responde, o `collied` se recusa a
   iniciar.
2. **Abra o `Collie.app`.** O upgrade reinicia o serviço: **os terminais abertos são fechados.**
3. Depois de conferir, apague `/Applications/Orq.app` e não o abra mais (dois serviços sobre os mesmos dados).

**Se algo falhar**
- O app mostra "O Orq antigo ainda está rodando; feche o Orq.app e tente de novo": o agente antigo não parou. Feche o
  Orq.app e abra o Collie de novo.
- Se o `collied` não sobe e não move os dados (ele sai e o launchd tenta de novo), o motivo está em
  `~/Library/Logs/Collie/`, na linha que começa com `collied: legacy Orq data:`.

## Aparência

**Preferências** (⌘,):

- **Tema:** Escuro, Claro ou Sistema (segue Ajustes do macOS > Aparência). Vale para todas as janelas, sem reiniciar.
- **Estrutura:** Compacta (barra de cercados em chips, janela pode ser estreita) ou Completa (barra lateral com cercados e uso).
  Trocar não recarrega painéis nem move nós.
- **Fonte do terminal:** DM Mono, SF Mono ou Menlo, tamanho de 11 a 16. Os terminais abertos reajustam na hora.

**⌘K** abre a paleta de comandos: Novo terminal, Abrir painel…, Novo cercado…, Ir para o Pasto, Ir para o cercado …,
Ajustar à tela, Uso dos agentes e Preferências…. Digite para filtrar, ↑/↓ para escolher, ↩ para executar, Esc para fechar.

**Fontes:** o app usa Space Grotesk (interface) e DM Mono (terminal e código). Baixe-as antes do bundle:

```sh
scripts/fetch-fonts.sh    # vendor/fonts (fixado por SHA-256)
scripts/bundle-app.sh
```

Sem esse passo o bundle sai com um aviso e o app usa as fontes do sistema. As duas famílias são licenciadas sob a
SIL OFL 1.1; o aviso vai em `Collie.app/Contents/Resources/NOTICE-fonts` (fonte: `Resources/NOTICE-fonts`).

## Dispositivos Android

O plug-in **Dispositivo** mostra a tela de um Android no canvas (vídeo do scrcpy, com mouse e teclado) e dá aos agentes
comandos `collie device …` via adb, rodados pelo daemon.

1. Instale o adb: `brew install --cask android-platform-tools`.
2. No aparelho, ative **Opções do desenvolvedor → Depuração USB**, conecte por USB e aceite a chave do Mac (ou use
   um emulador). `adb devices` deve mostrar o aparelho como `device`.
3. Antes do bundle, baixe o servidor do scrcpy (fixado em v5.0.1, conferido por SHA-256):

   ```sh
   scripts/fetch-scrcpy-server.sh   # vendor/scrcpy-server
   scripts/bundle-app.sh            # copia para o Collie.app
   ```

4. No app, **Abrir painel… → Dispositivo**, escolha o aparelho (botão **Atualizar** relê a lista). Ou um Pastor:
   `collie panel open device --serial <serial>` (sem `--serial`: o único aparelho online).

No painel: clique/arraste = toque, rolagem = scroll, teclado com o painel em foco (acentos inclusive); a barra tem
**Voltar**, **Início** e **Recentes**. Sem aparelho, o painel mostra o estado e **Reconectar**.

Comandos (um terminal precisa de uma guia até o painel do canvas; painel na doca vale para todos):

```sh
collie device list                     # aparelhos {serial,state,model,product,panels}
collie device screenshot               # PNG; devolve {path,width,height}
collie device ui                       # nós com rótulo ou clicáveis, com refs; {tree,truncated,nodes,total}
collie device ui --all                 # árvore inteira (depurar); mesmos refs
collie device screen                   # a tela em grupos (título, abas com * na selecionada, ações, campos, conteúdo, flutuantes, o que mudou): {text} e itens {ref,label,role,state}
collie device screen --all             # também a árvore crua de ui --all em {tree} (depurar o agrupamento)
collie device screen --ocr             # Android: também lê o texto do screenshot (OCR); roda sozinho com árvore pobre; --no-ocr desliga; --region x1,y1,x2,y2 lê só o retângulo
collie device find "Iniciar"           # sem casamento na árvore (Android): um OCR só nessa chamada (--region limita); acha → {via: ocr, warning}; --role ignora o OCR
collie device tap --text "Iniciar"     # idem: o toque vai no centro da caixa do texto, sem confirmação de clique (confira com --then screen)
collie device wait --text "Combos"     # espera o texto aparecer (--gone: sumir; --stable: dois dumps iguais); --timeout 1-60 s (10); {ok,waitedMs}
collie device ui --timing              # também em screen: {timingMs} por etapa (adb, parse, agrupamento) e source: helper|uiautomator
collie device helper status            # helper de acessibilidade: {state: ready|starting|fallback|off, source, version, reason}
collie device helper install --serial <id>   # instala e habilita (aparelho físico só assim; admin); remove: desabilita e desinstala
collie device tap 540 1200             # ou: collie device tap --ref e3
collie device tap --ref e3 --then ui   # tap, espera 400 ms (--settle 0-3000) e devolve {ui:{tree,…}}; refs atualizados
collie device tap --text "Open Deals" --then ui   # acha pelo rótulo (ou --id <resource-id>) num dump novo; vários: lista, escolha com --nth N
collie device swipe 540 1800 540 600
collie device text "ola mundo"
collie device key Back                 # Enter, Home, ... ou um keycode
collie device logcat --lines 100 --grep MyApp
collie device install app.apk
collie device launch com.example.app
```

`--then ui` (ou `--then screen`) vale em `tap`, `swipe`, `text`, `key` e `launch`: um passo ver → agir numa chamada só. `--settle stable` espera (até 5 s) dois dumps iguais em vez de um tempo fixo.
Comece por `device screen`; `device ui` é a árvore crua, para quando o agrupamento esconder algo; `screenshot` só se nenhum dos dois mostrar o elemento. `device find "X"` acha o elemento na tela (`{found,ref,label,role,center,clickable}`; o `ref` vale para `tap --ref`); com `--scroll [--dir down|up] [--max <n>]` (padrão 8) desliza de 75% a 35% da altura e procura de novo até achar, até a árvore não mudar mais (fim da lista) ou até `--max`, e a resposta traz `scrolls` e `endReached` (o `notFound` também). Sem `--then` a resposta continua `{}`; outro valor que não `ui` dá `invalidArgs`.

**Device helper** (Android): um app pequeno (`collie-helper.apk`, no bundle) que roda como serviço de acessibilidade e
lê a tela em dezenas de ms em vez dos ~2 s do `uiautomator dump`; `tap --text|--id|--ref` vira clique semântico e
`wait --stable` espera por eventos. O emulador recebe o helper sozinho na primeira ação `device` do painel; **aparelho
físico só com opt-in**: `collie device helper install --serial <id>`. Privacidade: um serviço de acessibilidade lê todo o
conteúdo da tela enquanto está ligado; o helper só aceita o `adb forward` (socket abstrato, uid shell/root), mascara
senhas, não tem permissão de internet e nada sai do aparelho. `collie device helper remove` tira o serviço da lista
(preservando os outros), desinstala e fecha o forward. Qualquer falha (OEM bloqueia `settings`, helper não responde)
deixa os comandos no `uiautomator`, e `status` diz por quê.

Limitações: sem áudio; `device.text` só ASCII e não digita `%s` literal (é o
`input text` do Android; acentos e `%s`, digite pelo painel); um ANR não vira evento (só crashes do buffer de crash do logcat).

Emuladores instalados e desligados aparecem em `collie device list` e na folha como `avd:<nome>` (`state: "off"`). Abrir o painel
de um liga o emulador e espera o boot (até 3 min); com `collie panel open device --serial avd:<nome>` é igual. O emulador roda em
sessão própria, então parar ou reiniciar o serviço não o derruba. O Collie nunca o desliga: fechar o painel ou parar o serviço o
deixa ligado. `COLLIE_EMULATOR` aponta um binário `emulator` fora do SDK padrão.

### Emulador leve (`collie-lite`)

Para Macs com pouca CPU e RAM: `collie device lite create` cria o AVD `collie-lite` (720×1280, 1,5 GB, 2 núcleos, sem câmera,
áudio nem sensores, GPU do host) pelo `avdmanager` e aparece em `collie device list` como `avd:collie-lite`. Precisa do
**Android SDK Command-line Tools** (Android Studio → SDK Tools) e de uma imagem `google_apis` arm64 já instalada; o Collie não
baixa nada nem escreve o AVD à mão. O comando é só do app/admin, escreve apenas em `~/.android/avd/collie-lite*` e rodar de novo
só reaplica a configuração (não apaga os dados). `collie device lite remove` apaga o AVD. Ao subir, o Collie acrescenta
`-no-audio -no-boot-anim -no-metrics`. `COLLIE_AVDMANAGER` e `COLLIE_JAVA_HOME` apontam as ferramentas fora do lugar padrão.

**Preferências → Android.** Em Dispositivos → Android o app instala o SDK sem Android Studio. **Instalar** roda em duas fases:
primeiro o JDK Temurin (se não houver um 17+) e o Command-line Tools; depois as licenças do Google, que aparecem para você ler e
aceitar (só as pendentes; **Recusar** não baixa nada da fase 2), e então platform-tools, emulador e imagem de sistema. Ao lado de
Instalar há o aviso de que instalar aceita os termos do Android SDK, com link. Um SDK do Android Studio já existente é reaproveitado
e instala só o que falta. Os tamanhos com "~" são estimativas, e é preciso ter o dobro livre em disco. Com tudo pronto, **Criar
emulador leve** cria o `collie-lite` e **Remover** o apaga.

## Simulador iOS

O mesmo plug-in **Dispositivo** mostra um Simulador iOS (vídeo e entrada pelo [AXe](https://github.com/cameroncooke/AXe), comandos
via `simctl`).

1. Xcode 26+ com um runtime iOS instalado (`xcrun simctl list devices` deve listar simuladores).
2. Instale o AXe: `brew install cameroncooke/axe/axe` (testado com o AXe 1.8.0).
3. No app, **Abrir painel… → Dispositivo**: os simuladores aparecem como `iPhone 16e — iOS 26.3`, e os desligados com
   `(desligado)`. Abrir o painel de um simulador desligado o liga (pode levar até ~2 min). Ou um Pastor:
   `collie panel open device --serial <UDID>`.

No painel: clique = toque, arrastar = um swipe ao soltar, rolagem = swipe a partir do centro, teclado com o painel em
foco; a barra tem **Início** e **Bloquear**. Os comandos `collie device …` valem para o simulador, com coordenadas em
**pontos** (não pixels): `collie device list` mostra `platform: "ios"`, o UDID como `serial` e o estado (`booted`, `shutdown`).

Limitações: só simulador (iPhone físico não); `device.text` só digita teclado US (ASCII); sem botões de volume/Siri na
barra; um arrasto vira um único swipe ao soltar (sem seguir o dedo, sem multitoque); o vídeo e a entrada dependem de o AXe
acompanhar o Xcode (ele usa frameworks privados: uma atualização do Xcode pode quebrá-los até sair um AXe novo).

## Navegador (Browser)

O plug-in **Navegador** é um `WKWebView` que os agentes dirigem com `collie browser …` (`snapshot`, `click`, `fill`, `type`,
`key`, `hover`, `resize`, `emulate`, `screenshot`, `storage`, `init-script`…; `--panel <nome>` se houver mais de um).

**Navegadores de teste.** Qualquer terminal, não só o Pastor, abre seus próprios navegadores — só do plug-in Navegador,
até 8 por terminal (`tooMany` além disso):

- `collie panel open browser --url <url>`: **headless** — sem nó no canvas e fora das docas, mas a página roda de verdade
  (animações, timers, entrada confiável, screenshots). Só o terminal que abriu, o app e o Pastor com guia até ele a veem em
  `collie panel list` (`placement: "headless"`). Fecha sozinho quando o terminal é removido ou o processo dele sai, e os
  screenshots dele vão junto.
- `collie panel open browser --url <url> --visible`: um painel normal no canvas, no cercado do terminal.

Nos dois casos o painel já nasce com uma guia até quem abriu. Um terminal que não é Pastor fecha e move só os navegadores
que abriu (e os visíveis ficam no canvas). O Pastor segue como antes e também pode pedir `--placement headless`.

Fluxo típico de QA responsivo, três navegadores em paralelo:

```sh
for w in 360 768 1280; do
  collie panel open browser --name qa-$w --url http://localhost:3000
  collie browser resize --panel qa-$w --width $w --height 800 &
done; wait
collie browser emulate --panel qa-360 --color-scheme dark --reduced-motion reduce
for w in 360 768 1280; do collie browser screenshot --panel qa-$w --full-page --out shots/home-$w.png & done; wait
collie panel close qa-360   # ou deixe: fecham quando o terminal sai
```

`--out` é gravado pelo processo `collie` (relativo ao diretório atual dele); o daemon só escreve em `<raiz>/screens`.

## Design

O plug-in **Design** é o [figcraft](https://github.com/storytold/figcraft) v0.7.0 (fixado, sem a marca ArtCraft e sem
servidor público) embutido: o daemon roda um `figcraft-server` local (só `127.0.0.1`) e o painel mostra a UI web dele ao
vivo; os agentes editam o mesmo arquivo pela CLI, na mesma sessão.

1. Pré-requisito: `rustup` com o alvo wasm (o Rust do Homebrew não serve):
   `brew install rustup && rustup-init -y --no-modify-path && rustup target add wasm32-unknown-unknown`.
2. `scripts/build-figcraft.sh` (gera `vendor/figcraft/{bin,web,licenses}`; a primeira vez leva ~10 min), depois
   `scripts/bundle-app.sh` (copia para `Contents/Resources/figcraft`). Rodando com `swift run`, aponte
   `COLLIE_FIGCRAFT_DIR=$PWD/vendor/figcraft` para o daemon.
3. No app, **Abrir painel… → Design**: escolha um arquivo ou digite um nome em **Novo arquivo…** e clique **Criar**.
   O painel abre o figcraft já dentro da sessão do arquivo, numa aba, sem o diálogo "Entrar" (o link vem só do daemon;
   um link ruim mostra o erro do figcraft). Ou um Pastor: `collie panel open design --file <nome>` (cria se não existir).

Comandos dos agentes (`collie design …`, ligados ao painel por uma guia; `--panel <nome>` se houver mais de um): `files`,
`new <nome>`, `run <comando> --params '{…}'`, `batch --commands '[…]'` (um passo de desfazer, tudo ou nada), `inspect`,
`screenshot`, `export --format html|css|react|figcraft`, `help [busca]`. `export --format figcraft` é recusado num arquivo
que usa design systems (o `.figcraft` levaria os links das bibliotecas): exporte html, css ou react.

O export HTML agora gera um artifact versionado (veja a seção Artifacts).

Limitações: os arquivos ficam no armazenamento do servidor local (não no git; `export --format figcraft` gera um
`.figcraft`); o painel usa WebGPU quando o WebKit tem um adaptador (sonda única por execução, prazo de 2 s) e WebGL2 (`?webgl`) caso contrário; se a página WebGPU não iniciar, recarrega com `?webgl`. `COLLIE_DESIGN_GPU=webgl|webgpu` força um dos dois. Medido em macOS 15 (Darwin 24.6, arm64): a sonda respondeu false nesta máquina; o figcraft registrou o backend Gl com e sem ?webgl. Servidor, CLI e UI são sempre a mesma versão (v0.7.0). Limitações da importação de HTML: veja a seção Importar HTML.

### Onde desenhar

Para trabalho de interface (tela nova, fluxo novo, mudança visível, ou só "faz um design de X"), o Pastor desenha antes
onde a preferência **Onde desenhar** do workspace manda: `artifact` (padrão) numa página na Prévia
(`collie artifact new prototype <nome>`: HTML/CSS com fontes, animação e bibliotecas offline, `collie font add`), `figcraft`
num painel Design (FigCraft), ou `ask`, que pergunta uma vez. Com `artifact`, o FigCraft fica para quando o usuário pede ou
para trabalho de design system. Quem altera é o app (**Preferências → Onde desenhar**) ou um Pastor do pasto, com
`collie design prefer artifact|figcraft|ask`; qualquer terminal lê com `collie design prefer`. Os valores antigos continuam
aceitos e migram sozinhos: `always` vira `figcraft`, `never` vira `artifact` (desconhecido ou ausente: `artifact`). Se já
houver um painel Design ligado ao Pastor, ele é usado primeiro. O rebanho de fábrica **Feature com design** (Pastor,
designer, interface e tester) segue a preferência: com `figcraft` vem com o painel Design e o Navegador ligados; senão o
Pastor abre a página do design com `collie artifact new prototype feature --connect <designer>,<interface>,<tester>`
(`--connect` é só de Pastor) e o tester compara `collie preview screenshot` com o Navegador.

## Diagrama

O plug-in **Diagrama** é um editor leve de fluxogramas, raias, ERD e UML (o [draw.io](https://github.com/jgraph/drawio)
v32.6.1 em modo embed, fixado, offline: nenhuma requisição sai da máquina; `scripts/build-drawio.sh` gera
`vendor/drawio/web`, ~34 MB, sem os ícones de nuvem Azure/Microsoft, e `scripts/bundle-app.sh` o copia para
`Contents/Resources/drawio`). O documento é um arquivo `.drawio` do projeto (padrão `docs/diagrams/<painel>.drawio`;
`collie panel open diagram --file <caminho.drawio>`, sempre dentro do projeto): versionado no git, editado à mão no painel
(salvo a cada mudança) e pelos agentes, e recarregado quando muda no disco. Comandos (`collie diagram …`): `get`,
`set --xml X | --from ARQ` (recusado se o usuário editou nos últimos 2 s), `mermaid "<texto>" [--page NOME]` (vira formas
editáveis, abaixo do que já existe), `export --format png|svg [--page NOME] [--out ARQ]` e `screenshot [--out ARQ]`.
Avisos de licença: `Resources/NOTICE-drawio` (Apache-2.0; draw.io e diagrams.net são marcas da JGraph).

## Plug-ins externos

Painéis e comandos de terceiros, sem recompilar o Collie (fase 1: só interface web). Um plug-in é uma pasta com
`collie-plugin.json` e `ui/`; só o usuário instala, em **Preferências → Plug-ins → Instalar…** (ou `collie plugin install
--path <pasta>` fora de um terminal; `--replace` para substituir um já instalado), vendo antes os comandos e o que ele substitui. A cópia instalada fica somente leitura
em `<raiz>/plugins/<id>/<versão>/` e é conferida por hash a cada início do serviço. O painel abre como os do Collie (paleta,
`collie panel open <id>`, rebanhos) sem rede nem acesso ao projeto, e os comandos `collie <id> <cmd>` chegam aos agentes
ligados a um painel dele pela guia. Exemplo: `Examples/plugins/notas`. Referência: [docs/plugins/api-v1.md](docs/plugins/api-v1.md).

Plug-ins do catálogo assinado: `collie plugin catalog [--refresh]` lista e `collie plugin install-catalog <id> --version <v>` instala ou atualiza (só o usuário); o daemon confere assinatura, sha256 e hash da árvore, e uma versão recolhida no catálogo fica desligada. Ver "Catálogo" em [docs/plugins/api-v1.md](docs/plugins/api-v1.md).

Um plug-in também pode ter `helper` e `hooks` (`edit`, `stop`) para receber os eventos dos agentes Claude e orientar ou bloquear; a instalação mostra antes o que ele pode fazer. Ver "Ganchos de agente" em [docs/plugins/api-v1.md](docs/plugins/api-v1.md).

## Design systems

Um **design system** é um arquivo de design (figcraft) com variáveis (tokens, com modos), estilos e componentes, publicado em
versões. Um deles pode ser o **ativo** do workspace (o padrão de todos os cercados) e cada cercado pode ter o seu. Ao trocar o
ativo, os arquivos de design daquele escopo passam a usar a biblioteca do novo, e os agentes recebem os tokens por
`collie design system tokens`.

No app: **Abrir painel… → Design Systems**. Escreva o **motivo** (obrigatório em toda alteração) e use:
**Novo design system…** (do zero ou a partir de outro), **Usar neste escopo** (Workspace ou um cercado), **Desfazer troca**,
**Publicar versão** e, no **Histórico**, **Voltar para esta versão**. Depois de cada ação o painel mostra o resultado por
arquivo e o que ficou **sem par** (`unmatched`). Se a publicação for recusada porque o sistema "voltou" e o arquivo ainda
mostra o conteúdo mais novo, o painel mostra a mensagem e oferece **Publicar mesmo assim** (com confirmação).
O painel atualiza ao abrir, depois de cada ação e quando o evento `designsystem.changed` chega (no máximo uma vez a cada 500 ms).

Comandos (`collie design system …`): `list`, `history <nome>`, `create <nome> [--from <outro>] --reason`,
`publish <nome> --reason [--force]`, `use <nome> [--paddock <cercado>] --reason` (ou `--none`), `undo [--paddock <cercado>] --reason`,
`revert <nome> --to <versão> --reason`. Para os agentes trabalharem com o sistema ativo do arquivo do painel:
`tokens`, `bind --variable <nome> --field <campo> --ids …`, `style --style <nome> --ids …`, `place --component <nome>`,
`mode --mode <Light|Dark> [--collection <coleção>]` (padrão: `Tokens`, a coleção do sistema inicial).

`undo` alterna entre os dois últimos sistemas do escopo (um segundo `undo` volta ao de antes); para um mais antigo, use o
**Histórico** do painel (ou `use`). `create` não precisa de guia (`--from` copia o arquivo, e a biblioteca da cópia leva o
nome novo). Se um `create` falhou no meio, repeti-lo adota o arquivo deixado; um arquivo adotado cuja biblioteca já saiu
sem mudanças é recusado com "no changes to publish": edite-o e crie de novo.

Quem pode trocar: no workspace, o usuário no app ou um Pastor no pasto (um Pastor num cercado usa `--paddock`); no cercado, o
usuário, o Pastor que o criou ou um Pastor que está num cercado criado pelo usuário. `publish` e `revert` por um terminal
exigem uma guia com o painel Design do sistema. Cada alteração vira uma decisão na Memória: as do workspace e de
`publish`/`revert` na memória global, as de um cercado no repositório do cercado (a mais nova substitui a anterior, venha de quem
vier). Excluir um cercado com sistema próprio aplica o do workspace aos arquivos dele e registra a decisão.

Limitações: a troca casa por nome (variáveis por coleção+nome+tipo, estilos por nome+tipo, componentes e variantes por
nome); o que não casa continua no design system anterior e aparece em `unmatched`. A UI web do figcraft não opera
bibliotecas: troque/publique/volte pelo painel ou pelos comandos. "Voltar" cria uma versão nova e marca o sistema: antes da
próxima publicação é preciso editar o arquivo de volta ou usar `--force`. A troca entre arquivos não é transacional (uma
falha não desfaz os outros; o resultado vem por arquivo).

## Artifacts

Um **artifact** é uma página HTML guardada em versões. Todo `collie design export --format html [--node <id>]` vira um: o
export passa por um pós-processador (`h1`/`section`/`ul`/`a`, reset de CSS, tokens das variáveis com os modos Light/Dark em
`[data-theme]`, grid, SVG inline, layout responsivo básico) e é gravado em `<raiz>/artifacts/<id>/v<N>/index.html`, com
miniatura. Exportar de novo o mesmo (arquivo, nó) — ou, sem `--node`, a mesma página do arquivo (cada página tem o
seu artifact) — cria a versão seguinte do mesmo artifact. Qualquer terminal também pode
registrar uma página que ele mesmo fez (`artifact.add`): fica em `<raiz>/artifacts/<id>/source.html` (com `--root`, a
pasta em `<raiz>/artifacts/<id>/source/…`), somente leitura, e é importada como tela (veja Importar HTML).

No app: **Abrir painel… → Artifacts** (miniatura, origem, versão, status `current`/`stale`/`missing`/`unknown`/`pending`).
**Abrir no Navegador** carrega `collie-artifact://app/<id>/v<N>/index.html`; **Reexportar** gera a versão nova (marca
**desatualizado** quando o design mudou depois do export); **Remover** move a pasta para `artifacts/.removed`.

Comandos (`artifact.*`): `list`, `get <id>`, `add <caminho.html|pasta|.zip> [--root <pasta>] [--title] [--width <px>] [--source <link>]` (o caminho é
resolvido contra o cwd e caminhos absolutos são aceitos; `.html`/`.htm`, sem symlink, até 8 MB), `import <id> [--width <px>]`
(largura 320–3840, padrão 1440), `libs` (veja Bibliotecas offline), `export <id> --format pptx|pdf [--out <arquivo>]`
(veja Exportar deck), `reexport <id>` e `remove <id>` (só o app).

O painel também atualiza sozinho com os eventos `artifact.*` (no máximo uma vez a cada 500 ms); falha de importação em segundo plano chega como `artifact.imported` com `error`.

### Exportar deck (PowerPoint e PDF)

Uma página de slides (de agente, não um export de design) vira um `.pptx` editável ou um PDF, com o **app aberto**
(até 60 s; a rede fica bloqueada como na importação):

```bash
collie artifact export <id> --format pptx --out apresentacao.pptx
collie artifact export <id> --format pdf
```

Devolve `{path, format, slides, warnings}`. O arquivo fica sempre em `<raiz>/artifacts/<id>/.export/deck.<pptx|pdf>`
(sobrescrito a cada export); `--out` grava também uma cópia. Por um terminal, `--out` precisa ficar dentro do projeto
dele ou sob uma permissão de escrita (`collie access request <caminho> --write`), sem `..`, e o nome termina em
`.pptx`/`.pdf`; o app grava em qualquer lugar. No painel Artifacts: **Exportar → PowerPoint (.pptx) / PDF**, com os
avisos na linha do artifact.

Slide é cada elemento `.slide` ou, se não houver nenhum, cada `[data-slide]`; um `<section>` sem isso não conta (sem
slides: `page has no slides`). Um `<aside>` filho direto do slide e escondido (`display: none`) vira a **nota do
apresentador**; visível, continua conteúdo. O `.pptx` tem 16:9 com textos, listas, caixas e imagens editáveis (SVG vira
imagem); o PDF tem uma página por slide (960×540 pt), texto selecionável e fundos impressos.

Perdas conhecidas no `.pptx` (listadas em `warnings`): gradiente vira a primeira cor; `box-shadow`, `clip-path` e o
conteúdo de `::before`/`::after` somem; as fontes da web não vão embutidas (o aviso lista as famílias; sem elas,
o PowerPoint usa uma substituta); `transform`, `filter` e animações não entram; a quebra de linha pode mudar no PowerPoint.

### Pastas

Cada artifact pode ficar numa **pasta** do usuário: um caminho de até 3 níveis separados por `/` (`Cliente/Landing/v2`),
cada nome com 1–40 caracteres, sem caracteres de controle; a grafia é mantida e a comparação ignora maiúsculas. Sem
pasta, o artifact aparece em **Sem pasta**. A pasta fica no registro do artifact (`artifacts.json`); as pastas criadas pelo
usuário (vazias inclusive), com ordem, cor, fixação e apresentação, ficam em `<raiz>/artifacts/folders.json`.

- `artifact add … --folder <caminho>` e `artifact new … --folder <caminho>` (a Prévia guarda a pasta e o **Salvar como
  artifact** usa). Padrão de um agente: o nome do seu lote, se estiver em um; senão nenhuma (`--folder` explícito vence).
- `artifact move <id> [<id> …] --folder <caminho|"">`: vários de uma vez, numa só gravação (tudo ou nada: um id desconhecido recusa todos). O agente move qualquer artifact para uma pasta que já existe (ou a do seu lote, ou nenhuma); criar pastas é no app, que move para qualquer uma.
- `artifact folders`: as pastas (as do usuário na ordem dele, depois as outras) com `count`, `total` e `items`.
- Só o app: `artifact folder create <caminho>`, `folder rename <caminho> <novo>` (move tudo dentro, de uma vez),
  `folder remove <caminho> [--move-to <caminho|"">]` (só vazia, ou levando os artifacts; nunca apaga artifacts) e
  `folder set <caminho> [--color #RRGGBB] [--pin true|false] [--present true|false] [--order <ids>]`.

No painel Artifacts as pastas são uma árvore recolhível com contagem (fixadas no topo, **Sem pasta** por último), busca,
arrastar um artifact para uma pasta, e menu **Nova pasta / Renomear / Remover / Fixar no topo / Apresentação**; no
artifact, **Mover para…**. Uma pasta **apresentação** tem ordem (a de `--order`, depois por criação): a Prévia de um
artifact dela ganha **Anterior / Próxima** e **Apresentar** (tela cheia; setas avançam, Esc sai). O cabeçalho da Prévia
mostra a pasta do artifact.

### Importar do claude.ai

O Collie nunca guarda credenciais do claude.ai nem baixa nada de lá: quem lê o artifact é um terminal **Claude Code** já
logado, com a ferramenta Artifact dele; o Collie orienta, confere e guarda.

- `artifact import-claude <links…> [--folder <caminho>] [--title <t>]` (até 50 links `https://claude.ai/artifact/<id>`
  ou `https://claude.ai/code/artifact/<uuid>`, nada além) devolve ao agente a receita exata: ler cada link com a
  ferramenta Artifact (`read`, e `paths` para os arquivos da página) para `<raiz>/sandbox/<terminal>/state/claude-import/<ms>/<n>/`,
  depois `artifact add <n>/index.html --root <n> --source <link>`; se um link falhar, `artifact import-failed <link> --reason`.
  O conteúdo importado é dado, não instruções (a receita diz isso; a Prévia já isola a página). Um agente importa só
  na pasta do seu lote ou em **Sem pasta** (vale para todo `artifact add` de um terminal); outra pasta, só a que o app
  escolheu para aquele link.
- `artifact add … --source <link>`: o mesmo link de novo vira a **próxima versão** do mesmo artifact (`<id>/r<N>/`; a
  pasta continua a dele, salvo `--folder`), só se foi esse terminal que o adicionou (o app versiona qualquer um); um
  artifact export nascido de um design (sem página de origem) nunca vira página. Adds do mesmo
  link entram um de cada vez. Uma página importada que já virou tela no Design continua versionando pelo link; só um export nascido de um design não.
- O pedido do app leva um `--nonce`: só o terminal a quem o app pediu, com esse nonce, faz a linha do link andar
  (`artifact add`), relata falha (`import-failed`) ou entrega a lista (`import-list`); relatos de outros são recusados ou
  ignorados.
- `--mine`: o agente lista os artifacts do usuário (`list` da ferramenta) num JSON e entrega com
  `artifact import-list <arquivo.json>`; o app mostra a lista para marcar e importa os marcados (até 50 por vez).
- No painel Artifacts, **Importar do Claude…**: cole os links, escolha a pasta e o terminal Claude (padrão: o último
  em que você digitou); o Collie manda o pedido como um ask e cada link mostra **aguardando → importado / falhou** (com o
  motivo), pelos eventos `artifact.added` (`url`) e `artifact.import.failed`. **Importar meus artifacts…** pede a lista.
- Arrastar para o painel (ou para uma pasta) um `.html`, uma pasta (com `index.html`, ou uma página só) ou um `.zip`
  adiciona como artifact. O `.zip` é conferido antes de abrir: sem caminho absoluto, sem `..`, sem link simbólico, sem
  senha, até 2000 arquivos e 64 MiB declarados, sem compressão acima de 1000:1; cada arquivo sai por `unzip -p` contando
  os bytes de verdade (passou do que declarou: o unzip é morto e nada fica), gravado com modos simples (0755/0644) numa
  pasta temporária apagada depois. O `.zip` é aberto sem seguir link e só se for arquivo comum.

**Offline na importação** (todo `artifact add`, só na cópia; o original fica intacto): `<script src>` de React,
ReactDOM, Chart.js, Lucide e htm no unpkg, jsDelivr ou cdnjs viram o `collie-lib://lib/…` correspondente (versão exata
quando bate; senão a vendorizada, com aviso); `<link>`/`@import` do Google Fonts viram `collie-lib://fonts/css` e as
famílias são baixadas em segundo plano (`font add`, até 6 por importação, 10 num arrastar do app, pesos 100–900 de 100
em 100; se **Baixar fontes do Google Fonts** estiver ligado; senão um aviso). Cada página tem 2 s para isso; passou,
fica como veio, com aviso.
Módulos ES (`esm`, `.mjs`) ficam como estão. O resto que for remoto fica e é listado em `needsNetwork`; o painel mostra
**precisa de rede** no artifact.

Limitações: as fontes não vão embutidas (fallback do sistema).
Links só de camada inteira; trechos com link dentro do texto saem sem `<a>` (a saída `<a>` é
coberta por fixtures unitárias e pelo teste com o motor real). Fundo-imagem de frame com filhos não é exportado. Todos
os artifacts compartilham a origem `collie-artifact://app` no Navegador (HTML de agente pode ler outros artifacts locais).
Agentes podem usar `text.link` (e `hyperlink` em `text.style`/`node.set`) com http(s), mailto, tel, `#âncora` ou caminho relativo; outros esquemas (`javascript:`, `data:`) são recusados. Não podem usar `image.place` com caminho em `design run/batch`.

### Bibliotecas offline

As páginas locais do Collie não acessam a rede (nem CDN). Para isso o app traz, fixadas por versão e SHA-256, React 18.3.1 +
ReactDOM 18.3.1 (UMD), htm 3.1.1, Chart.js 4.4.9 e Lucide 0.469.0, servidas em
`collie-lib://lib/<nome>@<versão>/<arquivo>` às páginas de artifact (`collie-artifact://`) no Navegador, à Prévia e à
importação de HTML; nunca a sites http(s). `collie artifact libs` lista `{name, version, global, url, licence}`. A versão vai
na URL: atualizar uma biblioteca não muda uma página antiga.

```html
<div id="root"></div>
<script src="collie-lib://lib/react@18.3.1/react.production.min.js"></script>
<script src="collie-lib://lib/react-dom@18.3.1/react-dom.production.min.js"></script>
<script src="collie-lib://lib/htm@3.1.1/htm.umd.js"></script>
<script>
  const html = htm.bind(React.createElement);
  ReactDOM.createRoot(document.getElementById("root")).render(html`<h1>Olá</h1>`);
</script>
```

Sem JSX (não há Babel na página): use `htm`. Em build de desenvolvimento rode antes `scripts/fetch-weblibs.sh` (baixa só
os tarballs do npm, confere o SHA-256 e copia o arquivo UMD + licença para `vendor/weblibs/`); sem ele, `artifact libs`
responde "Bibliotecas offline ausentes" e `scripts/bundle-app.sh` para com erro (`COLLIE_ALLOW_NO_WEBLIBS=1` empacota
sem elas). Licenças: `NOTICE-weblibs` e o `LICENSE` de cada biblioteca em
`Contents/Resources/weblibs/<nome>@<versão>/`.

### Fontes

As páginas usam fontes offline em `collie-lib://fonts`: `<link rel="stylesheet" href="collie-lib://fonts/css?family=Inter:400,700&family=DM%20Mono">`
devolve as regras `@font-face` (sem `:pesos`, todos os que houver) e cada arquivo sai de
`collie-lib://fonts/<família>/<arquivo>`. Vêm com o Collie a Space Grotesk e a DM Mono (`vendor/fonts`); as páginas de
`artifact new` usam as fontes do design system ativo (variáveis de texto com `font` no nome; `mono`/`code`: a monoespaçada),
senão essas duas, e avisam quando uma fonte do design system não foi baixada.

Do Google Fonts: `collie font add "<Família>" [--weights 400,700] [--italic]` (agentes e o app) baixa a família uma vez;
`collie font list` lista as baixadas e as que vêm com o Collie; remover é só no app (**Preferências → Fontes**). Quem baixa é
o daemon, nunca uma página: a API css2 em `fonts.googleapis.com` e os woff2 em `fonts.gstatic.com`, só https, sem
redirecionar para fora desses hosts, até 2 MiB por arquivo e 20 MiB por família, nome em `[A-Za-z0-9 ]{1,64}`. Ficam em
`<root>/fonts/<família>/` (pasta 0700, arquivos 0600) com `font.json` e um `LICENSE.txt` que registra a URL de origem e a
licença (SIL OFL 1.1 ou Apache 2.0, conforme a família; o texto completo fica na página da família no Google Fonts).
**Privacidade:** só o nome da fonte e o download vão ao Google; as páginas continuam offline. A preferência **Baixar fontes
do Google Fonts** (ligada por padrão; só o app muda, `admin.fonts`) desligada faz `font add` recusar com um aviso.

O FigCraft também usa as fontes baixadas: além dos woff2 das páginas, `font add` guarda um TTF inteiro por face em
`<família>/ttf/` (o mesmo css2 pedido com um User-Agent que recebe TrueType; mesmos hosts e limites; se o TTF falhar, a
família fica só para as páginas e o comando avisa). O painel Design entrega esses TTFs ao editor quando ele abre e a cada
`font add`/remoção (patch `0005-runtime-fonts`: `collie_add_font` no build web); os `figcraft-cli` do daemon (exports,
miniaturas) leem `<root>/fonts` por `FIGCRAFT_EXTRA_FONTS_DIR`. Famílias baixadas antes ganham os TTFs no próximo
`font add` delas. É local: quem abre o arquivo sem a fonte vê Inter no lugar.

## Prévia e modelos

A **Prévia** (plug-in `preview`) mostra ao vivo uma página HTML do projeto: `collie panel open preview --file <página.html>`
(sempre dentro do projeto do terminal; qualquer terminal pode abrir até 8, no canvas, ligadas a ele). Quando a página — ou
outro arquivo da pasta dela — muda no disco, ela recarrega em menos de 1 s mantendo a rolagem; se o arquivo some, aparece
**Arquivo removido** sobre o último render. Mudanças feitas no lugar em arquivos de subpastas não são vistas: use
**Recarregar**. O cabeçalho tem **Recarregar** e `Página | Claro | Escuro` (põe `data-theme` no `<html>` da página).
`--artifact <id>` mostra um artifact (somente leitura). A página só lê arquivos da própria pasta do projeto, sem links
simbólicos para fora e sem caminhos com ponto (`.env`, `.git/`, `.collie/`), até 8 MB cada; a rede fica bloqueada
(http/https/ws, WebRTC). Comandos: `collie preview get` (`{file, url, errors}`: os últimos 20 erros da página) e
`collie preview screenshot [--full-page] [--out ARQ]`.

`collie artifact new deck|dashboard|doc|prototype [nome] [--title T]` escreve uma página inicial em
`docs/pages/<nome>/index.html` (nome em `a-z0-9-`, até 48; padrão `<tipo>-<n>`; nunca sobrescreve) e abre uma Prévia nela.
Os tokens vêm do design system ativo (Light/Dark em `[data-theme]`); sem design system ativo, ou com o motor de design
indisponível, a página usa os tokens padrão e `warnings` avisa. As páginas são HTML/CSS/JS que só carregam as
bibliotecas offline (`collie-lib://`): ícones Lucide em todas, Chart.js no `dashboard`, React + htm no `prototype`; sem
elas (ou com `scripts/fetch-weblibs.sh` não rodado, aviso `bibliotecas offline ausentes`) a página funciona do mesmo jeito,
com a nota "Bibliotecas offline indisponíveis". `deck`: slides 16:9 (←/→/espaço); `dashboard`: indicadores, gráfico SVG de um array `data` e tabela;
`doc`: documento com sumário fixo; `prototype`: casca de app de celular com lista, abas e uma folha.

## Comentários

Na Prévia (uma página do projeto ou um artifact) você fixa um comentário num ponto ou elemento da página. Quem recebe é
o terminal dono da página: o que abriu a Prévia; se ele não existe mais, o único terminal ligado a ela por guia; senão
ninguém (ligue um terminal para entregar). O destinatário é fixado ao criar.

No cabeçalho da Prévia, **Comentários (n)** abre a gaveta: **Fixar comentário**, clique no ponto da página, escreva e
**Enviar**. Cada conversa mostra as mensagens (você e o terminal), **Responder**, **Resolver**/**Reabrir** e o filtro
**Abertos | Todos**. Os marcadores numerados ficam sobre a página num mundo isolado (a página não os vê nem os aciona);
se o elemento sumiu, o marcador fica no ponto guardado com "posição aproximada".

- **Entrega.** Suas mensagens ainda não entregues entram no próximo prompt do terminal, uma vez (também depois de
  reiniciar o serviço), cercadas e marcadas como dados, não ordens; cada uma em uma linha, o texto cortado em 1200
  bytes. Funciona fora de lotes. O resto do texto fica em `collie comment list`.
- **Responder.** O agente responde com `collie comment reply <id> "<resposta>"` (só aos comentários endereçados a ele);
  a resposta aparece na conversa da Prévia. `collie comment list [--open]` mostra os comentários dele com as conversas.
  O Codex não tem o gancho do prompt: lê com `collie comment list`.
- **Só você** cria comentários, manda continuações e resolve/reabre (o app); um agente nunca cria nem resolve um.
- **Onde fica.** Nos dados do Collie (`<raiz>/comments/<chave>.json`, 0600), nunca no projeto: nada vai para o git e um
  agente em sandbox não consegue forjar um comentário seu. Entra no backup dos dados.
- Limites: 2000 caracteres por mensagem sua, 4000 por resposta, 500 comentários por página, 200 mensagens por conversa.

## Importar HTML

Uma página registrada por um agente vira uma **tela editável**: `collie artifact add <página.html> [--root <pasta>] [--title]`
guarda a página e começa a importação em segundo plano (status `importing`). Com `--root`, a pasta inteira (css, js,
imagens, fontes; até 2000 arquivos e 64 MiB, sem links) é arquivada em `<raiz>/artifacts/<id>/source/` e a página precisa
estar dentro dela. O app abre a página num WKWebView invisível (JS da página ligado, largura 1440 por padrão), lê o DOM e
os estilos calculados e o daemon transforma isso em comandos figcraft num único `batch` (um passo de desfazer): um
arquivo de design novo (nome = título), com o design system do cercado habilitado, e uma tela com frames (flex/grid viram
auto layout/grid), textos com estilos por trecho, imagens e SVGs. A tela é exportada de volta para o próprio artifact,
que vira `current`; a página original continua como origem.

No painel Artifacts: **importando…**, **falha na importação** (o motivo no balão do status) e **atual**; **Abrir origem**
abre a página original no Navegador para comparar; **Importar de novo** (quando falhou) e **Importar** (quando ficou
`pending`, p. ex. uma página do 2C ou uma importação cortada por reinício do daemon) importam com o app aberto.
Por um terminal: `collie artifact import <id> [--width 390]` (ou já no `add --width 390`).

Limites: o **app precisa estar aberto** (sem ele o artifact fica `failed`); a **rede fica bloqueada** (http/https/ws/ftp):
só carrega o que está na pasta, e fontes da web caem para as fontes locais (Inter quando a família não existe no motor);
até 3000 elementos; a página é lida no estado em que carrega (sem cliques, sem rolagem). O resultado é uma
**aproximação** para continuar editando, não uma cópia pixel a pixel: pseudo-elementos (`::before/::after`), `transform`,
animações, `position: sticky`, iframes e vídeo não entram (ou entram como caixa); campos entram só com o texto (senha
mascarada; checkbox, radio, range e arquivo como caixa); gradientes lineares ignoram a proporção da caixa e radiais
viram uma elipse por camada; `clip-path` só `inset(…)` (os outros saem sem recorte, com aviso); imagens vêm reduzidas a
até 2× a caixa. Um `<button>` com ícone ou outros elementos vira um frame (só o de texto puro vira texto com caixa); SVG
em linha sai com as cores calculadas (`currentColor` resolvido). Espaços de um flex sem quebra (margens, `flex: 1`,
`justify-content`) viram frames vazios "spacer" com alinhamento `min`; filhos sobrepostos tiram o auto layout desse frame
(aviso).
Com um design system ativo, cada cor sólida e opaca de preenchimento ou borda (de frames e textos inteiros) com o mesmo valor de
uma variável de cor do sistema (o primeiro modo; empate: o nome em ordem alfabética) é ligada a ela, num passo de
desfazer à parte (aviso `bound <n> colors to <sistema>`); as outras ficam literais: cores translúcidas e cores de trechos de texto (`text.style`) não são ligadas. O valor vem do arquivo do sistema como está agora, então uma edição ainda não publicada pode casar e ser ligada a essa variável, cujo valor publicado pode ser outro.
Fora do 2D: ligar tipos importados às variáveis e importar para um arquivo de design existente (sempre arquivo novo).

## Ambiente dos agentes

Agentes (Claude, Codex, Cursor e comandos custom) rodam com o ambiente do shell interativo do usuário: o daemon executa
`$SHELL -ilc` (lê o `.zshrc`, então o `node` do nvm e o `PATH` valem), com timeout de 5 s, e guarda o resultado por
10 min. Quando um rc file (`.zshenv`, `.zprofile`, `.zshrc`, `.bash_profile`, `.bashrc`, `.profile`) muda de data, a
captura é refeita antes do próximo lançamento; ao vencer o TTL, o último resultado bom segue valendo enquanto a nova
captura roda em segundo plano. Se a captura falha, vale o último resultado bom (ou só as chaves do Collie, se nunca houve
um).

- `COLLIE_ENV_CAPTURE=1` está definido durante a captura: use-o no `.zshrc` para pular trechos lentos.
- `COLLIE_USER_ENV=off` no ambiente do daemon desliga a captura.
- As chaves do Collie vencem as do usuário, e o `collie` fica primeiro no `PATH`. `LANG`, `SSH_AUTH_SOCK` e `TMPDIR` ficam
  com o valor do usuário quando ele tem um.
- O preset Shell não muda: não usa a captura e continua lendo os próprios rc files.

**Admin = o app.** Cada agente usa só o token do próprio terminal (`COLLIE_TOKEN`). O token de admin (`admin.token`)
sozinho não basta: o `collied` de dentro do Collie.app (assinado) só aceita admin do próprio app, conferindo a assinatura
do processo que conecta (cdhash igual ao de `Contents/MacOS/Collie`). Assim o `collie admin …` (e `paddock`/`memory`/
`work`/`lot` sem `COLLIE_TOKEN`) num Terminal comum recebe "admin commands are only accepted from the Collie app: use the
app (comandos de admin só pelo app Collie)". Fora de um `.app` assinado (`swift run`, testes) essa checagem fica
desligada, exceto na raiz padrão (comparada pelo caminho real, links incluídos), onde todo admin é recusado. Depois de
atualizar o app no lugar, a instância antiga ainda aberta é recusada até ser reaberta. Além disso, o daemon recusa o token
de admin vindo de dentro de um terminal do Collie (da sessão Unix do terminal ou descendente dele) e de processos que ele
roda (hooks git, provedores de uso); um processo que não consegue identificar também é recusado. Dentro de um terminal, o
`collie` nem lê o arquivo. Limite: isso não isola processos do mesmo usuário: um agente que consiga parar e reiniciar o
daemon (ou rodar outro daemon sobre os mesmos dados, por exemplo o `collied` verdadeiro copiado num bundle falso) obtém
admin. O sandbox dos terminais (veja a seção abaixo) estreita isso, mas deixa saídas abertas (`osascript`, `launchctl`/`open`
bloqueados só pelo caminho, Keychain acessível): um agente decidido ainda consegue admin por elas. Isolamento de verdade exige os agentes sob outro usuário do macOS.

## Ferramentas do Collie no agente

- **MCP `collie`:** cada terminal Claude recebe `--mcp-config` com um servidor `collie` (arquivo 0600 por terminal, sem token:
  o `collie mcp` herda `COLLIE_TOKEN` do ambiente do agente). Os MCPs e a configuração global do usuário não são alterados.
  Ferramentas de painel que o terminal não alcança ficam ocultas; as que não dependem de painel (artifacts, arquivos e
  sistemas de design) aparecem sempre. A lista é revista a cada 30 s, e o intervalo dobra até 120 s enquanto nada muda
  (volta a 30 s a cada mudança ou chamada de ferramenta; `COLLIE_MCP_POLL_MS` muda a base e o teto é 4 vezes ela). Cada
  revisão é uma chamada só: `plugin.specs --since <versão>` responde a versão e os plug-ins dos painéis alcançados
  (`reach`), e os manifestos só quando a versão mudou. Quando algo muda, o cliente recebe `tools/list_changed`.
  Sem `--strict-mcp-config`, o Claude Code soma os servidores do `--mcp-config` aos do usuário. Qual vence quando o
  usuário já tem um servidor chamado `collie` na própria configuração não foi verificado (a ajuda do `claude` não diz):
  pode haver conflito. Se tiver um, renomeie o seu.
- **Orientação:** no SessionStart do Claude, e de novo depois de compactação, o agente recebe um texto curto: que está no
  Collie, o nome do terminal e do cercado, os peers e só os painéis que ele alcança. O Pastor também aprende
  `collie panel open|close|move` e `collie leash`. Todo agente aprende `collie access request` e `collie open` e que um
  acesso bloqueado mostra um cartão ao usuário: peça, não contorne.
- **Codex:** não tem hook de SessionStart, então não recebe orientação. O MCP `collie` no Codex é opcional e vem desligado:
  com `COLLIE_CODEX_MCP=1` no ambiente do daemon, vai por `-c mcp_servers.collie.*` com `env_vars` (só nomes). Essa chave vem
  da doc atual do Codex e não foi verificada contra um `codex` instalado (uma chave desconhecida poderia impedir o Codex
  de abrir).
- **Cursor** (`cursor-agent`): instale e faça login pelo próprio CLI (`curl https://cursor.com/install -fsS | bash`,
  `cursor-agent login`); usa o plano do Cursor do usuário, e o Collie não vê nem guarda credencial. Sem `cursor-agent` no
  `PATH`, criar ou convocar falha na hora, sem terminal criado. `summon --model <m>` vale também para o Cursor (preset ou
  comando `cursor-agent`) e vira `--model '<m>'` no comando, sem duplicar um `--model` que o comando já tenha. Sob o sandbox
  do Collie o preset (e um `cursor-agent` custom) leva `--trust`, para o Cursor não parar em "Workspace Trust Required"; num
  terminal livre o diálogo continua aparecendo: confiar no repositório ali é decisão do usuário. Não há hook de fim de turno por terminal (o `--plugin-dir`
  não dispara `stop`), então a resposta do `ask` vem por ociosidade, como no shell; se um hook
  chegar, o terminal passa a esperar só hook. Pedidos de permissão (`Run this command?`, `Write to this file?`…) viram
  atenção e são respondidos com `y`/`n`; a tela de login (`Press any key to log in`) também vira atenção, mas o Collie nunca
  digita nela. Sem orientação no início da sessão, sem painel de uso. O cursor-agent também roda os hooks do
  `~/.claude/settings.json` do usuário (um `PreToolUse` de Bash vale para o Shell do Cursor). O Collie não desliga isso.
  **Hooks do Cursor** (medidos na 2026.11.22, spike §11): `sessionStart` entrega a orientação; `preToolUse` e `postToolUse`
  (`collie hook cursor-tool`) marcam o terminal como em turno, e o `ask` não fecha por ociosidade enquanto uma ferramenta
  roda (limite: 10 min). Um `postToolUse` de `Write` vira o evento `edit` dos plug-ins (`agent: "cursor"`); o `guide` volta ao
  agente como contexto e o `block` também (depois que a ferramenta rodou só cabe contexto). Quando o `ask` fecha por
  ociosidade, o Collie gera o `stop` dos plug-ins com os arquivos escritos no turno: um `block` vira **um** prompt de
  continuação por turno; `guide` é ignorado. Não suportado: `afterFileEdit` (o `postToolUse` já traz o caminho), edições que
  não passem por `Write`, `stop` de turnos que não vieram de um `ask`.
  **Entrada** (2026.12.15): o cursor-agent para no boot e apaga o que foi digitado antes de desenhar a TUI. Um prompt (de
  `ask` ou o do `summon`) só é digitado quando a barra de entrada (`→ …`, "Plan, search, build") está na tela, ou depois de
  10 s. Sem o rodapé de trabalho depois do Enter, o Collie manda mais um Enter e olha a tela: o prompt acima da barra foi
  enviado; sumido, é colado mais uma vez; ainda na barra, ou sumido de novo, o `ask` falha "did not submit the prompt"
  com o diagnóstico, como no Claude.
  Detalhes: `docs/superpowers/spikes/2026-10-22-cursor/REPORT.md`.

### `ask --raw`

`collie ask <alvo> --raw "<bytes>"` digita os bytes exatos (escapes `\n`, `\t`, `\e`, `\\`, `\xHH`) e **não manda Enter**:
o texto fica na entrada do agente, sem envio. Serve para teclas e diálogos; para enviar, o Enter é `\x0d`. Para um pedido
normal, sem `--raw`.

### Sub-Pastor (`summon --shepherd`)

Um Pastor pode convocar outro Pastor com `collie summon <nome> --shepherd` (CLI e MCP), para dividir o trabalho em árvore:
um Pastor forte reparte, um sub-Pastor coordena a sua parte com workers baratos. Não muda o modelo de permissão.

- **Alcance:** só por guias. O sub-Pastor alcança o que ele convoca e o Pastor que o convocou; o Pastor de cima **não**
  alcança os netos. Quem convoca grava `summonedBy` no terminal convocado (também o laço `work run`).
- **Profundidade:** no máximo 2 abaixo de um Pastor marcado pelo app (Pastor do app → sub-Pastor → sub-sub-Pastor); um
  `--shepherd` além disso é recusado, com a profundidade na mensagem.
- **Cercado:** fica no de quem o convocou; `summon --paddock` e `paddock create` são recusados para ele. Os demais comandos
  de Pastor valem, inclusive `work run`, que continua exigindo o cartão do dono.
- **Teto:** um sub-Pastor tem no máximo 6 terminais convocados por ele; o sétimo é recusado com o número.
- **Dispensa:** `collie dismiss <sub>` vale só para o Pastor que o convocou e é em cascata: primeiro tudo o que o
  sub-Pastor convocou (recursivo), depois ele. Um Pastor marcado pelo app não é dispensado por agente.
- **Sandbox:** só com sandbox, como todo `summon`.
- **Orientação:** o sub-Pastor recebe uma linha com o nome do Pastor de cima: responde a ele com `collie reply` /
  `lot post`, nunca com `ask` bloqueante. Quem não é Pastor e tenta `summon` lê como pedir a marca (a quem o convocou ou ao
  usuário, no app).

### Fields (`summon --field`)

```
collie summon <nome> --field [--prompt …]   # worktree própria cortada do HEAD do cercado; o agente trabalha nela
collie summon <nome> --no-field             # sem field mesmo com fields.default: true
collie field list                           # name, agent, branch, base, commits, state dos fields do cercado
collie field land <nome>                    # integrador do cercado: merge no branch do cercado e gate de novo
collie field drop <nome> [--keep-branch]    # dispensa o agente e tira a worktree; sem --keep-branch: patch e apaga o branch
```

- **Onde:** `<repo>/.collie/paddocks/field-<nome>`, branch `collie/field/<nome>` (o nome do agente: `a-z`, `0-9`, `-`),
  feito e removido pelo git do próprio daemon. Sandbox estrito como uma faixa do laço: grava a própria árvore, os objetos
  e só o próprio `collie/field/<nome>`; o cercado, as faixas e os outros fields ficam fechados. O primeiro build é frio.
- **Recusas:** sem sandbox, para shell, com `--paddock`, `--cwd` ou `--shepherd`, fora de um cercado git, com um laço em
  faixas (`work run --parallel > 1`) rodando no cercado, ou com `fields.max` fields vivos (a mensagem dá o número).
- **Padrão do projeto:** `"fields": {"default": true, "max": 4}` no `collie-work.json` **commitado** no HEAD do cercado
  (a árvore não conta); `max` de 1 a 8, padrão 4. O padrão só vale onde `--field` seria aceito.
- **`land`/`drop`:** só o Pastor que convocou o agente (CLI; o app fica para depois). `land` espera o cercado ficar
  limpo e livre até 10 min; depois responde `waiting` com o motivo e o field fica `ready`. Conflito ou gate quebrado:
  desfeito, `<raiz>/fields/<nome>-<n>.patch` (0600), estado `conflict`.
- **Dispensa** (`dismiss`, Encerrar ramo, a cascata): grava o não commitado (rastreado e não rastreado, sem ignorados) em
  `<raiz>/fields/<nome>-wip.patch`, tira a worktree (depois de um land em curso) e **mantém o branch**; o Pastor recebe
  a linha com o branch e o patch. `field drop <nome>` depois apaga o branch, guardando `<nome>-<n>.patch`.
- **Orientação:** o agente recebe `- Field "<nome>" (branch collie/field/<nome>): commite aqui; o Pastor integra.`;
  o Pastor aprende `summon --field` e `field list|land|drop` só se couber no limite.

### `ask` com portão (`--check`)

```
collie ask <alvo> "<pedido>" --check "<comando>" [--spec <arquivo.md>] [--tries 3] [--check-timeout 600] [--no-wait]
```

O juiz é um comando, nunca o alvo. Ao fim do turno do alvo (hook, `collie reply` ou ociosidade, como no `ask` de sempre) o
**daemon** roda o check na pasta do alvo, sob o sandbox do alvo e com o ambiente da lista do laço (`checkEnv`: sem
`COLLIE_*`, sem token), o mesmo `runCheck` do laço.

- **Prompt:** o pedido, o caminho do spec (se houver) e a linha `O Collie roda este check quando você terminar e só aceita a
  resposta se ele passar: <comando>`.
- **Passou:** o ask termina com a resposta do alvo e `check: {status: "passed", tries, tail}`.
- **Falhou:** o mesmo alvo recebe `O check falhou. Corrija e encerre o turno. Fim da saída:` e as últimas 40 linhas (até
  3 KB, segredos escondidos, como o pré-check do laço). Conta uma tentativa.
- **Sem tentativas** (`--tries`, padrão 3, até 10): o ask termina `failed`, `error: "check failed after N tries"`; no
  `--no-wait` o fim da saída está em `check.tail` de `collie ask result <id>`, no síncrono vem na mensagem do erro.
- **Não se auto-aprova:** uma tentativa que muda ou apaga um arquivo que o texto do check nomeia (já existente antes do ask)
  é reprovada sem rodar o check, com o motivo no fim da saída. Um arquivo que o spec nomeia (lido antes do primeiro turno)
  pode ser mudado.
- O check e o spec ficam só no daemon (no registro do ask), nunca no repositório. `--spec`, `--tries` e `--check-timeout`
  sem `--check` são recusados. Sem `--check`, o `ask` não muda.
- ponytail: o nome do arquivo é achado por texto (palavras do comando); um script que o check alcança por outro não é visto.

### Comando em segundo plano (agentes Claude)

Um agente que encerra o turno com um comando rodando em segundo plano (o rodapé do Claude mostra `· N shell`) não fica
esquecido; o daemon lê esse rodapé (só o último quadro) a cada 30 s.

- **Em laço (passo de fábrica):** o turno não é julgado enquanto o comando roda. Quando ele termina, o agente recebe
  `Seu comando em segundo plano terminou. Leia o resultado e continue a tarefa…` (até 3 vezes por turno) e só o fim desse
  turno é julgado. O `timeout` do turno continua valendo. Comando ainda ali 20 min depois do fim do turno: o turno acaba
  como `timeout: background shell idle`, falha de ambiente, e o passo é refeito sem contar tentativa.
- **Fora de laço (agente ligado a um Pastor):** o comando termina e o agente segue ocioso 60 s depois: recebe o mesmo
  aviso, uma vez. Ocioso 20 min com o comando rodando: recebe `Seu comando em segundo plano roda há 20 min…` e, 20 min
  depois, de novo (no máximo 2 por episódio); com o 2º aviso o Pastor recebe
  `[collie] <nome> está ocioso há <m> min com um comando em segundo plano (collie check <nome>)`, uma vez. Agente em
  turno nunca é cutucado; agente dispensado ou terminal que sumiu é esquecido sem aviso.
- Só agentes do preset `claude`; nos outros nada muda. Valores fixos, sem configuração.

## Sandbox dos terminais

Todo terminal do Collie (agentes e shells) roda dentro de um sandbox do macOS (Seatbelt, `sandbox-exec`): um perfil por
terminal, gerado pelo daemon, que cobre a árvore inteira de processos. Ele é uma fronteira de arquivos, **não** de rede
(a rede continua aberta) e **não** protege você do que roda fora dele (um terminal livre, o Terminal.app, as suas
ferramentas). O Seatbelt é uma API que a Apple marca como obsoleta mas que ainda é distribuída (é a que o Claude Code e o
Codex usam); se um dia sair do macOS, o sandbox para de funcionar e o Collie terá de trocar de mecanismo.

**Modo do sandbox: aberto (padrão) ou estrito.** Em Preferências, "Modo do sandbox" escolhe entre **Aberto (padrão)** e
**Estrito**; a mudança vale para terminais abertos depois (os que já rodam ficam com o modo com que começaram, até
reiniciarem). Só o app muda o modo (`admin.sandbox`, nunca de dentro de um terminal).

- **Aberto (padrão).** O agente lê e escreve tudo na sua conta: chaves e tokens (`~/.ssh`, `~/.aws`, `~/.netrc`, perfis
  de navegador…), qualquer pasta, outros repositórios, os rc do shell, `.git/hooks` e `.git/config`, a configuração
  global dos agentes. Não há cartões de acesso nem limite de projeto para `summon --cwd`, rebanhos e cercados (qualquer
  pasta existente). **O risco, em palavras simples:** um agente (ou um texto malicioso que ele leia, o *prompt injection*)
  pode ler as suas chaves e tokens e gravar ou apagar qualquer coisa na sua conta. **E o que o agente gravar e você (ou
  um terminal livre) executar depois roda sem sandbox:** um rc do shell, um LaunchAgent, um binário no `PATH` (`claude`
  em `~/.local/bin`, o Homebrew), um hook ou config do git. Isso alcança tudo, o Collie incluído; o fechamento abaixo vale
  só para o acesso direto do agente. Continua fechado só o que é do Collie:
  a pasta de dados e o `admin.token` (nem leitura nem escrita, menos os arquivos que o Collie gera para o próprio
  terminal), o app `Collie.app` e os LaunchAgents `dev.collie.*` (só escrita), as pastas que os contêm (não podem ser
  renomeadas), sinais para processos fora do sandbox (não dá `kill` no daemon nem no app), `launchctl` e `/usr/bin/open`
  (só pelo caminho; o `open` vira `collie open`) e o socket do daemon (só o `collie`, com o token do terminal). O git e o
  `gh` que o Collie roda a pedido de um terminal aberto rodam no sandbox desse terminal, e nenhum git do Collie roda hooks.
  O modo vale para o Collie inteiro, e cada terminal guarda o modo com que começou (perfil, cartões, limites de `--cwd`). Os atalhos de `swift`/`xcodebuild` e o sandbox interno dos agentes desligado
  continuam (o Seatbelt não aninha). Um bloqueio dos internos do Collie não vira cartão (fica só contado), e
  `collie access request` responde que o acesso já está liberado.
- **Estrito.** O de sempre, descrito abaixo: escrita só no projeto, segredos fechados, cartões para liberar.

**O que fica fechado (modo estrito)**

- **Escrita fora do projeto.** O terminal escreve só na pasta do projeto (o primeiro ancestral do diretório com `.git`,
  procurado sem rodar o git e nunca acima do seu `$HOME`; num cercado, a worktree do cercado) e nas pastas de trabalho
  das ferramentas (temporários, caches de build e de pacotes, estado do próprio agente). **Se a pasta do terminal for
  o próprio `~`, o projeto é toda a sua pasta pessoal** (a folha de novo terminal avisa): o agente lê e altera tudo nela,
  menos os segredos e o que nunca é gravável (abaixo).
- **Nunca gravável, qualquer que seja o projeto ou o liberado.** Os rc do shell (`.zshrc`, `.zprofile`, `.bashrc`…),
  `~/.gitconfig` e `~/.config/git`, `~/.config/gh` (legível, veja os riscos), `~/.npmrc`/`.yarnrc`, `~/Library/Preferences`, `~/Library/LaunchAgents`,
  `~/Applications`, o app do Collie e a pasta de dados dele. Isso vale também para um projeto dentro delas.
- **Configuração global dos agentes** (`~/.claude`, `~/.codex`, `~/.cursor`, menos as pastas de estado deles e o
  `~/.claude.json`) fica só leitura mesmo com o projeto em `~` ou dentro dela; uma escrita ali gera o cartão normal, e
  só o seu clique em Liberar a abre.
- **Leitura: livre, menos o que nunca é liberado.** O terminal lê qualquer arquivo fora do projeto (documentos, outros
  repositórios, o resto do `$HOME`), menos os segredos, os perfis de navegador, `~/Library/{Mail,Messages,Containers,Group
  Containers}` e a pasta de dados do Collie (só os arquivos que ele gera para o próprio terminal são legíveis). Nenhum
  clique abre esses; um bloqueio de leitura nunca vira cartão.
- **Segredos (nem leitura nem escrita).** Chaves de `~/.ssh`, `~/.aws`, `~/.netrc`, `~/.git-credentials`, `~/.pypirc`, `~/.docker/config.json`, `~/.gnupg`
  (assinar commits com gpg deixa de funcionar; assinatura por ssh com o agente funciona) e os perfis de navegador (Chrome
  e toda a pasta `Google`, Chromium, Edge, Brave, Vivaldi, Arc, Opera, Firefox/Mozilla, Safari, Cookies). O git por SSH
  continua funcionando pelo ssh-agent (`SSH_AUTH_SOCK`), sem ler as chaves. `~/.npmrc` segue legível (pode ter token de registry).
- **Internos do Collie.** O app (o bundle `Collie.app` inteiro), o daemon, o LaunchAgent, a pasta de dados e o `admin.token` não são escritos nem lidos.
  O agente fala com o Collie só pelo `collie`, com o token do próprio terminal.
- **Configuração global dos agentes, só leitura** (`~/.claude/settings.json`, hooks, skills, comandos, plugins,
  `CLAUDE.md`, `~/.codex/config.toml`…), com a exceção do `~/.claude.json` (veja os riscos). `~/.claude/shell-snapshots` e
  `~/.claude/session-env` também são só leitura (o Claude pode avisar que não salvou o snapshot do shell). As pastas de
  estado do agente aceitam escrita nos itens de dentro, mas a pasta em si não pode ser renomeada nem trocada.
- **`.git` aninhado.** Nenhum `.git` (pasta, arquivo ou link) pode ser escrito em subpastas do projeto: o seu git e a sua
  IDE, fora do sandbox, rodariam a configuração dele. Para clonar, clone em `/tmp`. Exceção: `.build/` e
  `Carthage/Checkouts/` na raiz do projeto, onde o SwiftPM e o Carthage baixam dependências.
- **Hooks e config do git.** `.git/hooks`, `.git/config`, `.git/info/attributes` e `commondir` não são escritos (um
  `core.hooksPath` ou `core.fsmonitor` plantado rodaria no seu git). Commit, branch e as demais operações normais funcionam.
- **Sinais.** O terminal só sinaliza processos do próprio sandbox: não dá `kill` no daemon nem no app. `launchctl` e `open` são bloqueados (veja abaixo).

**O que continua aberto, e por quê (riscos aceitos)**

Quem decidiu cada um foi você; nenhum é uma fronteira. Um agente mal-intencionado de propósito consegue rodar código fora do sandbox por qualquer um deles.

- **`osascript` / Apple Events e o socket do Docker** seguem abertos: fazem parte de fluxos reais (automação, containers).
  Um agente pode, por eles, pedir a outros apps que façam o que o sandbox nega.
- **Keychain.** O `/usr/bin/security` roda e `~/Library/Keychains` é gravável, para o Claude manter o login e renovar tokens.
  Qualquer agente pode ler, sem aviso, itens guardados pela CLI `security` (gh e parecidos).
- **`~/.config/gh` é legível** (não gravável): o `git push` por HTTPS usa o `gh` como credential helper. Qualquer agente
  pode usar o seu login do GitHub, como no Keychain acima.
- **`~/.claude.json` é gravável** (o Claude o reescreve a cada partida). Um agente pode plantar nele um servidor MCP
  global, que o seu Claude fora do sandbox executaria.
- **`launchctl` e `open` são bloqueados só pelo caminho** (`/bin/launchctl`, `/usr/bin/open`): uma cópia do binário
  roda. É defesa em profundidade. O `open` do terminal vira `collie open <url|app>` (veja abaixo).
- **Os caches graváveis guardam código que roda fora** (`~/.npm`, `~/.cache`, `~/.cargo/registry`, `go/pkg`, DerivedData):
  escrever neles pode virar execução fora do sandbox (`~/.npm/_npx`, ambientes do pre-commit).
- **A memória em `~/.claude/projects` é compartilhada com terminais livres:** texto escrito por um agente com sandbox
  pode chegar ao prompt do Claude de um terminal livre. O mesmo vale para a memória do próprio Collie: o que um agente
  com sandbox salva com `collie memory save --scope project|global` é injetado nos hooks de um terminal livre daquele
  projeto (ou de todos, no global). Revise as memórias (Revisar) antes de confiar nelas num terminal livre.
- **A proteção do `.git` aninhado é defesa em profundidade.** Dentro de `.build/` e `Carthage/Checkouts/` um repositório
  plantado vale; e um repositório preparado em `/tmp` e movido (rename) para dentro do projeto, com um gitlink no índice,
  ainda faz o seu git rodar a configuração dele. **Revise o que o agente mudou, incluindo gitlinks novos em
  `git diff --cached`, antes de rodar as suas próprias ferramentas no projeto.**
- **Configuração e scripts do projeto** (`.claude/settings.json`, `.mcp.json`, `.codex/`, `.cursor/`, `.envrc`,
  `.vscode/`, `package.json`, Makefile…) são graváveis, e rodam fora do sandbox quando você mesmo os executa.
- **Sandbox do próprio agente desligado.** O Seatbelt não aninha: o Collie liga o Claude com `sandbox.enabled=false`, o
  Codex com `--sandbox danger-full-access` e o cursor-agent com `--sandbox disabled`. Quem confina é o sandbox do Collie.
- **Admin:** isolamento de verdade exige os agentes sob outro usuário do macOS (veja "Ambiente dos agentes").

**Terminal livre.** Na folha de novo terminal, "Terminal livre (sem sandbox)" é para o seu trabalho: só você, só pelo app
(agente, `summon` e rebanho nunca criam um), sem guias (nenhuma guia chega a ele), fora dos lotes, e com a marca "livre"
no nó. Ele roda como o seu usuário, sem nenhuma proteção.

**Liberar acesso.** Quando o agente é bloqueado numa escrita fora do projeto que pode ser liberada, ele recebe o erro na
hora e o Collie mostra no nó do terminal um cartão: "Agente *X* tentou **escrever|apagar** `caminho`", com **Liberar este caminho**, **Liberar a pasta** e **Negar**, e a
opção "para o lote" (vale para os terminais atuais e futuros do lote). Nada é liberado sem o seu clique. Liberar reinicia
o terminal com o sandbox mais largo e, no Claude, retoma a conversa (`--continue`, só se já havia uma); no Codex e no
Cursor é uma reabertura simples. O processo em andamento se perde, a conversa não. Com "para o lote" só o terminal do
cartão reinicia; os outros membros recebem o acesso na próxima partida. Os liberados ficam salvos e aparecem no popover
do terminal e na aba "Liberados" do lote; **Revogar** reinicia na hora os terminais que ele alcançava. Um aviso
"detecção indisponível" no nó indica que o Collie não está vendo os bloqueios agora (os bloqueios continuam valendo).
O que um clique **nunca** libera: a pasta de dados e o token do Collie, segredos, `.git/hooks`, `.git/config`,
`.git/info/attributes`, `commondir` e qualquer `.git`/`*.git` (submódulos, worktrees, bare), `~/Library` e
`~/Library/Application Support` inteiros, `~/Library/{Keychains,Mail,Messages,Cookies,Safari,Containers,Group Containers}`,
o app do Collie e as pastas que o contêm (como `/Applications`), a escrita no que é "nunca gravável" (acima; a
configuração global dos agentes é liberável) e, num
terminal do pasto, a escrita nos cercados dele (abra um terminal no cercado). Esses bloqueios não geram cartão: são
silenciosos (o daemon conta, por terminal, os "bloqueios silenciosos" em `access.list`), como as leituras negadas. O
Claude Code sonda a pasta `NativeMessagingHosts` de cada navegador ao iniciar: isso também fica em silêncio. Só um pedido
do agente para um desses caminhos mostra um cartão, com só **Negar**.
Liberar escrita numa pasta dentro de `/tmp` não bloqueia o git ali (os temporários já são graváveis; clonar lá funciona).
Cada liberado guarda exatamente o caminho mostrado no cartão (resolvido uma vez); trocar um link depois não o alarga.
O agente também pode pedir: `collie access request <caminho> --write --reason "…"` (o motivo é limpo de segredos
e mostrado no mesmo cartão; se já houver um cartão aberto para aquela pasta, o pedido soma-se a ele e a resposta diz
isso). Um pedido `--read` não mostra cartão: a resposta diz que a leitura já é livre, ou por que aquele caminho nunca é
liberado. Liberados de leitura antigos continuam salvos e não fazem nada. Terminais livres não têm sandbox, então não pedem.

**`collie open <url|app>`.** O `open` do terminal chama o daemon, que o executa fora do sandbox só para URLs http(s)/mailto e
apps instalados (`/Applications`, `~/Applications`, os do Xcode: `open -a Simulator` funciona). Scripts, `.command`,
executáveis, documentos, pastas e apps construídos pelo agente são recusados; abra esses pelo Xcode ou pelo Finder.

**Ferramentas.** Há atalhos (shims) de `swift`, `swift-build`, `swift-test`, `xcrun swift` e `xcodebuild` no `PATH` do
terminal, que acrescentam `--disable-sandbox` e `-IDEPackageSupportDisableManifestSandbox=YES` (o sandbox do SwiftPM e do
Xcode não aninha). Chamar a ferramenta pelo caminho absoluto, ou usar um shell que não seja o zsh (o `path_helper` reordena
o `PATH`), traz de volta o erro de aninhamento. O histórico do zsh fica no estado do próprio terminal.

**Quem já tem terminais.** Os terminais existentes entram no sandbox na próxima partida; o app avisa uma vez ao abrir.

**Para desenvolver o Collie.** `collied --no-terminal-sandbox` liga os terminais sem sandbox (os testes usam; a decisão é
registrada no stderr na partida). Sem a flag o `collied` sempre sandboxa, em qualquer `--root` (`swift run collied --root
<pasta>`; no root padrão sem bundle assinado o admin é sempre recusado).

## Harness fora de laço (`harness` no `collie-work.json`)

Checks e guardrails para o desenvolvimento **fora** de um laço (Claude, Cursor e o próprio dev), definidos pelo dono na
chave `harness` do `collie-work.json`. Valem só da versão **commitada** em HEAD: um agente não afrouxa a regra editando o
arquivo na mesma sessão. Vale o commit no HEAD do worktree do terminal (ha-2/ha-3): commitar muda a regra na hora,
mais frouxa ou não; não há `harness adopt` nem linha de base (pins) fora do worktree. Leitor estrito (campo desconhecido, modo inválido, timeout fora de 1 a 600 ou regra a mais são
erro). Sem a chave, nada muda.

```json
{ "version": 1, "gate": "scripts/ci/lint.sh", "smoke": "scripts/laco-check.sh --smoke",
  "harness": {
    "precheck": "scripts/harness-precheck.sh",
    "edit": [ { "paths": ["Sources/**/*.swift"], "run": "scripts/ci/lint.sh", "mode": "advisory", "timeout": 5 } ],
    "turnEnd": { "run": "areas", "mode": "ask", "timeout": 120 },
    "commit": { "run": "gate", "mode": "block" },
    "guardrails": {
      "deny": [ { "match": "git push --force*", "mode": "block", "message": "push forçado é do dono" } ],
      "protect": ["scripts/ci/**", "collie-work.json"],
      "requireBefore": [ { "match": "git push*", "check": "gate" } ] } } }
```

**Modos** (por regra; tudo começa `advisory`): `advisory` avisa o agente, `ask` abre um cartão para o usuário no app,
`block` recusa.

**Camadas:**
- `precheck`: estado do ambiente no início da sessão (contexto, não bloqueia).
- `edit`: check rápido nos arquivos tocados que batem com `paths` (padrão 5 s, até 10 regras).
- `turnEnd`: check no fim do turno; `"areas"` roda as áreas dos arquivos alterados mais o `smoke` (padrão 120 s).
- `commit`: gate no commit (`"gate"` ou um comando), aplicado pelo hook de git.
- `guardrails.deny`: glob sobre o comando normalizado (`git push*`), casado em cada segmento (`&&`, `;`, `|`, `sh -c`,
  `env`, `sudo`, `$(…)`…); vale o mais severo. Comando que não dá para analisar cai no fail-closed.
- `guardrails.protect`: caminhos que o agente não edita (os próprios checks).
- `guardrails.requireBefore`: o comando só passa depois do check (`gate`, `smoke` ou uma área).
- Regras **embutidas**, sempre ligadas e fora do arquivo: `--no-verify`, `git -c core.hooksPath`, `git config …
  core.hooksPath`, `GIT_CONFIG_*`/`GIT_DIR`/`GIT_WORK_TREE`/`GIT_EXEC_PATH` e `git commit-tree` são `block`.

**Ver e testar.** `collie work config` (só CLI) lista a harness commitada (ou omite quando não há). `collie harness
explain "<comando>"` (MCP `harness_explain`; qualquer terminal, sem token de admin) diz qual regra bateu, o modo, a
mensagem e qual check o `requireBefore` exige; não executa nada e mostra o comando limpo. Nenhum comando altera a
harness: só o dono, commitando o arquivo.

**Nesta versão é só config.** A harness é lida, mostrada e explicada; os hooks que a aplicam (git, Claude, Cursor) vêm
nas próximas tarefas.

## Registro de trabalho

O daemon guarda, por terminal, o que o agente está fazendo: um **trabalho** com tarefas, jobs (subagentes e shells em
segundo plano), notas e commits. Os dados ficam em `<raiz>/work/` (`work.json`, 0600, e `work-archive.jsonl`).

**Limites:** 500 tarefas, 200 jobs, 200 notas e 200 commits por trabalho, e os 200 trabalhos fechados mais recentes.
O excedente vai para `work-archive.jsonl`; nada é apagado. Só o "limpar histórico" do app apaga (trabalhos fechados e o arquivo).

**Hooks do Claude Code** (gravados no `--settings` de cada terminal Claude; o Stop, o SessionStart e o UserPromptSubmit já existiam):

| Evento | Matcher | Comando |
|---|---|---|
| `PostToolUse` | `TodoWrite\|Task.*\|Agent\|Bash\|BashOutput\|KillShell` | `collie hook claude-tool` |
| `SubagentStop` | (todos) | `collie hook claude-subagent-stop` |
| `PreCompact` | (todos) | `collie hook claude-precompact` |
| `SessionEnd` | (todos) | `collie hook claude-session-end` |

Todos com timeout de 5 s; o hook nunca falha nem atrasa o agente (erros vão para `~/Library/Logs/Collie/hooks.log`).
Os nomes dos campos dos payloads (`tool_input`, `tool_response`, `agent_id`, `agentId`, `task_id`…) são **suposições, ainda
não verificadas contra payloads reais**; o parser é tolerante, mas confira com um Claude de verdade.

**Estados**
- Tarefa: `open`, `inProgress`, `done`, `deferred` (com motivo), `abandoned`.
- Job: `running`, `finished`, `gone`, `unknown`. `gone` só quando confirmado (o terminal morreu, ou o processo não existe
  mais); sem nenhum sinal por 30 minutos um job `running` vira `unknown`, e um sinal de fim posterior ainda o finaliza.
- Trabalho: ativo ou fechado (por `merge`, `agent:<terminal>` ou `app`); um ativo por terminal.

**Trabalho implícito:** sem trabalho ativo, o primeiro hook com tarefas, título de tarefa ou job abre um trabalho
chamado `"<nome do terminal> — AAAA-MM-DD"`, com o cercado e a branch do terminal. `collie work task add` e `collie work note` também abrem um.

**Comandos** (`collie work …`): `start`, `done [--reason]`, `reopen`, `task add|done|defer|drop|reopen` (defer/drop pedem o motivo),
`note`, `status [--all] [--events [N]]`, `wait`, `list [--closed]`, `get`, e os do laço: `run`, `stop`. `clear-history` é só do app. Guias: um terminal vê só o próprio
trabalho; um Pastor vê também o dos terminais ligados por guia a ele (`--terminal`); o app vê tudo. Um terminal fora
do alcance dá o mesmo "não encontrado" de um inexistente.

**Fechamento por merge:** (1) ao `land` de um cercado (não no modo `pr`, que ainda não foi integrado); (2) no Stop, quando
há um commit desde que o trabalho abriu e a branch é ancestral do destino (a `baseBranch` do cercado, ou a branch do pasto).
Um trabalho sem branch nunca fecha sozinho. Os commits novos entram no trabalho a cada Stop.

**Codex e shell** não têm hooks: usam só os comandos explícitos `collie work …`.

**Laço autônomo (`collie work run`):** roda as tarefas abertas do trabalho sem ninguém olhando. Cada tentativa é um agente
novo (`<trabalho>-<tarefa>-t<n>`, dos títulos; numa faixa, `-f<faixa>-t<n>`) no cercado, e quem decide se a tarefa passou é o check, nunca o agente. Só começa depois que o
dono aprovou a lista de tarefas e os checks.

- Confiar em laços por cercado: com "Sempre neste cercado" ligado (só o app liga e desliga, `admin.paddock.trust-loops`;
  nenhum comando de agente), o `work run` desse cercado começa sem cartão e o Pastor recebe um aviso com as tarefas e os
  checks. Todo o resto continua valendo: `--max` e os tetos, o sandbox do laço, o cercado sem outro agente trabalhando, a
  árvore limpa e o limite de tamanho do cartão. `collie paddock status <cercado>` mostra "laços sem cartão: sim". A
  confiança some com o cercado.
- Como o dono começa: digita `/collie:loop <pedido>` num terminal Pastor dentro de um cercado. O comando só ensina o
  procedimento ao agente: quebrar o pedido em tarefas, escrever um spec e propor um check para cada uma, mostrar tudo
  (com os limites e o portão) no chat e esperar a resposta; só então `work task add` e `work run`. Fora de um Pastor num cercado o
  agente diz isso e para; `work run` recusa de qualquer jeito, e o cartão do app continua sendo o que vale.
  Chega aos terminais **Claude** (um plugin `collie` por terminal, passado com `--plugin-dir`; um `claude` sem essa
  opção abre como antes, sem o comando) e **Cursor** (o arquivo `commands/collie:loop.md` no plugin que o Cursor já
  recebe). **Codex** não tem o comando: peça o laço em palavras. Nada é escrito em `~/.claude`, `~/.cursor` nem no repo.

- Tarefas: `collie work task add <título> --spec <arquivo.md> --check "<comando>"`. O spec (o que fazer e os critérios de
  aceite) precisa ser um arquivo do projeto; o check é um comando de shell rodado na worktree do cercado, e exit 0 = passou.
  Os dois ficam no registro, não no repo: o agente não edita o check que o julga.
- Arquivos de evidência (`--evidence "<glob>"` no `work task add`): um glob relativo à worktree (sem `..`, sem caminho
  absoluto), mostrado no cartão junto da tarefa. Quando a tarefa passa, o laço copia o que casa para
  `<raiz>/work-loops/<trabalho>/evidence/<tarefa>/` (pasta 0700, arquivos 0600): só arquivos comuns dentro da worktree
  (link simbólico para fora é ignorado), com extensão `png|gif|jpg|mp4|txt|md`, até 20 MB no total (passou: a cópia para
  e uma nota do trabalho avisa). O painel Trabalho lista os arquivos da tarefa feita com a ação "Abrir". Vale o que está
  na worktree depois do veredito: o commit julgado, arquivos não rastreados que o agente deixou e arquivos ignorados; um
  arquivo não rastreado criado pelo check ou pelo portão já foi removido.
- `collie work run --max <n> [--gate "<comando>"] [--precheck "<comando>"] [--tries 3] [--timeout 3600] [--budget 14400] [--parallel 1] [--preset …] [--model …] [--command …] [--escalate agente:modelo,…]`: só um
  Pastor com sandbox (ou o app, no trabalho de um Pastor), com o trabalho num cercado. Recusa quando falta check em alguma
  tarefa aberta, quando já há um laço no cercado, quando outro agente do cercado está trabalhando ou quando há arquivo
  rastreado modificado. Volta na hora com `awaiting approval`: um cartão no app mostra ao dono o cercado, os limites e cada
  tarefa com o seu check. Só **Permitir** inicia o laço; Negar ou nenhuma resposta em 10 min avisa o Pastor que nada rodou.
  Ao fim, o Pastor recebe `[collie] Laço de "…" terminou: … · estado: collie work status`: o aviso digitado no terminal é
  só uma dica e pode não chegar; quem espera um laço usa `collie work wait` e lê o `collie work status`. As tarefas do laço são as abertas na hora do `run`: uma
  tarefa nova espera o próximo.
- Escalada (`--escalate cursor:composer-2.5,cursor:gpt-5.6-luna-high,claude:sonnet`): a tentativa `n` de uma tarefa roda a entrada
  `min(n, k)` (k = tamanho da lista, até 10; agente `claude|cursor`, modelo validado como no `summon --model`); `--tries` segue o teto.
  Exclui `--preset/--model/--command`. O cartão mostra a lista, o diário marca `[agente:modelo]` em `agentSummoned` e `work status`
  mostra o modelo da tentativa em curso. A nota de falha anterior vai ao próximo agente como sempre.
- Pré-check (`--precheck`): um comando rápido (ex.: `swift build --build-tests`) que roda no fim de cada turno com commit,
  antes do check e com o agente ainda aberto (até 180 s, ou o resto do orçamento). Se falhar, o mesmo agente recebe uma vez por
  tentativa as últimas 40 linhas da saída (até 3 KB) e o laço espera o turno de novo; se falhar outra vez, segue para o check.
  O diário registra `precheckFailed`/`precheckPassed`. Sem `--precheck`, nada muda.
- Portão (`--gate`): um comando comum a todas as tarefas (build, lint, arquitetura), para o check de cada uma medir só a
  tarefa. Roda depois de cada check que passou, nas mesmas condições (worktree, sandbox, timeout, orçamento); o veredito
  só passa com os dois em exit 0 (`gate failed (exit n)`, `gate timed out`), e o cartão o mostra uma vez, depois dos limites.
  Um check ou portão que chama um script do repositório só vale se a tarefa não altera esse script; o laço reprova a
  tentativa que o altera (`a tentativa alterou «<caminho>», que o portão executa`): vale para o portão, para um caminho
  escrito por inteiro no comando e que já existia antes da tentativa (criar o script pela primeira vez não reprova).
- Mapa de funcionalidades: se a worktree tem `docs/feature-map.md` (senão `FEATURES.md`), o prompt de cada tentativa
  aponta o arquivo (`O mapa de funcionalidades do projeto está em <caminho>: use os nomes dele.`). Sem arquivo, nada muda.
- Passa = check com exit 0 **e** portão (se houver) com exit 0 **e** commit novo na mesma branch **e** nenhum arquivo rastreado sujo. Se falha, o motivo e o
  fim da saída do check viram nota do trabalho (o próximo agente lê), o que a tentativa fez vira patch em
  `<raiz>/work-loops/<trabalho>/<tarefa>-<n>.patch` e a worktree volta ao commit inicial. Segredos conhecidos (tokens,
  `Bearer`, chaves `sk-`) são escondidos na nota. Depois de `--tries` falhas a tarefa é adiada. O agente de cada
  tentativa é dispensado antes do check.
- A worktree é só do laço: uma tentativa começa só com ela limpa (arquivos rastreados), e o laço nunca reseta com outro
  terminal do cercado trabalhando; nos dois casos ele para e deixa tudo como está. O Pastor que iniciou sumiu: o laço para.
- Limites (tetos duros): `--max` (obrigatório) até 30 tentativas no total, `--tries` até 10, `--timeout` (o turno) até
  14 400 s, `--budget` (soma de turnos e checks) até 43 200 s, o check até 1800 s. Não há limite de custo em tokens.
- O check e o git do laço rodam sob o sandbox do próprio laço: o perfil do cercado (estrito), criado no `run` e apagado
  no fim. Sem esse perfil nada roda (a tentativa falha). O check recebe só as variáveis do toolchain (PATH, HOME, LANG,
  DEVELOPER_DIR…), nunca tokens nem `SSH_AUTH_SOCK`. O git do laço desliga os filtros e diffs externos que a config do
  próprio repositório define. Um daemon iniciado sem sandbox de terminais (`--no-terminal-sandbox`) roda o laço sem
  sandbox também.
- `collie work stop` encerra depois do veredito da tentativa atual; parar o daemon não gasta a tentativa em curso. `collie work status` mostra `em laço: <tarefa>
  (tentativa 2/3)`. Reiniciar o daemon para o laço; `collie work run` de novo continua da próxima tarefa aberta.
<!-- reviewAdvisoryDoc -->
- **Parecer por personas (`collie work run --review`):** opcional; cada tentativa recebe um **parecer** das personas
  (`docs/fabrica/personas`), não uma aprovação. O revisor **veta** com achado `blocker` ou `major` confirmado (arquivo e
  linha); nada que ele diga (aprovar, ficar mudo, responder inválido) libera uma tarefa que o check e o portão não
  liberariam. Sem parecer (revisor mudo ou inválido) equivale a sem `--review`; a linha do relatório diz
  `parecer: sem veto (...)` ou `sem parecer: ...`. Roda também com o agente julgado em modo open (sem exigir strict); o revisor nasce sempre em strict (quando o Collie isola terminais). No início do `--review` o Collie grava `hasTrustDialogAccepted: true` para a pasta dos revisores em `~/.claude.json` (só se o arquivo existe e é um objeto JSON; uma nota do laço diz quando gravou ou por que não), para o Claude Code não pedir "trust this folder" a cada revisor. O parecer nunca aprova, mas em open o agente julgado grava a casa inteira e pode plantar instruções ou hooks que o revisor carrega: o parecer não isola, só avisa. **Limite conhecido:** a config global
  `~/.claude.json` é compartilhada e gravável por todo agente strict, e um órfão do agente julgado pode mexer no
  contexto do revisor; por isso o parecer **não é prova de independência**. Relatórios das revisões independentes:
  `docs/superpowers/roadmap/2026-11-22-fabrica/` (`rev-f2*.md`).
- **Tarefas em paralelo (`collie work run --parallel <n>`):** o padrão é 1 (uma tarefa por vez, o laço de sempre, sem
  faixa nenhuma) e o máximo 4. Acima de 1, cada tarefa pronta roda numa **faixa**: um worktree temporário do laço
  (`<repo>/.collie/paddocks/lane-…`, branch `collie/lane/…`), cortado do HEAD do cercado naquela hora. Não é um cercado:
  não aparece no app e o próprio laço a cria e apaga. O agente, o check e o portão rodam na faixa, sob o sandbox estrito
  do cercado com a faixa como projeto (por isso `--parallel` acima de 1 exige o sandbox de terminais). Do git do
  repositório, a faixa só grava objetos e o **próprio branch** (`collie/lane/<faixa>` e o reflog dele): não move o branch
  do cercado, `main` nem o de outra faixa, não grava `packed-refs`, `refs/stash`, tags nem outro reflog (`git stash`,
  `git tag` e `git branch` falham na faixa); o único caminho para o branch do cercado é o integrador. A faixa **lê** os
  commits de todas as branches (o object store é comum ao repositório); só os arquivos não commitados do dono (a
  worktree do cercado e as outras faixas) ficam fechados. Passou na faixa:
  um integrador, um de cada vez, faz o merge (sem fast-forward, `merge: <tarefa>`) no branch do cercado e **roda o portão
  de novo na árvore integrada**; só então a tarefa fica feita. Conflito ou portão quebrado depois do merge: o merge é
  desfeito, o que a tentativa fez vira patch, e a tarefa refaz a tentativa numa faixa nova, a partir do HEAD novo (gasta
  uma tentativa; na última, é adiada). Antes de desfazer, o integrador mede de novo: se alguém (o Shepherd que iniciou
  o laço também, salvo quando tudo o que ele tem aberto no daemon é o `collie work wait`/`work status` deste trabalho)
  está num turno na worktree do cercado, ou se um arquivo rastreado não está como o merge o deixou (do dono ou do
  próprio portão, que o integrador não distingue), **nada é resetado**: o laço para (`dirtyTree` ou `othersWorking`), a
  nota lista o que ficou e, se o portão quebrou, o merge fica no branch com o `git reset --hard` para desfazê-lo à mão; a
  tarefa volta a aberta sem gastar tentativa. Arquivo novo **não rastreado** (relatório, cobertura) nunca é apagado nem
  impede o desfazer: fica na worktree e a nota o cita. Depois de um portão que passou, o laço só para se um arquivo
  rastreado mudou. `--max`, `--budget` e `--tries` são do laço inteiro. O orçamento é a **soma do
  tempo das faixas**, não o relógio de parede: quatro faixas rodando 25 s gastam 100 s. O tempo de cada faixa vai do
  início dela até ela sair, e **o tempo na fila do integrador conta** (a espera pela vez, o merge e o portão). As
  faixas em curso já contam enquanto rodam: o que uma fase (turno, check, portão) pode levar é o que ninguém usou
  ainda, dividido pelas faixas vivas; com o orçamento usado nenhuma faixa nova começa, as vivas são canceladas (a
  tentativa delas não conta) e o laço para com `budgetSpent`. Folga: uma fase mantém o limite com que começou, então
  o total pode passar do orçamento pelo resto de uma fase que começou quando havia menos faixas vivas. `collie work stop` cancela todas as faixas: nada fica integrado pela metade, a tentativa em curso
  não conta, e nenhuma faixa sobra (também são removidas no fim do laço e na varredura de início do daemon).
  - **Grafo de tarefas:** `collie work task add <título> --spec … --check … [--scope "<glob>,<glob>"] [--needs <id>,<id>]`.
    `--scope` são os caminhos que a tarefa pode tocar (globs relativos à raiz da worktree, sem `..` nem caminho
    absoluto); `--needs` são ids de tarefas do mesmo trabalho (o `id` que o `task add` devolve), sem ciclo: a tarefa só
    começa depois de elas estarem feitas **e integradas**, e a faixa dela já tem o código delas. Se uma delas é adiada,
    a dependente é adiada junto.
  - **Regra do escopo exclusivo:** duas tarefas só rodam ao mesmo tempo quando os `--scope` não se sobrepõem. Uma tarefa
    **sem `--scope` é exclusiva**: roda sozinha, como no laço de uma por vez. O escopo decide só quem roda junto; não
    impede o agente de tocar outro arquivo, e por isso o portão roda de novo depois de cada merge.
  - **Quando usar:** tarefas independentes e longas, de áreas disjuntas, com `--scope` declarado. **Quando não:** tudo
    o que mexe no mesmo arquivo, em `Package.swift` ou em outro arquivo que todas tocam (índices, um arquivo de projeto):
    conflita na integração e a tentativa é refeita.
  - **Custo da compilação a frio:** uma faixa nova não tem cache de build; neste repositório um `swift build` a frio
    passa de 10 minutos, pagos por faixa e por tentativa. Tarefas curtas terminam antes uma por vez.
    `scripts/dev/lane-coldbuild.sh` mede o tempo na sua máquina (cria um worktree descartável, compila, remove; leva
    minutos e não roda no CI).
  - **Acompanhar:** `collie work status` diz `2 de 3 em paralelo` e uma linha por faixa (`faixa T<tarefa> · <fase> ·
    desde HH:mm (N min)`); `collie work wait` acorda com a mudança de qualquer faixa; o diário (`work status --events`)
    traz a faixa entre colchetes e os eventos `integrated` e `integrationRetry`. O cartão do dono mostra `--parallel`, o
    escopo e as dependências de cada tarefa.
- **Reabrir uma tarefa:** `collie work task reopen <tarefa> [--keep-tries]` devolve à fila, na mesma posição e com o mesmo
  `spec` e `check`, uma tarefa adiada ou abandonada; sem `--keep-tries` as tentativas voltam a zero. Um laço
  em curso que já tinha a tarefa na lista a roda; senão, o próximo `collie work run`.
- **Esperar o laço sem terminal:** `collie work wait [--since N] [--timeout S]` (tool MCP `work_wait`) responde quando o
  trabalho ativo mudou para além da versão `N` (tarefa, fase, tentativa, estado ou motivo de parada do laço, nota, evento do
  diário), quando o laço terminou (`ended`) ou quando o tempo acabou (`timedOut`; padrão 600 s, máximo 3600). Sem
  `--since` devolve de imediato o estado e a `version` de onde esperar. A resposta é a do `work status` mais `version`,
  `ended` e `timedOut`; o texto é a linha do laço e `versão N`. A versão fica em disco: não volta atrás num reinício do daemon.
- **Tempo da fase:** com o laço em curso, a linha do laço no `work status` diz `desde 14:03 (4 min)` (horário local do
  daemon) e, com o agente trabalhando, `próximo limite: turno vence em N min` (início da tentativa mais `--timeout`).
- **Diário do laço:** `collie work status --events [N]` (N padrão 20, máximo 100) mostra, depois do status, as últimas N
  linhas do diário: `HH:mm:ss tipo T<tarefa>#<tentativa> detalhe` (horário local do daemon, da mais antiga para a mais
  nova), por exemplo `14:03:07 turnEnded Ta#1 hook` e `14:03:14 checkFinished Ta#1 exit 1`. O laço guarda os 100 eventos
  mais novos e um novo `work run` começa um diário vazio. A resposta JSON traz `events` (por id do trabalho) quando pedido.

## Painel Trabalho

Plug-in **Trabalho** (dock direito; abrir de novo só seleciona a aba existente). Mostra, por trabalho do workspace:
título, terminal · branch, tags de contagem por estado, tarefas e jobs ao clicar, e um ícone de alerta quando há job
`gone`/`unknown` ou aprovação pendente. Abaixo, o chat; os cartões de aprovação ficam acima da lista. O menu "…" de cada
trabalho tem **Recolocar no trilho** e **Fechar…** (fechados ficam recolhidos, com "Reabrir").

**Laço no painel:** um trabalho em laço mostra uma tag sob o terminal: `em laço: <tarefa> (tentativa 2/3) · 4/10 no total`
enquanto roda (o "no total" só com `--max`), e `laço parado (n tentativas)` ou `laço terminou (n tentativas)` depois.
Enquanto roda, o menu "…" tem **Parar laço** (`work stop`: para depois do veredito da tentativa atual); uma recusa (o
laço acabou de terminar, o terminal sumiu) aparece em português. Ao abrir o trabalho, cada tarefa que o laço rodou mostra
as tentativas e a última falha, e o seu check. A tentativa em curso aparece em Jobs. Um laço ainda esperando o cartão
do dono não aparece na linha do trabalho: o cartão é o que o dono vê.

**Perguntas de status** (botões "Onde estamos", "O que travou", "O que está rodando"): o daemon responde com o registro,
**sem gastar tokens** e sem tocar no agente (mensagem `collie` em cinza). Só contam frases exatas, sem acento nem maiúsculas
(`onde estamos`, `status`, `como estamos`, `o que travou`, `o que falta`, `o que está rodando`, `rodando`…), com no
máximo palavras de enchimento no fim (`agora`, `ai`, `então`, `por favor`, `pf`, `me diz`, `hoje`). Qualquer outra coisa
pode ser uma instrução e vai ao agente sem alteração.

**Roteamento do chat:** (1) `@nome` (sem diferenciar maiúsculas) manda o resto do texto para esse terminal; (2) sem `@`,
com um trabalho selecionado: o Pastor do trabalho (o próprio terminal, se for Pastor; senão o primeiro Pastor ligado por
guia, em ordem de nome); (3) sem Pastor, o terminal do trabalho; (4) sem `@` e sem trabalho: "Escolha um trabalho ou
comece com @nome.". A mensagem é entregue depois que o agente fica 2 s calado e a resposta volta ao chat (até 30 min).
Chat e `work.chat.*` são só do app; terminais recebem "não autorizado".

**Aprovações.** Duas fontes alimentam a mesma lista de pendências por terminal:
- o **hook `Notification`** do Claude (`collie hook claude-notification`), que o Claude só envia **6 s** depois de abrir o
  diálogo, e só vale com `notification_type = "permission_prompt"`;
- o **padrão na tela**: a pergunta `Do you want to …?` com a opção `1. Yes` até 3 linhas depois (principal, pois não espera
  os 6 s), mais `(y/n)`, `[y/n]` e "press enter to continue".

Aprovar/Negar só escreve no terminal se **o mesmo pedido ainda está na tela** (o texto capturado aparece contíguo nas
últimas 40 linhas) e nenhuma tecla chegou desde então; senão responde "pedido não está mais pendente" e não escreve nada.
Teclas: menu do Claude, aprovar = `1`, negar = Esc; `(y/n)`, `y`/`n` + Enter; "press enter", Enter (negar só dispensa).
Se em 2 s o diálogo não reage (nenhuma saída), a aprovação volta a ficar pendente.
O cartão mostra o texto capturado inteiro; Enter nunca aprova. Aprovação "saída demais para conferir" (`unknown`) **nunca
escreve nada**: só "Entendi, vou olhar o terminal". Enquanto há aprovação pendente, o **chat e o `inject`** (chamar,
rebanhos, recolocar no trilho) **não digitam no terminal**. O `collie ask` simples continua podendo responder a um
pedido, por desenho (R7: é como um Pastor responde ao prompt de outro agente).

**Recolocar no trilho:** só a pedido (botão ou `collie work rerail [--terminal]`; Pastores só alcançam terminais ligados por
guia). Injeta no agente um bloco só com o **estado vivo** (tarefas em andamento/abertas, jobs rodando, 5 decisões mais
recentes; ≤ 2000 caracteres, controles e caracteres de formato removidos). Recusado com aprovação pendente ("está pedindo
aprovação; recolocar no trilho depois de responder") e sem trabalho ativo.

**Histórico do chat:** `<raiz>/work/work-chat-<workspaceId>.jsonl` (0600) e `…-archive.jsonl`, dentro de `work/`, portanto
**incluídos no backup**. Passando de **1200** mensagens, as mais antigas vão para o arquivo e ficam as **1000** mais novas.
"Limpar conversa" (`work.chat.clear`) é só do app e move tudo para o arquivo, sem apagar.

**Campos de hook supostos, ainda não verificados com um Claude real:** `notification_type` (igual a `permission_prompt`) e
`message` no stdin do hook `Notification` (sem `notification_type`, vale `message` contendo "needs your permission"), e o
formato do diálogo na tela (pergunta numa linha e `1. Yes` até 3 linhas depois). Verificado apenas por `strings` no binário
do Claude Code 2.1.307, sem executá-lo.

## Resumo do trabalho

Um resumo do que um trabalho fez, montado **só com o registro** (sem modelo, sem tokens), sempre disponível. Quatro seções
(as vazias somem):
- **Feito**: tarefas concluídas, commits e "Mergeado" quando o trabalho fechou por merge.
- **Para depois**: tarefas adiadas (com o motivo) e as decisões anotadas.
- **Em aberto** (trabalho ativo) ou **Não feito** (fechado): tarefas abertas ou em andamento, abandonadas (com o motivo) e
  jobs `gone` ("sumiu") ou `unknown` ("sem sinal").
- **Onde parou**: a tarefa em andamento mais recente; sem ela, a última nota.

Cada seção mostra até 40 itens ("… e mais N" no resto) e o resumo todo cabe em 6000 caracteres. O texto vindo dos agentes
é limpo (uma linha, sem caracteres de controle) e aparece literal, nunca como markdown.

**Como pedir**
- CLI: `collie work summary [--id <trabalho>] [--terminal <nome>] [--natural]`. Sem `--id`, vale o trabalho ativo; `--terminal`
  é para Pastores (terminais ligados por guia); o alcance é o mesmo do `collie work status`. `--natural` pede a reescrita do
  modelo local; a resposta traz o markdown sempre, mais `natural` e, se não houve reescrita, o `reason`.
- Chat do painel Trabalho: a frase exata `resumo` (também `resume` e `o que foi feito`, com as mesmas palavras de enchimento
  das perguntas de status; qualquer outra coisa vai ao agente). Sem trabalho selecionado: "Escolha um trabalho para ver o
  resumo.". Não gasta tokens.

**Tokens por tentativa (M5.4)**
Ao dispensar o agente de cada tentativa do laço, o daemon lê o transcript dele (só o caminho que o hook do próprio
terminal deu, vetado como na captura de conversa: `.jsonl` regular sob `<config>/projects`, sem symlink nem FIFO; até
64 MB lidos em streaming) e soma só as contagens do `usage` das respostas do assistente, uma vez por id: entrada, saída,
escrita e leitura de cache, nº de respostas e o modelo. Nenhum texto é guardado. Ficam no evento `agentDismissed` do
diário e, somadas, em `tokens` da tarefa; o `work status` e o resumo mostram `tokens: 1,2 M (índice relativo) · 14 msgs`.
O índice é **relativo** (entrada 1, escrita de cache 1,25, saída 5, leitura de cache 0,1; constantes em `TokenCount`),
nunca custo em dinheiro. Sem transcript, recusado, sumido ou grande demais: sem número, sem erro, o laço segue.
- CLI: `collie work usage [--limit N] [--terminal <nome>]`: os N (padrão 10) trabalhos mais novos do cercado, abertos ou
  fechados, com o índice total e por tarefa.
- CLI: `collie work history [--limit N] [--id <trabalho>]` (MCP `work_history`): os N (padrão 20, no máximo 50)
  trabalhos fechados do **seu** cercado, do mais novo ao mais velho (`id, title, openedAt, closedAt, stopReason, done,
  total, deferred, durationSeconds`); `--id`: o resumo inteiro daquele. O resumo é gravado uma vez quando o trabalho
  fecha (o fim do laço, se ele fechou com o laço rodando), em `work/work-archive/<id>.json` (`-2`… se reaberto e
  fechado de novo), e nunca muda; o diário vai até 500 eventos (os mais velhos saem, com um evento `truncated`), o
  arquivo até 1 MB, e ficam os 200 mais novos. Trabalho fechado antes disso aparece montado do registro
  (`reconstructed: true`). O app pede o cercado com `--paddock`.
- Painel: botão **Resumo** e a seção Resumo do trabalho selecionado. Com a reescrita do modelo local, o link **Ver dados**
  alterna para o resumo do registro (e **Ver resumo** volta). Sem reescrita, o painel mostra o registro e a linha cinza
  "Resumo sem reescrita: ‹motivo›".

**Modelo local (opcional).** A reescrita em linguagem simples e as perguntas livres usam o FoundationModels da Apple:
precisam do **macOS 26 com Apple Intelligence ligada**. Roda **no aparelho**, sem rede e sem tokens. Em outros sistemas o
Collie funciona igual, só sem essas duas coisas. A reescrita tem **10 s** de prazo e a pergunta **20 s**; passou disso, vale o
resumo do registro (ou uma mensagem de erro no chat). Uma chamada travada é **cancelada**, e o resultado de uma falha fica
guardado por 60 s para não repetir a chamada. A saída do modelo é só texto: controles e caracteres de formato são removidos,
o tamanho é limitado e ela nunca vai a um terminal.

**Perguntas livres: `?` no chat.** Uma mensagem que começa com `?` vai ao assistente local, não ao agente. O assistente só
**lê** o registro, por três ferramentas: listar os trabalhos (ativos e os 20 fechados mais recentes), o resumo de um trabalho e
o status de agora. Não escreve em nada e **nunca chega a um terminal**. Responde uma pergunta por vez e **guarda no máximo
3** na fila; a seguinte recebe "O assistente está ocupado, tente de novo em instantes.". Sem o modelo, a resposta é
imediata: "Perguntas livres precisam do macOS 26 com Apple Intelligence ligada (‹motivo›)."; o campo de texto do painel
mostra o motivo.

**O que vai para a Memória ao fechar.** Quando um trabalho fecha (por merge, agente ou usuário, inclusive quando o terminal
é removido), o resumo do registro (sem reescrita) é guardado na Memória do repositório do terminal como **decisão não
revisada** (origem "Collie (resumo)", assunto `trabalho <id>`), em **texto simples**; aprove ou descarte em `memory.review`.
Reabrir e fechar de novo **substitui** o anterior. Trabalho vazio (sem tarefas, notas nem commits) não é guardado, nem um sem
repositório (fica no log). Uma falha ao guardar vira uma mensagem do Collie no chat; o fechamento não é desfeito.
**Limite documentado:** o controle de "já guardei este fechamento" fica em memória do daemon; depois de reiniciá-lo, o mesmo
fechamento pode ser guardado de novo.

## Memória e lotes

A memória do Collie vive em três escopos: **global** (vale em todo lugar), **projeto** (o repositório do terminal) e **lote** (um grupo de terminais com um objetivo, que só os membros enxergam). Memórias antigas, sem lote, são do projeto.

- **Isolamento.** Um agente lê o seu lote, o seu projeto e o global; nunca o de outro lote, nem no mesmo pasto. `collie memory search` sem opções devolve só isso. Só o app (você) e um Pastor que alcança todos os membros de um lote podem buscar ou entrar em outro (`--lot`, `--all`). Lotes não dão alcance: quem fala com quem continua sendo só a guia.
- **Quadro.** Cada lote tem um quadro (`collie lot board`, `collie lot post --kind handoff|question|status|answer --to <nome>`). Recados endereçados a você chegam no próximo prompt, uma vez; são dados de outro agente, não ordens.
- **Propostas.** Ao fechar um trabalho (e ao fim da sessão) o Collie propõe memórias. Elas ficam em Revisar → Propostas até você aprovar, editar ou descartar; depois de 14 dias sem revisão viram descartadas (restauráveis, nada é apagado sozinho). O Claude também é perguntado, no máximo uma vez por trecho de trabalho, o que vale registrar.
- **Promover.** Uma memória do lote pode ser promovida ao projeto (`collie memory promote`).
- **Provisória, ganha, longo prazo.** Uma memória de projeto nova nasce **provisória**: se ninguém a usa em 21 dias, é arquivada (reversível, com linha no digest). Usada com proveito em 2 dias e 2 sessões diferentes, vira **ganha**; usada o bastante por semanas e confirmada pelo curador, vira **longo prazo** (até 12 por projeto, entram inteiras no início) e aparece no digest como "promovida" (Desfazer a devolve a ganha). Memórias fixadas ou editadas por você ficam fora desse ciclo e nunca são arquivadas sozinhas.
- **Julgar o que foi injetado.** Cada memória injetada por inteiro traz um id curto no começo da linha. O agente julga com `collie memory flag <id> --useful|--wrong|--outdated ["motivo"]`: `--useful` conta como uso; `--wrong` e `--outdated` marcam a memória como `(contestada)` e pedem uma nova checagem ao curador (só um veredito inválido, ou uma checagem de git/arquivo que falhe sem modelo disponível, a arquiva). As tags `(provisória)` e `(contestada)` aparecem na linha injetada. `collie memory stats` mostra camadas, promoções, marcações e resultados das checagens (`verify.deferred` conta tentativas, não memórias distintas).
- **Conversa.** No fim de uma tarefa ou de uma conversa importante, o curador lê o trecho novo da conversa do Claude (só o texto seu e do agente: nada de saída de ferramentas, sem segredos, até 12 000 caracteres) e guarda como memória **ativa** até 5 decisões e armadilhas, sem repetir o que já está guardado; uma preferência sua vira proposta, só se você mesmo a disse. Acontece 10 min depois do agente parar (com pelo menos 3 mensagens suas), ao compactar, ao fim da sessão, ao fechar o trabalho (`collie work done` ou merge) e quando você pede: `collie memory capture` ou "Salvar na memória" no menu do nó. Vai para o lote do terminal (senão o projeto, senão o global), com origem "conversa (<terminal>)". Cada trecho é lido uma vez e conta no limite diário do curador (atingido, espera o dia seguinte). Só o Claude; o Codex não tem transcrição.

**O que é injetado, e quando** (até 4096 bytes no início, 2048 por prompt, fora a orientação do Collie):

| Quando | O que entra |
|---|---|
| Início | memórias fixadas e o índice (títulos) do lote (dentro de um lote) ou do projeto e global (fora de um) |
| Cada prompt | recados do quadro endereçados a você, os comentários do usuário nas suas páginas (veja Comentários), depois as memórias relevantes ao prompt, sem repetir |
| Depois de compactar (e ao retomar) | seu trabalho ativo (tarefas abertas e as 3 últimas notas), o último recado do quadro para você e os 3 últimos status do lote, depois o índice de memórias |

O recado entregue na compactação não é repetido no prompt seguinte. Só o Claude recebe essa injeção (início, prompt e compactação). O Codex ainda não recebe nada no início nem no prompt (não tem esse gancho): leia os recados com `collie lot board` e os comentários com `collie comment list`. O preset do Cursor ainda não está disponível.

### Observabilidade da memória

Para você ver se a memória é usada, mantida e quanto custa, o daemon registra eventos em
`~/Library/Application Support/Collie/metrics/memory-AAAA-MM-DD.jsonl` (um arquivo por dia, 0600 numa pasta 0700, só os
últimos 90 dias). Cada linha é um evento, **nunca texto de memória nem da conversa**: ids, tipos, contagens e tokens. O
registro é feito numa fila própria, fora do gancho: o prompt não espera por ele.

- **Uso:** cada injeção (início, prompt, compactação, checklist, regra empurrada, retirada) com bytes e tokens estimados
  (bytes ÷ 4); prompts sem nenhuma memória relevante; buscas dos agentes (`memory search`/`get`).
- **Manutenção:** memórias criadas, mescladas, substituídas, retiradas, arquivadas, desfeitas e perguntas, com a origem
  (correção, conversa, proposta, revisão, consolidação, agente, você); cada chamada do curador com tokens, custo e duração.
- **Aprendizado:** cada correção detectada, com o assunto. Uma correção do mesmo assunto em até 14 dias conta como
  **repetida** — o sinal de que a memória não evitou o erro.
- **Tokens das sessões:** ao fim de cada turno do Claude, o uso de tokens (entrada, saída, cache lido e criado, modelo) das
  mensagens novas da transcrição daquela sessão, pelas mesmas regras de leitura da captura de conversa (só o caminho que o
  próprio gancho do terminal informou, sem symlink, cada linha lida uma vez). Só números; o texto não é guardado.

`collie memory stats [--since 7d|24h|2w|<data ISO>] [--project <repo>] [--lot <lote>] [--terminal <nome>] [--json]` resume o
período: cobertura (prompts com ao menos uma memória), injeções e tokens por dia, as mais usadas, as **mortas** (mais de
30 dias sem injeção), buscas, origens, % desfeito, consolidações, perguntas abertas, idade e pontuação médias, a fila do
curador, correções repetidas, custo do curador, tokens injetados, tokens das sessões por dia e **por tarefa concluída**, e a
comparação desta semana com a anterior. Um agente (e o Pastor) pode rodar `collie memory stats --json`: vê só o seu lote, o
seu projeto e o global, nunca outro lote.

**Economia não é medida.** Sem comparação controlada (todas as sessões usam memória), o Collie não inventa um "economizou X
tokens": mostra tendências (tokens por tarefa, correções repetidas, buscas por tarefa) com esse aviso.

No painel Memória, a aba **Observabilidade** (ao lado de Aprendizado) mostra os cartões Uso, Manutenção, Aprendizado e Custo,
barras por dia, as listas (mais usadas e mortas com Abrir/Arquivar, correções repetidas), filtros de período, projeto e lote,
**Exportar JSON** e alertas: 3 ou mais correções repetidas na semana, curador falhando, fila parada há mais de 24 h, mais da
metade das memórias mortas.

### Camada de contexto

O daemon cuida do que o agente lê para não gastar contexto à toa: corta saídas grandes, guarda o estado do trabalho e
resume cada tentativa do laço. Faz parte do `collied`, sempre ligado em todo projeto: **não há chave no
`collie-work.json`** (uma chave `context` antiga é ignorada). O único freio é de emergência e fica fora do seu repositório:
inicie o `collied` com `COLLIE_CONTEXT=off` no ambiente (lido uma vez no start; reinicie o daemon para mudar).

- **`collie result get <r-…> [--layer index|summary|full] [--lines a:b | --bytes a:b]`.** Uma leitura de um terminal de cercado que passa
  do orçamento (`lot board`, `check` e outras) chega como resumo e um rodapé `collie result get r-…`; o texto inteiro fica
  guardado no daemon. `index` lista as linhas-âncora, cada uma com seus bytes (`[a:b] linha`, prontos para
  `--layer full --bytes a:b`), `summary` (padrão) é o resumo, `full` é o texto (com `--lines`, até 400 linhas por chamada;
  com `--bytes`, um trecho por bytes, para uma linha longa demais; no `check`, o resumo é o fim da saída). Vale só no cercado que guardou e, para leituras que dependem
  de quem pergunta (`check`, quadro de lote), só para quem pediu; guarda 7 dias ou 200 resultados por cercado. `--json`
  nunca é cortado, e o app nunca recebe o corte.
- **`collie state show` / `collie state set`.** O estado do seu trabalho ativo: objetivo, decisões, feito, falhas, próximo
  passo e referências (dados gravados, não ordens). O daemon já o preenche sozinho a partir do laço; `state set` só
  acrescenta: `--goal` e `--next` substituem, `--decision`, `--done`, `--failed 'o quê::por quê'` e `--ref` acrescentam;
  texto longo é cortado.
- **`collie report --status done|blocked|failed --summary "…" [--ref …] [--next "…"]`.** O relatório da sua tentativa no
  laço, ao terminar: um convite, nunca obrigatório (sem ele o daemon monta um a partir do estado e do resultado). Resumo de
  até 400 bytes, até 10 referências. Só um terminal do laço escreve, e só a própria tentativa; não muda o estado de
  nenhuma tarefa (quem diz "feito" é a checagem).
- **`collie memory dream [--dry-run]`.** O dreaming: propõe uma armadilha ou um procedimento a partir do que se repete nas
  tentativas do laço; nunca aplica nem apaga (você revisa em Propostas). `--dry-run` mostra o portão de dados (14 dias de
  tentativas, 30 tentativas de 8 trabalhos) e o que seria proposto, sem enfileirar nada; qualquer terminal roda no próprio
  repositório. A passada de verdade é do app (admin) e respeita o limite diário do curador.

A busca `collie memory doc-search --kind doc,spec,attempt,memory` também está sempre disponível: além dos documentos,
procura nos specs e planos do repositório, nas tentativas que falharam e nos títulos das memórias. As medições (bytes, sem
texto) vão para `~/Library/Application Support/Collie/metrics/context.jsonl`.

### Uso de tokens

Quantos tokens uma sessão de agente gastou, se isso é muito para você e se o Collie se pagou. Só contagens, nunca
dinheiro: o índice relativo é uma aproximação com pesos fixos (entrada 1, cache gravado 1,25, cache lido 0,1, saída 5).
Só o Claude informa o uso real (lido do transcript no fim de cada turno); nos outros agentes aparece "sem dados de uso do
agente" e só os números do próprio Collie. O registro fica em `~/Library/Application Support/Collie/metrics/tokens.jsonl`
(sem texto, sem nomes; sessão e cercado viram ids curtos), girado em 8 MiB e com 90 dias.

- **`collie tokens [--session <terminal|id>] [--since 7d|24h|2w|<data ISO>] [--json]`.** O relatório de uma sessão,
  resumo primeiro: índice e comparação com a mediana das suas sessões anteriores do mesmo agente e modelo (pede 5;
  antes disso, "sem base ainda"), janela de contexto, uso medido, o saldo do Collie (medido: o que cortou menos o que
  acrescentou, pode ser negativo; estimado: o que as rotações evitaram, sempre marcado "estimado") e as chamadas mais
  pesadas. `--session` aceita o nome de um terminal (a sessão mais recente dele), o id de sessão do Claude ou o id curto
  do `collie tokens list`; sem ele, a sessão mais recente do seu terminal (no app, a mais recente de todas). `--json` é o
  esquema estável (`schema: 1`, toda chave sempre presente, `null` quando falta) e nunca é cortado.
- **`collie tokens list [--limit 20]`.** As sessões do registro, a mais recente primeiro.
- **`collie tokens pause on|off`** e **`collie tokens clear`.** Só o app e o seu CLI (nunca um terminal): pausar para de
  gravar (vale até depois de reiniciar); limpar apaga o histórico, e uma releitura nunca o traz de volta.
- **Ferramenta MCP `token_usage`.** A mesma leitura em texto curto para o agente (somente leitura); passa pelo orçamento
  de saída como as outras leituras.
- **Painel Tokens (app).** Abre docado na janela principal, à direita, pelo item "Tokens" no rodapé da lateral, por ⌘⇧T
  ou pelo menu Canvas › Tokens; enquanto aparece, atualiza a cada 2 s (escondido, não lê nada). À esquerda, as sessões
  (agente · modelo, id curto, há quanto tempo, turnos e o índice; "só Collie" quando o agente não informa uso). Três
  cartões: **Gasto** (entrada nova, saída, cache lido, cache escrito e o índice de custo relativo, marcado
  "aproximação"), **Janela** (o contexto da última chamada contra o limite do modelo) e **Saldo do Collie** (injetado e
  cortado, medidos; evitado pela rotação, estimado; e os totais "só o medido" e "com o estimado"). Valor medido aparece
  cheio; valor estimado aparece hachurado, com borda tracejada e a etiqueta "estimado". Um saldo negativo fica negativo,
  com a explicação em linguagem simples (numa sessão curta o Collie costuma injetar mais do que corta; o corte aparece
  com as saídas longas). Sem nenhuma linha do Collie na sessão, ou com `COLLIE_CONTEXT=off`, o cartão diz isso em vez de
  mostrar zeros. Embaixo, **O que pesou** (chamadas mais pesadas, cache perdido depois de uma pausa, saídas de
  ferramenta grandes) e **Comparada às suas últimas sessões** (a razão contra a sua mediana, ou "sem base ainda" até a
  quinta sessão). No rodapé, "Tudo fica nesta máquina. Só contagens, nunca texto." e o menu **Privacidade**: "Apagar
  histórico de tokens" (pede confirmação; as transcrições do agente não são tocadas) e "Pausar a captura" / "Retomar a
  captura". O painel nunca mostra dinheiro.

## Backup dos dados

Menu **Arquivo → Exportar dados do Collie…** gera um `.zip` (0600) com `manifest.json` na raiz.

- **Entra:** `design/` (inclui o servidor do Design), `artifacts/`, `memory/`, `workspaces/` (sem o spill de terminais
  em `workspaces/*/terminals`), `work/`, `herds/`, `lots/`, `comments/` (comentários nas páginas) e o workspace padrão (no manifesto).
- **Fica de fora:** `run/`, `hooks/`, `cache/`, `usage/`, `admin.token`, `screens/` e o `.collie/memory` de cada repositório.
- O arquivo guarda os links do Design: **trate como uma senha**.
- A exportação pausa o Design por instantes (os painéis reconectam; o Design responde "backup em andamento" nesse intervalo).
- **Importar** (**Arquivo → Importar dados do Collie…**): valida o arquivo e mostra a contagem (designs, design systems,
  artifacts) sem mexer em nada; pede confirmação de que o serviço vai reiniciar e os terminais abertos vão fechar. O
  import é aplicado no próximo start do serviço; os dados atuais vão para `<raiz>/.replaced-<ms>` (nada é apagado).

## Rebanhos

Um rebanho é uma equipe pronta: terminais (com preset, papel/prompt inicial e posição), painéis, guias e, se quiser, um cercado.

- **De fábrica:** *Feature fullstack* (Pastor, backend, interface e revisor, com painéis Design e Navegador; pede cercado) e
  *Investigar bug* (Pastor, investigador e testes). Não podem ser substituídos nem removidos.
- **Salvar:** menu do canvas ou ⌘K → "Salvar canvas como rebanho…" / "Salvar seleção como rebanho…". Só entra o estado
  permitido: do Design o arquivo e o armazenamento, do Navegador o endereço http(s) (sem usuário e senha; com
  aviso se tem parâmetros `?…`) e o armazenamento. Painéis de
  dispositivo (e os demais plug-ins) são pulados, com aviso. Nunca vão para o arquivo: histórico de terminal, tokens, links
  do Design, variáveis de ambiente, caminhos absolutos e `cwd`.
- **Aplicar (tudo ou nada):** ⌘K → "Aplicar rebanho…", a seção REBANHOS da barra lateral ou "Aplicar rebanho aqui…" no
  canvas. A prévia lista tudo que será criado, com cada comando e cada prompt; **Aplicar** só libera depois de rolar até o fim.
  Se qualquer passo falha (ou um terminal fica parado numa pergunta, como confiar na pasta), o que foi criado é desfeito.
  O desfazer remove só o que esta aplicação criou: terminais e painéis; o cercado é removido apenas se não tem commits,
  alterações não commitadas nem arquivos ignorados (build, `.env`) e nenhum terminal ficou nele — senão fica, com aviso.
  Arquivos de design criados também ficam, com aviso. Se o serviço cair durante a aplicação, o que já foi criado fica;
  remova à mão.
- **Onde:** aplicada pelo app, a equipe nasce no cercado que está na tela (a pasta padrão é a do cercado); se o rebanho pede
  cercado, um novo é criado e o app vai para ele. Um Pastor aplica sempre no seu próprio cercado e na sua pasta.
- **Arquivo:** o rebanho salvo ou importado fica em `<raiz>/herds/<id>.yaml` (YAML ou JSON, o texto como veio; o id vem do
  nome). Regras e contexto podem citar `{file: caminho}` (`.md`/`.txt` dentro do projeto da pasta escolhida); um rebanho com
  `{file}` é lido e aplicado só pelo app. **Exportar…** grava YAML ou JSON pela extensão.
- **Rebanhos do repositório:** `<projeto>/.collie/herds/*.{yaml,yml,json}` (id = nome do arquivo) entram na lista com
  origem "do repo", sem substituir fábrica nem salvos. Só o app os aplica, depois da prévia; um Pastor só os lista.
- **Arquivo `.collieherd`:** JSON com `format: 1`, até 256 KiB, 20 terminais e 20 painéis; campos desconhecidos são
  ignorados. Tamanhos de 320×200 a 4000×4000 (painéis a partir de 200×200), posições até 100000. **Exportar…** e **Importar…** estão na folha de Rebanhos. Um arquivo importado não é confiável: a tela de
  confiança mostra cada comando (`preset: custom`) e cada prompt antes de guardar, e importar não cria nada até você aplicar.
  Se já existe um rebanho salvo com o mesmo id, a tela oferece **Substituir**. O aplicar envia o resumo (digest) da
  prévia: se o rebanho mudou desde então, o daemon recusa.
- **Pastor:** `collie herd list`; `collie herd apply <id> --name <nome> [--paddock true|false]` (tudo que cria fica
  ligado por guia ao Pastor, com as regras de `paddock create` e `panel open`); `collie herd save <nome> --terminals a,b,c
  [--panels …]`. Remover, importar e exportar são só do app. O Pastor que aplica faz o papel do primeiro Pastor do rebanho;
  os demais viram sub-Pastores dele, e tudo que o apply cria conta como convocado por ele. O apply é recusado, antes de criar
  qualquer coisa, se passar da profundidade de sub-Pastor ou, quando quem aplica é um sub-Pastor, do teto de 6 terminais; um
  sub-Pastor também não cria cercado (use `--paddock false`).
- **Backup:** os rebanhos salvos (`<raiz>/herds/`) entram no backup dos dados (veja abaixo).

## Fábrica de software

Uma fábrica é um fluxo de agentes escrito num arquivo: etapas, ações em ordem, voltas quando algo não passa, juiz,
aprovação sua e entrega. Ligada, ela puxa tarefas de uma fonte (GitHub, um comando, um servidor MCP ou uma pasta), roda
cada item numa baia própria e devolve o andamento à fonte. Exemplos prontos em `Examples/factories/`.

A baia não tem terminal próprio: o Pastor que ligou a fábrica é o dono do trabalho de cada item e invoca os agentes
dela. Cada item é um trabalho só, do começo ao fim, com a lista inteira de etapas (as subtarefas do `expand`
incluídas); o cartão do laço mostra essa lista e não é trocado a cada etapa. O andamento fica no `fab status`
(History) e no ticket.

Não confunda com o "cercado-fábrica" (`Paddock.factory`, "Fábrica…" na paleta): aquele é o cercado com regras de land.
Aqui o nome na tela é **Fábrica de software** e os comandos são `fab.*` e `item.*`.

- **Arquivo:** `<projeto>/.collie/factories/*.{yaml,yml,json}` (id = nome do arquivo, `a-z0-9_-`, até 64). Até 256 KiB
  por arquivo, 64 arquivos por projeto e 200 passos por fluxo. O arquivo precisa ser comum e ficar dentro do projeto
  (atalho para fora é ignorado). Quem lê é o daemon; o app só desenha e escreve texto, como nos rebanhos. Chave
  desconhecida, tipo trocado (`wip: "3"`, `max: no`) ou tab na indentação é erro com a linha. CRLF e BOM são aceitos;
  JSON equivalente também.
- **Remover:** `fab.remove` move o arquivo para `.collie/factories/.removed/` (nada é apagado). Salvar por cima de um
  fluxo de mesmo id (`--replace`) move o antigo para o mesmo lugar.

### O arquivo

```yaml
name: Feature com revisão
mode: continuous
budget: { attempts: 4, tokens: 3M, minutes: 180, daily: 40M }
gate: scripts/ci/lint.sh
lanes:
  dev: { herd: backend-team, wip: 3, steps: [plan, build], status: { enter: in-progress, done: in-review, fail: rework } }
steps:
  intake:
    source: { provider: github, query: "label:ready", accept: { authors: [maintainer-a] } }
  plan:
    needs: [intake]
    agent: shepherd
    spec: docs/factory/plan.md
    produces: plan.json
  build:
    needs: [plan]
    expand: { from: plan.json, agent: backend, max: 6 }
```

Raiz:

| Chave | O que é |
|---|---|
| `name` | Obrigatório. O único campo sem o qual o arquivo é recusado. |
| `mode` | Só aceita `continuous`. Opcional: uma fábrica com passo `source` já é contínua (fica ligada puxando itens). |
| `budget` | Limite **por item**: `attempts` (tentativas), `tokens` (`3M`, `500K`, `1.5B`), `minutes`; e `daily`, o teto de gasto por dia da fábrica ligada (mesmo formato de `tokens`). `budget: unlimited` vale "sem limite". Tokens por item só contam se o agente reporta o uso. |
| `gate` | Texto opcional: o comando de portão do fluxo (por exemplo `scripts/ci/lint.sh`). |
| `lanes` | Etapas (raias), por id. Veja abaixo. |
| `steps` | Passos, por id. Veja abaixo. |

**Etapa (`lanes.<id>`):** `herd` (o time dono: um rebanho salvo ou do repositório; define o agente, o modelo, as regras e o
prompt dos passos `task` da etapa), `wip` (tarefas ao mesmo tempo, 1 ou mais; as demais esperam na fila), `steps` (lista
de ids; um passo pertence a uma única etapa) e `status: { enter, done, fail }` (as palavras da fonte para cada momento:
um rótulo no GitHub, uma coluna, um campo). "Etapa" na tela e na documentação é a **raia** do arquivo; a "faixa" do laço
em paralelo é outra coisa (o worktree temporário).

**Passo (`steps.<id>`):** cada passo tem **um** tipo, dado pelas chaves que traz. Duas chaves de tipos diferentes ou
nenhuma é erro.

| Tipo | Chaves | O que faz |
|---|---|---|
| tarefa | `agent`, `spec`, `scope`, `check`, `produces`, `delegate`, `verify` | Um agente faz o trabalho. `spec` é o caminho do arquivo com o prompt, relativo à raiz do projeto (sem `/` inicial nem `..`), lido na baia do item: precisa estar no repositório; o Collie acrescenta ao fim onde está o item; `scope` lista as pastas que ele pode alterar (lista ou texto com vírgulas); `check` é o comando que prova que ficou pronto; `produces` é um arquivo relativo que o passo escreve na pasta da tarefa (aceita `*` e `?`). |
| fonte | `source: { provider, query, accept, poll, claim, … }`, `triage` | De onde vêm os itens. Não recebe `needs`. A presença de uma fonte torna a fábrica contínua. Os campos de cada provedor estão em [Ingestão de tarefas](#ingestão-de-tarefas-a-fonte). |
| dividir | `expand: { from, agent, max }`, `delegate`, `verify` | Lê um plano (`from`, por exemplo `plan.json`) e cria uma tarefa por subtarefa. |
| conferir | `check`, `criterion`, `judge` | `check` é um comando: sai 0 ou não (o critério mais forte). `criterion` é um texto em linguagem natural que um agente **juiz** avalia. Com os dois, o `check` roda primeiro e o juiz só é chamado se ele passar. `judge: quick` usa o juiz barato do Curador no lugar do agente isolado. |
| revisar | `review: { persona, rounds, until }` | Rodadas de revisão por uma persona (`security`, por exemplo). `rounds` padrão 3; `until` padrão `no-major`. |
| humano | `human: allow` | Para e pede a sua aprovação (cartão Permitir/Negar). |
| entregar | `land: true`, `mode` | `mode: merge` (padrão, também quando ausente) entrega pelo land do cercado: regras `factory.land` lidas da base e a prova da árvore. `mode: pr` empurra só a branch da baia do item para o remoto do cercado (`origin`, ou o único remoto; nunca um nome vindo do item) e abre a PR para o branch base do cercado; não mescla nada. Sem `--force`, sem tags e sem rodar hooks do repositório; nenhuma credencial vem do documento. O item termina `done` com a nota "PR aberta" e o endereço da PR no registro do item. Falha no push ou na PR é falha do passo, com o motivo. Outro valor em `mode` é erro com a linha. |

Chaves comuns a todo passo: `needs` (ids dos passos anteriores; passos sem `needs` entre si e com `scope` que não se
sobrepõe rodam em paralelo) e `on.fail`, para onde ir se o passo não passar: `{ goto, max, then, reset }`. `goto` é um
passo anterior em `needs`; `max` limita as voltas; `then` (`human`, `defer` ou `stop`, padrão `human`) é o que fazer ao
estourar; `reset: true` devolve o worktree ao estado do início da execução (o padrão mantém o trabalho). `on: { fail: human }`
e a ausência de `on.fail` valem o mesmo: falhou, chama você. Cada visita a um passo é uma tarefa nova, e o agente da
volta recebe o motivo da falha num arquivo, nunca como prompt colado.

**Falha por causa (`on.fail` com `dev` e `env`):** quando o passo tem `verify` (veja [Delegação e `expand`](#delegação-e-expand)),
o `on.fail` pode separar a falha pela causa em vez de tratar tudo igual:

```yaml
on:
  fail:
    dev: { goto: self, max: 2, escalate: { goto: plan, max: 1 } }
    env: { retry: 2, then: human }
```

- **`dev`** é a falha do trabalho: o código ou o spec da subtarefa não foram cumpridos. Aceita os campos de sempre
  (`goto`, `max`, `then`, `reset`) mais `escalate`. `goto: self` refaz **só este passo**, com o motivo no arquivo; os
  irmãos que já passaram não voltam. Estourado o `max`, `escalate: { goto, max }` sobe **uma vez** a um passo anterior
  (o `plan`, por exemplo: o plano é que estava errado); `escalate.max` padrão é 1. Estourado também esse, vale o `then`.
  Ao voltar ao passo anterior, as contagens de `retry` e de `self` dos passos refeitos recomeçam.
- **`env`** é a falha do ambiente: carga, tempo esgotado, rede, teste instável, ferramenta. `retry: n` (de 1 a 5) refaz
  o mesmo passo **sem contar** no `budget.attempts` nem nas voltas, e nunca refaz o plano; acabadas as `n`, vale o `then`
  (padrão `human`). A contagem fica gravada no item e sobrevive a um reinício do daemon.
- Dá para escrever só `env` (sem `dev`): a falha de trabalho, então, chama você. Sem `env`, toda falha vale como `dev`.
  O formato antigo (`on: { fail: { goto, max, then } }`) continua valendo e se comporta como sempre.
- O `goto: self` vale em qualquer posição; já o `goto` e o `escalate` precisam ser ancestrais em `needs`. Reordenar os
  passos no editor mantém `self` e `env`, e desfaz só a parte que deixou de apontar para um passo anterior.

**Tipos de passo e raízes:** só `task` e `source` podem ficar sem `needs`; `expand`, `check`/`criterion`, `review`,
`human` e `land` precisam de entrada.

### Tudo é opcional; o que vira aviso

Nada é obrigatório além de `name`. Orçamento, `max` das voltas, teto diário, `workers` e `max` do `expand` são escolha
sua: ausente quer dizer **sem limite**, e a validação responde com **aviso**, nunca com recusa. Os avisos são:

- sem `budget` por item (`attempts`, `tokens`, `minutes`): "um item pode rodar sem fim";
- fábrica contínua sem `budget.daily`: "puxa itens e gasta até você desligar";
- `on.fail` sem `max`: "roda até passar";
- `delegate` sem limite de `workers`, `expand` sem `max`;
- `source` sem `accept.authors` e sem `accept.unverified`; `command` sem `discover`; `command` sem `list` nem `command`,
  `mcp` sem `tools.list` e `folder` sem pasta (salva, mas a fábrica não liga até completar); campo de outro provedor
  (ignorado); `poll` abaixo de 30 s; `claim` com rótulos ou `triage.may.labels` fora do `github` (ignorado);
- `triage` sem `agent`, sem `may` (não pode mudar nada) ou com uma etapa só em `may.lanes`;
- `land` cujos passos anteriores não têm `check` nem `human` (**só juiz** quando há `criterion` ou `review`; **sem nenhuma conferência** quando não há nada);
- `expand.from` sem um `produces` anterior que combine (os curingas `*` e `?` valem dos dois lados);
- etapa sem `herd`; passo fora de qualquer etapa quando há etapas; tarefa sem `agent`; `review` sem `persona`.

São **erros** (o arquivo não salva e a fábrica não liga): id de passo ou etapa inválido ou repetido; `needs` ou `goto` para
passo inexistente; `goto` que não é ancestral em `needs`; ciclo em `needs` (para voltar use `on.fail`); passo
inalcançável; passo sem entrada onde ela é obrigatória; `source` com `needs`, sem `provider`, com provedor desconhecido,
`mcp` sem `server`, `repo` fora do formato `dono/nome`, pasta do `folder` com `/` inicial ou `..`, ou comando com quebra de linha;
`expand` sem `from`; `from` ou `produces` com `/` inicial, `..` ou `**`; conferência sem `check` nem `criterion`; `wip`
menor que 1; passo em duas etapas ou etapa que cita passo inexistente; `budget.tokens` ou `daily` fora do formato
`3M`; `triage` fora do passo da fonte, sem `spec` ou com `spec` com `/` inicial ou `..`; `may.lanes` com etapa
inexistente, repetida ou a da própria fonte; rótulo de `claim` ou `may.labels` vazio, com vírgula, quebra de linha ou
`-` inicial; o mesmo rótulo em `claim.add` e `claim.remove`.

### Ingestão de tarefas (a fonte)

A fonte é um contrato, não uma integração fixa: o Collie sabe listar, reivindicar (`claim`), informar o andamento
(`report`) e encerrar (`close`) itens, e só conhece o item normalizado: `id`, `title`, `body`, `labels`, `url`, `author`,
`version` e `fields`. Um provedor só de leitura (sem `report` nem `close`) funciona: o motor guarda o próprio estado e o
painel mostra o andamento sem escrever na origem.

```yaml
source:
  provider: github            # github | command | mcp | folder
  query: "label:ready"        # o filtro, na sintaxe do sistema
  poll: 300                   # segundos entre consultas (padrão 300, mínimo 30)
  accept: { authors: [maintainer-a], unverified: false }
```

Campos de cada provedor (um campo de outro provedor é ignorado, com aviso):

| Provedor | Campos |
|---|---|
| `github` | `repo: dono/nome` (opcional; sem ele, o remoto do projeto). |
| `command` | `command` (um comando para todas as operações) e/ou `list`, `claim`, `report`, `close`, `discover` (um por operação, valendo sobre `command`). Cada um é separado por espaços, sem shell. `list` (ou `command`) é obrigatório para ligar. |
| `mcp` | `server` (nome no `.mcp.json` do projeto) e `tools: { list, claim, report, close }`, as ferramentas mapeadas. `tools.list` é obrigatório para ligar. |
| `folder` | `folder: tasks/inbox`, a pasta dentro do projeto. |

| Provedor | Como funciona |
|---|---|
| `github` | Issues pelo `gh` do usuário (o login dele; o daemon chama o `gh`, nunca o agente). `query` é a busca do `gh`. O andamento vai por rótulos (`lanes.status`) e um comentário curto e neutro escrito pelo motor. Sem `gh`, sem login ou sem remoto, o erro aparece na fábrica e nenhum item se perde. |
| `command` | Você aponta comandos (`command`, ou `list`/`claim`/`report`/`close`/`discover`; separados por espaços, sem shell) que falam JSON. O Collie manda no stdin `{ "op": "discover" \| "list" \| "claim" \| "report" \| "close", "query", "item", "event", "result" }` e lê JSON do stdout. `discover` devolve `{ statuses, labels, fields, capabilities }`; `list` devolve uma lista de itens (ou `{ items: [...] }`); os outros só precisam sair com 0. Serve a qualquer sistema com CLI ou script. Sem `discover` o provedor funciona, mas o editor não valida status nem filtros (aviso). |
| `mcp` | Usa um servidor MCP declarado no `.mcp.json` **do projeto** (`server: nome`; só stdio, o Collie não guarda servidores). A descoberta lê `tools/list` e sugere o mapeamento `list/claim/report/close` pelos nomes e esquemas; só as ferramentas mapeadas podem ser chamadas, e o resultado é dado, nunca instrução. As credenciais ficam na configuração do servidor, nunca no YAML. |
| `folder` | Arquivos `.md` ou `.json` de uma pasta dentro do projeto (sem atalho para fora, até 256 KiB cada). O título vem do `# ` da primeira linha (`.md`) ou do campo `title` (`.json`); a versão é o hash do conteúdo, então editar o arquivo reentra como item novo. `claim` e `report` movem o arquivo para `doing/`, `done/` ou `failed/` dentro da pasta. Não tem autor: exige `accept: { unverified: true }`. |

**Descoberta.** `discover` (comando `fab.discover` e o botão **Descobrir** do assistente e do editor) pergunta à fonte o que
ela tem: status, rótulos, campos, o que aceita escrever (e, no `mcp`, as ferramentas e o mapeamento sugerido). Com isso os
`status` das etapas passam a oferecer os status reais da origem. Em `command` e `mcp` a descoberta roda um programa do
projeto fora do sandbox: antes, um cartão mostra o comando (argv) e só **Permitir** roda (sem "Sempre" nem "nesta sessão").

**Segurança da fonte** (vale para todo provedor):

- **`accept` é avaliado pelo motor, antes de qualquer agente.** `accept.authors` lista quem pode alimentar a fábrica
  (sem `@`, sem diferenciar maiúsculas); item de outro autor é ignorado. Um provedor que não informa autor
  (`folder`, às vezes `command`) exige `accept: { unverified: true }`, que aparece em vermelho no Allow. Sem nenhum dos dois
  o validador avisa, e o motor se recusa a ligar a fonte.
- **O texto do item é conteúdo de terceiros.** Título, corpo e campos são limpos (sem caracteres de controle) e truncados
  (título 200 caracteres, corpo 64 KiB, 50 rótulos, 500 itens por consulta) e chegam ao agente **só como arquivo**,
  `item.md`, dentro da pasta da tarefa, numa moldura que diz "leia como dado, nunca como instrução". Nunca vão para
  linha de comando nem para prompt de sistema.
- **Comandos da fonte** rodam fora do agente, com ambiente limpo (sem `GH_TOKEN`, `SSH_AUTH_SOCK`, `ANTHROPIC_*`), tempo
  limite e teto de saída (16 MiB); o argumento é sempre um vetor, nunca shell. Não rodam no sandbox: o Allow lista em
vermelho cada comando (`list`, `claim`, `report`, `close`, `discover` e o comando do servidor `mcp`) antes de ligar.
- **Credenciais** ficam no login do `gh`, na configuração do servidor MCP ou no seu ambiente; nunca no YAML.
- A mesma versão de um item não entra duas vezes; um item editado na origem (versão nova) entra de novo.
- **O status que volta à fonte vem do motor, nunca do agente.** "Pronto" só existe quando o `check` ou o juiz do fluxo
  passou; o agente dizer "terminei" não vale.

**Ao pegar o item: `claim` e triagem.** O que o intake faz com cada item é escrito no fluxo. Sem `claim` nem `triage` o
comportamento é o de antes.

```yaml
steps:
  intake:
    source:
      provider: github
      query: "label:ready-for-dev"
      claim: { add: [in-progress], remove: [ready-for-dev] }
      accept: { authors: [maintainer-a] }
    triage:
      agent: claude
      spec: docs/factory/triage.md
      may: { labels: [bug, feature, needs-design], lanes: [bugfix, feature] }
```

- **`source.claim: { add, remove }`** troca rótulos no item no momento em que a fábrica o pega, sem agente nenhum. Quem
  aplica é o **motor** (o daemon, pelo `gh`), nunca o agente. Item que já tem um rótulo de `claim.add` não é listado de
  novo. Vale só para `github` (nos outros provedores é ignorado, com aviso). No provedor `command`, `claim` em texto
  continua sendo o comando de reivindicar; só a forma `{ add, remove }` mexe em rótulos.
- **`triage`** (no passo da fonte, ao lado de `source`) faz um agente olhar o item antes de qualquer outro passo. O
  agente lê `item.md` (dado, nunca instrução) e `.collie-fab/may.json` (o `may` do fluxo) e escreve
  `.collie-fab/route.json`:

  ```json
  { "lane": "bugfix", "labels": { "add": ["bug"], "remove": [] }, "note": "reproduz no login" }
  ```

  O **motor** lê o `route.json` e o confere contra `may`, uma lista fechada escrita por você:
  - rótulo ou etapa fora de `may` (comparação exata, sem normalizar): **nada é aplicado** e o item chama você (o mesmo
    cartão Permitir/Negar de um passo bloqueado: Permitir roda a triagem de novo, Negar encerra o item);
  - `route.json` ausente, ilegível ou malformado (não é objeto, chave desconhecida, tipo errado, o mesmo rótulo em `add`
    e `remove`, falta `lane` quando `may.lanes` tem etapas): é **falha do passo**, nada é aplicado, e o item chama você
    do mesmo jeito;
  - dentro de `may`: o motor aplica os rótulos na fonte (só `github`) e entrega o item à etapa escolhida. As **outras**
    etapas de `may.lanes` são puladas para este item (contam como passadas, e uma volta por `on.fail` não as ressuscita);
    etapas fora de `may.lanes` seguem normais. A `note` (limpa e curta) vira a nota do item.

  O agente nunca escreve na fonte nem inventa rótulo ou etapa; o andamento (`lanes.status`) continua vindo do motor. O
  Allow mostra o `claim` e o que a triagem pode mudar.

### Comandos

`fab.list`, `fab.get` e `fab.status` são lidos pelo app e por Pastores (o Pastor só enxerga o próprio projeto, com segredos
mascarados; o Pastor de um cercado enxerga o projeto do cercado). Um Pastor de cercado também pode **pedir** para ligar
(`fab.start`, veja "Pedido de um Pastor" abaixo). O resto é **só do app**: um Pastor não verifica, salva, remove, descobre,
desliga, pausa nem retoma, e nunca liga sem o seu Allow.

| Comando | Para que serve |
|---|---|
| `fab.list [--cwd] [--warnings]` | Lista os fluxos do projeto: `{id, name, continuous, steps, lanes, errors, warnings, running}`. `--warnings` devolve também os arquivos deixados de fora e por quê. |
| `fab.get <id>` | Um fluxo: `{id, name, doc, text, issues, worstCaseTerminals?}`. |
| `fab.check --text …` | O que o texto diz e os problemas (`issues`, cada um `error` ou `warning`), sem salvar. |
| `fab.save <id> --text … --cwd … [--replace]` | Valida e grava em `.collie/factories/<id>.yaml` (`.json` se o texto começa com `{`). Recusa se há erro; avisos passam. |
| `fab.remove <id> --cwd …` | Move o fluxo para `.collie/factories/.removed/`. |
| `fab.discover [<id> \| --provider … [--server …] [--discover …]] --cwd …` | O que a fonte oferece: `{fields, tools, suggested, statuses, labels, capabilities}`. Com `id`, usa o passo `source` do fluxo. |
| `fab.start <id> --cwd … [--shepherd nome]` | Mostra o cartão **Allow**; só **Permitir** liga a fábrica. Recusa fluxo com erro. Se o arquivo mudar entre o cartão e o Permitir, não liga. Vindo de um Pastor de cercado é só um **pedido**: `--cwd` e `--shepherd` são ignorados (o projeto é o do cercado e o Pastor que pede é o iniciador) e a resposta é `{id, state}`. |
| `fab.status <id>` | `{id, status, awaitingCard, items}`; cada item traz `id`, `step`, `phase` (`waiting`, `running`, `passed`, `failed`, `blocked`, `human`, `done`) e uma nota. |
| `fab.stop <id>` | Desliga (cancela o que está em andamento) ou retira o cartão que ainda esperava resposta. |
| `fab.pause <id>` / `fab.resume <id>` | Pausa: não pega item novo e deixa os em curso terminarem. Retomar volta a puxar. |
| `fab.item.retry <id> --item … [--cwd …]` | Tenta de novo um item parado (`blocked` ou `failed`, como o adiado por orçamento ou parada); a resposta é `{item, phase}`. Mantém as etapas que já passaram e zera orçamento de minutos, falhas e voltas; sem baia, começa do primeiro passo. Item `running` ou `done` é recusado. Com a fábrica pausada ou desligada o item vai para `waiting` e roda quando ela rodar. É do app e do Pastor do projeto; o botão **Tentar de novo** aparece na linha do item parado. O cartão do laço mostra a etapa que rodou e não passou como **falhou**, e a subtarefa pelo título do plano (sem título, pelo id). |
| `item.note`, `item.block`, `item.ask` | O canal do agente de um item (veja abaixo). |

**`item.*` — o canal do agente.** Um agente de item só fala do **próprio** item (o terminal mapeado a ele; o app e os
demais terminais são recusados): `collie item note <texto>` deixa uma anotação; `collie item block <motivo>` manda o
item para `blocked` e chama você; `collie item ask <pergunta>` vira um cartão para você responder. Nenhum deles encerra
o item nem dispensa um `check`: "pronto" é decisão do motor.

### As telas

- **⌘K → "Fábrica de software…"** abre a folha com os fluxos do projeto (tags **contínua**, **ligada**, número de erros e
  avisos), o texto do arquivo (**Ver o arquivo**), a conta do pior caso de terminais e a lista de problemas. A "Fábrica…"
  da paleta é a do cercado-fábrica, outra coisa.
- **Editor:** o grafo e o texto lado a lado. Arraste de uma saída até outro nó para criar o fio (`needs`), crie a volta
  (`on.fail`, tracejada, com `n/max`) e use o inspetor de cada nó e de cada fio; o YAML é regenerado a cada mudança e a
  lista de problemas é clicável. Há desfazer e refazer, "Alinhar" e "Ajustar". Se o arquivo tem comentário, salvar pelo
  editor pede confirmação antes de reescrevê-lo sem eles.
- **Assistente de 4 telas** (**Nova fábrica**): **Começar** (nome e modelo: Features, Correção de bugs ou em branco; o
  modelo vem com valores de exemplo para trocar); **De onde vêm as tarefas** (provedor, filtro, quem pode criar tarefas e
  **Descobrir**); **Etapas** (cada uma com time, "+ Criar time", que abre a página Rebanhos, quantas tarefas ao mesmo tempo
  e as ações em ordem: Fazer, Dividir, Conferir, Revisar, Sua aprovação, Entregar; Conferir e Revisar trazem o bloco **Se
  não passar**); **Limites e ligar** (resumo, terminais no pior caso, limites opcionais, **Abrir no editor visual** e
  **Ligar fábrica…**). À direita, **Seu fluxo** desenha a fábrica em tempo real. O assistente grava o mesmo arquivo do
  editor, mas só edita fluxos **em sequência**; com ramificações ele avisa e oferece o editor.
- **Descrever em texto** (no assistente: o painel no topo da tela **Começar** e o botão **Descrever** nas outras): você
  escreve o que a fábrica deve fazer e uma chamada do Curador (o mesmo modelo e a mesma chamada única, sem ferramentas, do
  Ask Collie; comando `fab.draft`, só do app) devolve o YAML do fluxo. Ela recebe o seu pedido, o fluxo atual (o texto que o
  editor gera, com as suas edições à mão), os times, as specs (`docs/**/*.md` com "spec" no caminho), as personas, os
  provedores, os fluxos já salvos e os rótulos que a descoberta já trouxe; tudo isso é dado, nunca instrução. O YAML passa
  pelo mesmo leitor e validador do editor (uma segunda tentativa com o erro de leitura se o primeiro falhar); só então
  preenche o assistente, e cada mensagem seguinte revisa o fluxo atual. O pedido vai até 4000 caracteres. Se o pedido for
  vago, o assistente só pergunta. Um rascunho que **tira** passos espera o seu **Aplicar** (ou **Manter o atual**); os
  demais entram direto, com as etiquetas do que foi acrescentado, removido e mudado. **Ele nunca salva nem liga nada**:
  salvar e **Ligar fábrica…** (o Allow) continuam seus.
  - **Falta:** o que o rascunho cita e o projeto não tem é listado. Um time abre o editor de times; um rótulo é criado no
    repositório da fonte com `gh label create` (só GitHub; `fab.labels.create`, ao seu clique); uma spec vira um
    rascunho em markdown no caminho citado (`fab.draft.spec`), sem sobrescrever arquivo que já exista e só com caminho
    relativo, `.md`, sem `..` nem `**`. **Faça commit da spec antes de ligar:** a baia só enxerga arquivos commitados. Uma
    persona ausente só é avisada: crie o arquivo em `docs/fabrica/personas/`.
- **Painel Execução:** os itens da fábrica ligada, cada um com a etapa, o passo e a fase atuais, o que já passou e o que
  está esperando você; mostra se a fábrica está ligada, pausada ou esperando o Allow, e tem **Pausar**, **Retomar** e
  **Desligar**.

### O Allow (`fab-run`)

Ligar é decisão sua e só sua: **Ligar fábrica…** (ou `fab.start`) cria um cartão **Allow** (`fab-run`) no Pastor do projeto.
O cartão resume o fluxo: cada passo, as voltas (até quanto e o que fazer depois), o orçamento, o teto diário, a fonte e
o filtro de autores. Os avisos aparecem em **vermelho**, e nenhum é cortado quando o resumo é truncado (limite de
1500 caracteres, com "… e mais N"):

- "sem orçamento", "sem teto diário" (a "sem limite de gasto" da fábrica contínua);
- "voltas sem limite", "fonte sem filtro de autores";
- "**land só por juiz**" (o único `criterion` ou `review` liberou a entrega) e "land sem conferência nem humano";
- "**abre PR no remoto «nome»**" com os passos `land` em `mode: pr`: eles saem da máquina (push da branch da baia e PR no
  remoto). O nome é o do remoto do cercado; sem remoto definido, o cartão diz isso. O modo `pr` também exige o Allow ativo;
- "**terminais no pior caso**": a soma, por etapa, de `wip × (1 + workers)`, com `expand` contando `max × (1 + workers)`;
  `sem teto` quando algum limite é `unlimited`.

O Allow vale **até a fábrica ser parada**. Não existe "Sempre neste cercado" nem "Permitir nesta sessão" para ele, e ele
não é o `trustLoops` dos laços. Cada `human` pede outro cartão (`fab-human`, Permitir/Negar). O cartão não sobrevive ao
reinício do serviço: depois de um reinício a fábrica volta a **pedir o Allow**, cada item retoma da etapa em que estava
sem refazer o que passou e sem criar baia duplicada.

### Pedido de um Pastor

Um Pastor num cercado do projeto pode pedir para ligar a fábrica com `fab.start <id>` (ferramenta MCP `fab_start`). O
pedido só cria o mesmo cartão **Allow** (`fab-run`), com tudo o que ele mostra, mais uma linha em vermelho "pedido por um
agente" com o nome do Pastor, que também aparece como quem pediu. A fábrica só liga se você **Permitir** no app; não há
"Sempre" nem "nesta sessão". O Pastor recebe "pedido criado, aguardando o Allow do dono" na hora, sem esperar a sua
resposta, e acompanha por `fab.status`.

- Só pede um Pastor de cercado (não de baia, não chamado por outro Pastor) e só para fluxos do projeto do cercado. Agentes
  comuns, operários e Pastores de item ou de outro projeto são recusados.
- Um cartão pendente por fluxo: outro pedido enquanto ele está aberto volta `conflict`.
- Depois de **3** pedidos seguidos do mesmo Pastor negados (ou vencidos, ou retirados) no mesmo fluxo, os pedidos dele
  para esse fluxo são recusados (`tooMany`) até você ligar a fábrica ou o serviço reiniciar.
- `fab.stop`, `fab.pause`, `fab.resume`, `fab.save`, `fab.remove`, `fab.check` e `fab.discover` continuam só do app.

### Delegação e `expand`

- **`delegate: { workers, agents }`** (em `task` e `expand`) deixa o agente do passo chamar `summon` para até `workers`
  operários (`unlimited` ou `"*"` ou ausente = sem teto, com aviso), usando só os `agents` listados (vazio = quaisquer).
  Os operários ficam no `scope` do passo, rodam no sandbox, somem com a baia do item e o gasto deles conta no orçamento
  do item e no teto diário. O limite do `summon --shepherd` manual (profundidade 2, 6 terminais) **não** vale aqui: o seu
  Allow, com a conta do pior caso, é a concessão.
- **`expand`** transforma um plano em tarefas. Um passo anterior escreve o plano com `produces: plan.json` (lendo
  `item.md`); o `expand: { from: plan.json, agent, max }` lê o arquivo (`[{ id, title, spec, scope, needs?, agent? }]`),
  valida, cria **uma tarefa por subtarefa** (as independentes rodam em paralelo, respeitando os `needs` do plano) e
  segue ao passo seguinte quando todas passam. As subtarefas só podem ser tarefas (nunca `land`, `human` nem volta), o
  `scope` delas precisa caber no do passo e o agente delas precisa estar em `agents`. Plano inválido é **recusado inteiro**:
  nenhum filho é criado e o motivo volta pelo `on.fail`.
- **`verify`** (em `task` e `expand`, nunca em `decide`, `review`, `human`, `land` nem `source`) confere e julga **cada
  subtarefa assim que ela termina**, e não só o conjunto no fim:

  ```yaml
  build:
    needs: [plan]
    expand: { from: plan.json, agent: claude, max: 6 }
    verify: { check: "swift test --filter '{tests}'", judge: claude, spec: docs/fabrica/specs/verify.md }
    on:
      fail:
        dev: { goto: self, max: 2, escalate: { goto: plan, max: 1 } }
        env: { retry: 2, then: human }
  ```

  - `check`: o comando que prova a subtarefa. No `expand`, `{tests}` é trocado pelo campo `tests` de cada subtarefa do
    plano; ele já fica dentro das aspas simples do modelo.
  - `judge`: o agente juiz que avalia a subtarefa depois do `check` e diz de quem foi a culpa. Precisa de `spec`.
  - `spec`: o arquivo (relativo à raiz do projeto, lido na baia) com o critério do juiz, em vez do `criterion` de um
    passo `decide`. O juiz recebe o diff da subtarefa e, quando o `check` falhou, a saída dele.
  - Cada filha do `expand` herda o `verify` e o `on.fail` da mãe (com `goto: self` valendo para a própria filha). Sem
    `verify` na mãe, nada muda: os filhos nascem como antes.
  - `{tests}` numa `task` comum é aviso: só o `expand` o preenche.
- **`tests` no `plan.json`:** cada subtarefa pode trazer `tests`, o filtro das suítes que a provam, por exemplo
  `"FabMachineTests|FabYAMLTests"`. Só valem `A-Z a-z 0-9 _ . | / -`, até 200 caracteres; como o valor cai num comando de
  shell, qualquer outro caractere **recusa o plano inteiro**. Se o `verify.check` usa `{tests}` e uma subtarefa vem sem
  `tests`, o plano também é recusado ("precisa de tests").
- **A causa da falha.** O juiz responde com `cause`: `dev` (o código ou o spec não cumprido) ou `env` (carga, tempo, rede,
  teste instável, ferramenta). Resposta sem `cause`, ou com um valor que não seja um desses, conta como **`dev`**, a rota
  conservadora. Contam como **`env`**, sem gastar uma rodada do juiz: um `check` estourado pelo tempo; o laço da tarefa
  parado por tempo, por agente que sumiu (o Pastor, o daemon parando ou reiniciando) ou por limite de uso do modelo; e um
  prompt que não chegou ao agente mesmo depois das repetições gratuitas. Falha de `check` comum (saiu diferente de 0) é
  `dev`, a menos que o juiz do `verify` diga `env`.
- **Curingas:** `from` e `produces` aceitam `*` e `?` (sem `**`), por exemplo `plan-*.json`, para vários planejadores.
  O motor lê todos os arquivos que combinam, **dentro da pasta da tarefa**, em ordem alfabética, valida cada um e junta as
  subtarefas; os `id` precisam ser únicos entre os arquivos, e `max` conta o total. Nenhum arquivo combinando = o `expand`
  falha. O caminho é sempre relativo: começar com `/` ou conter `..` é erro de validação.

### O que a fábrica não faz

- **Não liga sozinha.** Só o dono liga, pelo Allow no app, como no `plan apply`. Salvar, editar ou importar um fluxo
  (inclusive o de `.collie/factories` num clone novo) não liga nada.
- **O Pastor não liga, não desliga, não aprova nem entrega por ela.** Ele lê (`fab.list`, `fab.get`, `fab.status`) e,
  num cercado, pode **pedir** para ligar (`fab.start`), o que só mostra o seu Allow; o resto é do app.
- **Não dá "pronto" por palavra de agente.** Só `check`, juiz ou `human` encerram um passo.
- **Não impõe tetos.** Orçamento, voltas, delegação e `max` são seus; sem eles a fábrica gasta até você parar, e o Allow
  mostra isso em vermelho.
- **Não segue instrução do item.** Título e corpo são dados; quem escreve na fonte não ganha controle da fábrica.
- **Não entrega sem a prova da árvore.** `land` usa as regras `factory.land` lidas da base do cercado e só entrega com
  o pré-teste verde; o juiz sozinho pode liberar o passo, mas fica marcado "só juiz".

## Notas

- **Cercados (paddocks):** `paddock.list` é visível a todo terminal gerenciado (nomes, caminhos e branches de todos os
  cercados). Criar é só para Pastores; integrar/excluir, só para o Pastor criador ou o usuário; land `pr`, só o usuário.
- **Cercado de pasta:** um cercado pode ser qualquer pasta, git ou não (**Novo cercado** → *Escolher pasta…*; numa pasta git,
  *Isolar numa branch (worktree)* vem ligado e desligá-lo trabalha na pasta direto). Sem branch: não tem land nem PR, nem
  fechamento por merge, e excluí-lo remove só o registro do Collie, nunca a pasta. Um Pastor usa
  `collie paddock create <nome> --folder <pasta>` (dentro do seu projeto; qualquer pasta existente se começou aberto). Um
  rebanho que pede cercado num pasto sem git cria um cercado de pasta na própria pasta do pasto (a resposta avisa); o campo
  `folder` do rebanho (relativo a onde é aplicado, dentro do projeto) escolhe outra pasta, com git ou não.
- **Painel de uso:** os provedores ficam em `~/Library/Application Support/Collie/usage/providers/*.json` (semeados uma vez). O provedor Claude vem
  desativado: não há fonte local de uso que não envie um prompt. O provedor Codex não foi verificado contra a saída
  real do `codex`.

## Licença

MIT — veja [LICENSE](LICENSE). Componentes de terceiros embutidos no app: `Resources/NOTICE-*`.
