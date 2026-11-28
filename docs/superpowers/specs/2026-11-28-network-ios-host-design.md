# Rede do Collie: simulador iOS e rede do computador (design)

Estado: aprovada pelo dono em 2026-11-28 (ver seção 9). Estende `2026-11-15-network-mapping-design.md` e `2026-11-17-network-upstream-trust-design.md`; **não** troca o que existe para emulador Android. Código atual: `Sources/CollieDaemonKit/Network/` (`NetworkService`, `DeviceNetworkSetup`, `MitmProcess`, `RuleStore`, `NetworkCommands`) e `Sources/CollieNetwork/` (`Flow`, `FlowStore`, `MapRule`, `AddonScript`).

## Objetivo
Capturar, mapear localmente e mockar chamadas HTTP(S) de **(1)** simuladores iOS, **(2)** terminais do Collie (dev servers, testes, CLIs que o agente roda) e **(3)** o computador inteiro (apps, navegador), com o mesmo painel, as mesmas regras (`MapRule`) e os mesmos comandos `network.*` que o emulador Android já tem.

## Estado atual (o que não muda)
- Um `mitmdump` por sessão (`serial`), `127.0.0.1`, porta efêmera, HTTP/2 desligado, addon imprime um JSON por fluxo; corpo nunca vai em evento.
- Sessão = `serial` de emulador (`guardEmulator` recusa o resto). O `adb reverse` faz todo aparelho chegar como 127.0.0.1, por isso um proxy por aparelho.
- Regras `MapRule` (`match` método/host/path/query; ação `local(status, headers, bodyB64)` ou `drop`; `delayMs`), arquivo `{"v":1,"rules":[…]}` lido pelo addon, primeira habilitada vence.
- Poller reconcilia sessões e desfaz o que um daemon que caiu deixou; `stop()` solta todos os aparelhos.

## Decisão central: alvo (`NetTarget`) em vez de `serial`
A sessão passa a ser chaveada por um **id de alvo** (string estável), com o `serial` atual como caso particular:

| alvo | id | como o tráfego chega ao proxy | atribuição |
|---|---|---|---|
| emulador Android | `emulator-5554` (igual hoje) | `adb reverse` + `http_proxy` do aparelho | por aparelho |
| simulador iOS | `sim:<UDID>` | proxy do sistema do Mac (o simulador usa a rede do Mac) | ver "limite do simulador" |
| terminal do Collie | `term:<terminalId>` | variáveis de ambiente no spawn | exata, por terminal |
| computador (sistema) | `host` | proxy do sistema (`networksetup`) | por host de destino (allowlist) |

Compatibilidade: ids sem prefixo continuam sendo emuladores; `Flow.serial` vira alias de `Flow.target` na leitura (campo novo opcional, decode leniente; um alvo desconhecido de um build mais novo nunca derruba o painel). Comandos `network.*` ganham `--target <id>`; `--serial` segue aceito.

## 1. Simulador iOS
- **Proxy:** o simulador não tem proxy próprio; usa o do Mac. Attach = ligar o proxy HTTP e HTTPS do **serviço de rede ativo** (`networksetup -setwebproxy/-setsecurewebproxy <serviço> 127.0.0.1 <porta>`), guardando o valor anterior (estado em arquivo de estágio como o `NetShell.stage`) para desfazer.
- **CA:** `xcrun simctl keychain <UDID> add-root-cert <ca.pem>` confia na CA do mitm só naquele simulador (nada no keychain do Mac). Idempotente; `detach` não precisa remover (a CA é do Collie e o simulador é descartável), mas `network.detach --purge` remove com `simctl keychain … reset` quando o dono pedir.
- **Limite do simulador (honesto):** com o proxy do sistema, **todos** os simuladores booted e o resto do Mac passam pelo mesmo proxy; não há como separar por cliente (todos são 127.0.0.1). Regra v1: `attach sim:<UDID>` recusa se houver mais de um simulador `Booted`, a menos que o dono passe `--all-sims` (sessão `sim:*`, fluxos sem atribuição por simulador). O proxy do sistema, quando é ele que atende o simulador, só aceita hosts da allowlist (seção 3) para não interceptar o resto do Mac.
- **Apps que ignoram o proxy do sistema** (sockets crus, alguns SDKs) não aparecem; `network.status` diz "só tráfego que respeita o proxy do sistema".
- Reconciliação: ao iniciar o daemon e a cada poll, se o proxy do sistema aponta para uma porta nossa sem sessão viva, desfaz (o Mac não pode ficar com proxy morto).

