# d1: pasta de modelos e `memory.engine dense`

Regras: `common.md`. Desenho: §5 e §6. Sem dependência de d2 (nada de Core ML aqui).

O aceite está escrito e congelado: `Tests/CollieDaemonKitTests/DenseModelStoreAcceptanceTests.swift`
(`DenseModelStoreTests`). Faça-o passar sem mudá-lo, e escreva os testes próprios pedidos abaixo.

## Comandos (`memory.engine`, só admin; `action` = `dense`, `op` escolhe a operação)

| `op` | argumentos | resposta |
|---|---|---|
| `status` | | `{model, installed, enabled, state, bytes?}`; `state` = `absent` \| `installed` \| `corrupt` |
| `install` | `from` (caminho do arquivo) e `sha256` (64 hex); sem `from`, o download fixado | `{installed: true, model, bytes}` |
| `remove` | | o `status` depois de apagar; desliga |
| `enable` | `value` = `on` \| `off` | `{enabled}`; `on` sem modelo instalado é `invalidArgs` |

`model` é o id fixo `granite-278m-multilingual-coreml-fp16` (constante em `DenseModel`). `enabled` vem de
`preferences.json` (`CollieSettings.denseEmbedding`, uma string `on`; ausente = desligado, como `memoryEngine`).

## Arquivo (tar.gz) e pasta

O arquivo é um `tar.gz` com, na raiz: `model.mlpackage/` (pasta não vazia), `tokenizer/tokenizer.json`,
`tokenizer/config.json`; outros arquivos comuns são aceitos (`tokenizer/tokenizer_config.json`, `LICENSE`, `NOTICE`).
Instalado em `<raiz>/models/dense/<sha256>/` (pasta 0700), com `<raiz>/models/dense/current.json` = `{"sha256": "..."}`
escrito de uma vez (arquivo temporário e `rename`). `corrupt`: `current.json` aponta para uma pasta que falta ou sem os
arquivos exigidos.

## Instalação

1. O SHA-256 do arquivo é calculado em fluxo (nunca carregue 400 MB na memória) e tem de ser igual a `sha256`. No
   download, igual ao fixado em `DenseModel.download` (`url`, `sha256`, `bytes`). **Esse valor fixado é `nil` por ora**
   (ainda não há asset publicado): `install` sem `from` responde com erro dizendo para usar `from`.
2. A lista do arquivo (`tar -tzvf`) é conferida **antes** de extrair: só arquivos comuns e pastas; recusa caminho absoluto,
   qualquer componente `..`, link simbólico ou físico, nome com byte de controle, e total maior que `DenseModel.maxBytes`
   (2 GB).
3. Extrai (`/usr/bin/tar -xzf`) para `<raiz>/models/dense/.tmp-<uuid>/`, confere o layout, renomeia para `<sha256>/`,
   troca `current.json`, e só então apaga a pasta da versão anterior. Qualquer erro apaga a `.tmp-` e deixa o que estava
   antes funcionando.
4. Duas instalações ao mesmo tempo não se pisam (uma espera a outra).
5. O download usa `DenseDownloader` (protocolo; padrão com `URLSession`, arquivo temporário, só `https`); só roda quando
   o dono chama `install`. Nenhuma outra parte do daemon baixa nada.

## Testes próprios (`DenseModelStoreExtraTests`, ao menos 3)

- um arquivo com entrada `..` é recusado e nada fica no disco;
- um link físico é recusado;
- o download com um `DenseDownloader` falso: baixa para um arquivo, confere o SHA fixado (passe o valor fixado por uma
  injeção para o teste) e instala; SHA diferente não instala.

Aceite: `DenseModelStoreTests` (10, congelados) e `DenseModelStoreExtraTests` passam.
