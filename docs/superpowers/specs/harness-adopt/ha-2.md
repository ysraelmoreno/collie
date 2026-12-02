# ha-2: a harness em vigor e a do worktree (HEAD commitado): sem pin, sem adocao

Decisao do dono (2026-11-30): "eu quero que nao exista mais a necessidade de adopt, o Collie precisa ler do repositorio ... o que esta na worktree". Hoje a hb1 fixa uma base por paddock/baia/repo (`HarnessPin`, arquivos em `<daemon>/harness-pins/`) e **ignora um HEAD mais frouxo** ate o dono rodar `harness.adopt` (comando so do app que nenhuma tela chama): a trava deixou o dono sem saida e o Stop hook reclamando sem parar. Passa a valer **o `collie-work.json` commitado no HEAD do worktree do terminal** (da baia, para um terminal de baia; do paddock, para os outros), lido a cada checagem, sem estado guardado.

Consequencia aceita pelo dono: um agente que **commita** uma harness mais frouxa a afrouxa; o freio que sobra e o commit visivel (diff, revisao por personas, revisao do dono antes do push; mais tarde a protecao da `main` com PR). Nao reimplemente a hb1 por outro caminho.

Sem relogio real nem sleep; so `swift test --filter` por nome. **Nao rode `SandboxGrantTests`, `SandboxProfileTests` nem a suite inteira.** Check: `scripts/check-harness-adopt.sh ha-2` (nao o altere). O laco preenche so `## Resultado`. Confira o codigo citado; se algo nao bater, pare e escreva em `## Resultado` o que viu. O `harness.adopt`, os arquivos de pin e as mensagens ficam para a `ha-3`: aqui so se muda **o que vale**.

## O que construir (Sources/CollieDaemonKit)
- `HarnessPin.effective(...)` (HarnessPin.swift ~:67) deixa de consultar o pin: devolve **sempre a leitura do HEAD** (`loaded`, `sha`, sem `save`). Remova o ramo `.pinned`/`looser` do que chega ao chamador (a `HarnessHook.Loaded.pinned` pode ficar ate a `ha-3` se outro codigo a usa).
- `harnessLoaded` (~:92) le o HEAD do **worktree do terminal** (`harnessHead(root:)` ja faz isso por `root`) e **nao** le, semeia nem grava pin (nem o da baia, nem o do paddock, nem o do repo): `seedBayPin`, `seedHarnessPin`, `dropBayPin` viram no-ops chamados ou sao removidos dos chamadores em `PaddockCommands`/`BayLand`.
- `harnessProtectChanged` (HarnessProtect.swift ~:147): o baseline dos arquivos protegidos passa a ser **os blobs do HEAD commitado** (`HarnessProtect.blobs(at: <sha do HEAD>, config:, git:)`), nao os do pin. Um arquivo protegido **modificado no working tree em relacao ao HEAD** continua sendo "arquivo protegido alterado"; um que foi **commitado** nao e mais alteracao. Mantenha `accepted` (ponta do ramo base e merge-base) como esta. A mensagem de restauracao passa a dizer `git checkout HEAD -- <arquivo>` (nao `<base>`) e **sem** "ou peca ao dono"; `baseMovedMessage` deixa de ser emitida (nao ha base para mover).
- `BayLand.swift` (~:77) e `FactoryBaitRun.swift` (~:119): onde leem a base do pin, passam a ler o HEAD. **Regra deliberada para a aterrissagem:** o portao de land de uma baia usa a harness do **paddock de destino** (o HEAD dele), nunca a da propria baia, para uma baia nao afrouxar a regra que a julga. O bait run copia o HEAD do paddock.
- Um HEAD sem `harness` = sem harness (nenhuma regra, nenhum aviso): nao ha mais "mais frouxo e ignorado".

## Criterios de aceite (suite `HarnessHeadSourceTests`, pelo menos 10 testes; ajuste so os testes antigos que testavam o pin e que agora contradizem a spec, listando-os em `## Resultado`)
- Um HEAD com harness vale; trocar o HEAD para uma harness **mais frouxa** vale na hora (nao e ignorada); um HEAD sem harness desliga as regras.
- Terminal de **baia** le o HEAD da baia; terminal de paddock le o do paddock; duas leituras seguidas dao o mesmo resultado sem criar nenhum arquivo em `harness-pins/`.
- Protegidos: um arquivo protegido alterado no working tree acusa; o mesmo arquivo **commitado** nao acusa; a mensagem cita `git checkout HEAD -- <arquivo>`.
- Land: uma baia que afrouxa a propria `collie-work.json` e tenta aterrissar e julgada pela harness do paddock de destino (a regra mais rigida vale).
- Nenhuma escrita em `harness-pins/` em nenhum dos caminhos acima; `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam; nenhum `Task.sleep`/`waitFor(`/`sleep` novo (a catraca barra).

## Resultado
(o laco preenche)