## 2. Terminais do Collie (`term:<id>`)
O caminho mais preciso e **sem mexer na máquina**: o processo do terminal já nasce pelo daemon.
- `summon … --net` (ou `network.attach --target term:<id>` para um terminal ainda não iniciado) sobe o proxy da sessão e injeta no **ambiente do terminal**: `HTTP_PROXY`/`HTTPS_PROXY`/`ALL_PROXY` (e minúsculas), `NO_PROXY=localhost,127.0.0.1`, e a CA por `SSL_CERT_FILE`, `NODE_EXTRA_CA_CERTS`, `REQUESTS_CA_BUNDLE`, `CURL_CA_BUNDLE`, `GIT_SSL_CAINFO`. Não muda sistema nem keychain.
- Um terminal em execução não troca o ambiente: o comando diz isso e sugere reiniciar o terminal (nunca reinicia sozinho).
- Cobre dev server local, `curl`, `npm`, `pip`, testes, e o app web que o agente roda. Não cobre app que ignora variáveis (alguns binários, Java sem flags): documentado.
- Se o terminal fecha, a sessão `term:` fecha e o proxy morre (sem poller de limpeza de aparelho).

## 3. Computador inteiro (`host`) — o modo perigoso
Proxy do sistema para todos os apps que o respeitam (Safari/Chrome, Electron, `URLSession`). Tudo que passa vê senha e token de qualquer app, então:
- **Só o dono, pelo app** (`admin.network.attach-host`); nunca por terminal de agente nem MCP (`shepherdOnly: true, exposedToMCP: false`, como `admin.andar.land`).
- **Allowlist obrigatória** (`--only api.exemplo.com,*.exemplo.dev`): o mitmdump roda com `allow_hosts` (só esses hosts são interceptados) e **tudo o mais é túnel TCP sem abrir TLS**; fluxos de outros hosts nem são registrados. Sem allowlist o comando recusa. (A confirmar no spike: nome exato da opção e que o túnel não grava nada.)
- **Confiança na CA:** a CA entra no keychain do **usuário** com confirmação do macOS (o Collie não contorna o prompt) e fica com escopo SSL; o painel mostra "CA do Collie confiada" e um botão remover. Nunca no keychain do sistema.
- **Banner persistente** no app enquanto `host` estiver ligado, com botão "desligar" e contagem de fluxos; desligar desfaz proxy e (opcional) remove a CA.
- **Nunca deixa o Mac sem rede:** estágio do valor anterior do proxy, reconcile no início do daemon, `stop()` desfaz, e um watchdog: se o mitmdump morre, o proxy do sistema é desligado antes de tentar reiniciar (o restart religa).
- Fora do v1: captura por app (`mitmdump --mode local:<app>`, extensão de rede do macOS) e interceptação de tráfego não HTTP. Ficam como etapa 2 se o dono precisar de CLIs que ignoram variáveis sem usar `--net`.

## 4. Mapear local e mockar (para todos os alvos)
O `MapRule` atual já faz mapa local e mock de resposta. Acréscimos, todos opcionais e retrocompatíveis:
- **Escopo da regra:** `target` opcional (`emulator-…`, `sim:…`, `term:…`, `host`, ou vazio = qualquer sessão). Regra sem `target` vale em todas as sessões ativas.
- **Mapa remoto** (`Action.remote(scheme?, host?, port?, pathPrefix?)`): reescreve o destino (ex.: `api.prod.com` → `localhost:3000`) mantendo método, corpo e headers; o upstream passa pela confiança já existente (`UpstreamTrust`).
- **Mapa local de arquivo:** `local` com `--file <caminho>` (corpo vem do arquivo no momento do `rule-add`, copiado para o store, teto `maxBody` atual; nunca lê o arquivo na hora da requisição).
- **Falha injetada:** `delay` já existe; somar `status` de erro e `drop` por probabilidade fica de fora (YAGNI).
- Limites existentes (`maxRules` 100, `maxBody` 5 MiB, `maxFile` 20 MiB) valem para tudo.

## 5. Comandos e UI
- `network.attach|detach|status|list|get|curl|clear|rule-*` ganham `--target`; `network.targets` lista o que dá para ligar agora (emuladores online, simuladores booted, terminais vivos, `host`) e o estado de cada um.
- `admin.network.attach-host|detach-host` (só app).
- Painel de rede: seletor de alvo (chips) e coluna "alvo"; fluxos do `host` e do simulador mostram o host de destino em destaque; banner do modo `host`.
- Eventos `network.flow` carregam `target`; nunca corpo.

## 6. Segurança
- Tudo em loopback; sem escuta externa. CA e chave em `confdir` 0700 (como hoje).
- Corpos e headers com segredo ficam no `FlowStore` em memória/limite atual; `host` e simulador exigem **opt-in explícito** e allowlist; agente de terminal nunca liga `host`.
- Agente só vê fluxos do próprio alvo (`term:<id>` do seu terminal); `host` e simulador são do dono (consulta por terminal só com `access.request`).
- `network.rule-*` de agente só em alvos que ele possui.
- A tabela de `protect`/sandbox não muda: o proxy não é fronteira de proteção.

