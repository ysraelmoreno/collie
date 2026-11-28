# Rede: alvos, mocks e como desfazer

O painel **Rede** (`NetworkPanel`) e os comandos `collie network …` capturam HTTP(S) por um `mitmdump` local
(`127.0.0.1`, porta efêmera, um por sessão). Cada sessão tem um **alvo** (`NetTarget`). O painel mostra os alvos em
chips (vindos de `network.targets`), com o estado escrito ("capturando", "disponível", "indisponível") e, quando
indisponível, o passo para liberar. O chip "Todos" junta os fluxos de todas as sessões; a coluna "Alvo" aparece
quando há duas ou mais sessões. Design: `docs/superpowers/specs/2026-11-28-network-ios-host-design.md`.

## Alvos

| alvo | id | como o tráfego chega | quem liga | cobre | não cobre |
|---|---|---|---|---|---|
| emulador Android | `emulator-5554` | `adb reverse` + proxy do aparelho, CA do Collie no aparelho | dono (painel) ou agente com `access.request` | apps que respeitam o proxy do Android e confiam na CA de usuário | apps com *certificate pinning*; apps que ignoram o proxy |
| simulador iOS | `sim:<UDID>` (`sim:*` com `--all-sims`) | proxy do sistema do Mac (`networksetup`) + `simctl keychain add-root-cert` | dono | `URLSession` e o que respeita o proxy do sistema | pinning; sockets crus e SDKs que ignoram o proxy; separar dois simuladores (um por vez, ou `--all-sims` sem atribuição) |
| terminal do Collie | `term:<id>` | variáveis no ambiente do terminal (`HTTP_PROXY`, `HTTPS_PROXY`, `SSL_CERT_FILE`, `NODE_EXTRA_CA_CERTS`, …) | `summon --net`; o próprio agente | `curl`, `npm`, `pip`, Node, Python, git, dev servers | binários que ignoram essas variáveis (Java sem flags, alguns Go); um terminal já aberto (reinicie com `--net`) |
| Mac inteiro | `host` | proxy do sistema, só para os hosts da allowlist | **só o dono, pelo app** (`admin.network.attach-host --only …`) | navegadores, Electron, `URLSession`, nos hosts permitidos | pinning; apps que ignoram o proxy; qualquer host fora da allowlist (passa como túnel, sem abrir TLS e sem gravar) |

## Segurança do modo `host`

- Tudo que passa pelo proxy expõe senha e token do app que fez a chamada. Por isso o modo `host` é só do dono, pelo
  app; terminal e MCP nunca ligam, leem nem mockam `host` (para ler, `access.request` ao dono).
- A allowlist é obrigatória: o `mitmdump` roda com `allow_hosts`, e o que não está na lista é túnel TCP.
- A CA do Collie entra só no keychain de login do usuário, com escopo SSL, e o macOS pede confirmação (o Collie não
  contorna o pedido). Se o pedido for negado, a captura não liga e o painel mostra o passo: aceite o pedido e ligue de
  novo.
- Enquanto `host` estiver ligado, o painel mostra um **banner vermelho persistente** ("Interceptando o Mac inteiro"),
  com os hosts permitidos, a contagem de fluxos e os botões "Desligar" e "Desligar e remover CA".
- O Mac nunca fica com proxy morto: o valor anterior fica num arquivo de estágio, o daemon desfaz ao iniciar e no
  `stop()`, e o proxy do sistema é desligado se o `mitmdump` cair.

## Mockar pelo agente

1. `summon <nome> --net` inicia o terminal com o proxy no ambiente dele (alvo `term:<id>`). Nada muda no Mac nem no
   keychain.
2. No próprio terminal, o agente usa `collie network list`, `get`, `curl` e cria regras sem pedir:
   - `collie network rule-add --path /v1/items --status 500` (erro);
   - `collie network rule-add --host api.example.com --delay 3000 --status 200 --body-file resp.json` (resposta lenta
     de um arquivo, lido uma vez e copiado para o store, até 5 MiB);
   - `collie network rule-add --host api.prod.com --remote http://localhost:3000` (mapa remoto: a requisição vai
     como está para o outro destino).
3. As regras do agente têm dono (o terminal), valem só para a sessão dele e somem quando o terminal fecha.
4. Regra de um terminal para outro alvo (emulador, simulador) nasce desligada; só o cartão do dono a liga. A lista de
   regras do painel mostra alvo, dono, tipo de ação (`local`, `remote`, `drop`) e quem aprovou.

No painel, "Mapear" num fluxo abre o formulário: alvo (preenchido com o do fluxo, vazio para emulador como antes),
mapa remoto, status, headers, corpo ou "Escolher arquivo…".

## Desfazer à mão

Se o Collie caiu e o Mac ficou com proxy (o daemon desfaz ao reabrir, mas para fazer já):

```sh
networksetup -listallnetworkservices                 # o serviço ativo, ex.: Wi-Fi
networksetup -getwebproxy Wi-Fi                      # confira se aponta para 127.0.0.1
networksetup -setwebproxystate Wi-Fi off
networksetup -setsecurewebproxystate Wi-Fi off
```

Remover a confiança da CA do Collie do keychain de login (o painel faz o mesmo em "Desligar e remover CA"):

```sh
security remove-trusted-cert ~/Library/Application\ Support/Collie/network/mitm/mitmproxy-ca-cert.pem
# e, se quiser apagar o certificado também: Acesso às Chaves > login > Certificados > "mitmproxy" > Apagar
```

Simulador iOS: `xcrun simctl keychain <UDID> reset` remove a CA dele (ou `collie network detach --target sim:<UDID>
--purge`). Emulador Android: `collie network detach --serial emulator-5554` restaura o proxy do aparelho; à mão,
`adb -s emulator-5554 shell settings put global http_proxy :0`.