## 7. Riscos
- Proxy do sistema esquecido ligado (mitigado: reconcile, watchdog, banner, `stop()`).
- Apps com *certificate pinning* não abrem no iOS nem no host: documentar; não há como contornar sem mexer no app.
- Simulador iOS + Mac compartilhando o proxy: cobertura por allowlist; sem atribuição por simulador no v1.
- Prompt de confiança do keychain pode ser negado: o comando devolve `unavailable` com o passo, sem tentar de novo em laço.
- `networksetup` pode exigir autorização do usuário em alguns Macs gerenciados: erro claro, nada pela metade (desfaz o que ligou).

## 8. Entrega em etapas (cada uma vira tarefa do laço, com check que começa vermelho)
- **n1 — alvo no lugar do serial:** `NetTarget`, `Flow.target`, `--target`, `network.targets`; emulador intacto (todos os testes atuais passam).
- **n2 — simulador iOS:** attach/detach/reconcile com `networksetup` + `simctl keychain`, recusa com 2+ simuladores, estágio e desfazer; **costuras injetáveis** para `networksetup`/`simctl` (testes sem tocar o Mac).
- **n3 — terminais `term:`:** injeção de ambiente no spawn, `summon --net`, fechamento de sessão com o terminal, **comandos `network.*` e regras abertos ao agente no próprio terminal (seção 10), com dono por regra e MCP**.
- **n4 — mapa remoto e escopo de regra por alvo.**
- **n5 — modo `host`:** allowlist obrigatória, `allow_hosts`, CA no keychain do usuário, admin-only, watchdog e banner (a mais arriscada; revisão com personas de segurança e concorrência; verificação manual do dono antes do merge).
- **n6 — painel:** seletor de alvo, coluna e banner; `i18n` por `tr(pt, en)`; documentação.
- **Spike antes da n2/n5 (1 sessão curta):** confirmar à mão `simctl keychain add-root-cert`, `networksetup -setsecurewebproxy`, a opção `allow_hosts` do mitmdump instalado e o que `--mode local` exigiria; resultado em `scripts/spike/network/`.

## 9. Decisões do dono (2026-11-28)
1. `--all-sims` aceito no v1 (sem atribuição por simulador).
2. O modo `host` entra (n5), com CA no keychain do usuário (prompt do macOS) e allowlist obrigatória.
3. Mock e captura nos terminais do Collie aceitos, **e os agentes devem poder usar o interceptador** (seção 10).

## 10. Agentes usam o interceptador (para mocks)
- **No próprio terminal (`term:<seu id>`), sem pedir (e sem painel de rede aberto):** `network.attach|detach|status|list|get|curl|clear` e `network.rule-add|rule-list|rule-enable|rule-disable|rule-remove|rule-clear`, por CLI e por MCP. Caso de uso: o agente faz a API devolver 500, resposta lenta (`delayMs`) ou um corpo específico e vê como o app trata; depois limpa.
- **Aprovação:** hoje a regra de um terminal nasce **desligada** e só o cartão do dono a liga (`networkRuleCommand`, `approveRule`). Mantém para emulador, simulador e `host`. Para regras cujo `target` é o **próprio** `term:<id>` (só afetam o processo do agente), nascem **ligadas**, sem cartão; o leash de "painel de rede alcançável" não vale para o próprio `term:`.
- **Regras do agente têm dono:** cada regra guarda `owner` (terminal); o agente só lista, altera e remove as suas; as regras morrem com o terminal (sem lixo para a próxima sessão). Teto menor por terminal (`maxRules` 20).
- **Emulador e simulador:** só com `access.request` ao dono (tocam uma máquina ou aparelho compartilhado); com `--all-sims` ou `host`, só o dono.
- **`host`:** nunca por agente (admin do app), mas o agente pode **ler** os fluxos de `host` com `access.request`.
- **Corpo e segredo:** o agente vê o corpo dos fluxos do próprio terminal (é o tráfego dele); o mascaramento de headers sensíveis (`Authorization`, `Cookie`) que o painel já tem vale também na resposta ao agente, com `--reveal` só para o próprio terminal.
- **Ensino:** o texto de orientação injetado nos agentes ganha uma linha curta ("`collie network rule-add` para mockar uma chamada do seu servidor/app") só quando o terminal foi summonado com `--net`.
- **Tarefa de entrega:** n3 inclui o escopo por dono e o MCP; um teste prova que o agente A não vê nem altera regras e fluxos do agente B.

## Fora do escopo
Dispositivo iOS físico, Android físico, captura não HTTP, WebSocket/gRPC com decodificação, e `mode local` por app (etapa 2).

## Spike já feito (2026-11-28)
`mitmdump 12.3.1` (`/opt/homebrew/bin/mitmdump`) tem as opções `allow_hosts` e `ignore_hosts`; `xcrun simctl keychain <device> add-root-cert [path]` existe; `networksetup -listallnetworkservices` lista `Wi-Fi`. Ainda a confirmar à mão pelo dono antes da n2/n5: que `-setsecurewebproxy` pede autorização no seu Mac e que `allow_hosts` deixa os outros hosts como túnel sem gravar fluxo (roteiro em `scripts/spike/network/README.md`, a ser acrescentado pela n2).
