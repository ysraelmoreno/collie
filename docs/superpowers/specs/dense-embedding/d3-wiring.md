# d3: o daemon usa o embedder denso

Regras: `common.md`. Desenho: §2, §3 e §8. Depende de d1 e d2.

## O que muda

1. **Um embedder que troca** (`SwitchingEmbedder`, em `Sources/CollieDaemonKit/MemoryEngine/Dense/`), no lugar do
   `config.embedder` que o roteador entrega ao `MemoryService`. Com `dense` desligado, ou ligado mas o modelo ainda não
   carregou, chama o embedder de base (o `NLMemoryEmbedder` de hoje, ou o que o teste injetou). Com `dense` ligado e o
   modelo carregado, chama `DenseModel.embed` e devolve `(lang: "dense", vector)`. A troca vale na hora, sem reiniciar.
2. **Carga em segundo plano.** Ligar (`enable on`) e subir o daemon com `dense` ligado disparam uma carga numa tarefa
   separada; `embed` **nunca** carrega nem espera: sem modelo pronto, devolve o do embedder de base ou `nil`. A carga faz
   uma consulta de aquecimento antes de se declarar pronta. Falha de carga (modelo corrompido, sem GPU) vira um motivo em
   `status` (`error`) e o daemon segue com o de base.
3. **Vetores refeitos em lotes.** Hoje o índice só preenche memórias sem linha em `vecs`. Com o embedder denso ativo, as
   linhas que não são `dense` (inclusive as `-` de "ninguém embedou") são refeitas em lotes pequenos, fora da fila das
   memórias, como o preenchimento de hoje; ao desligar, as linhas `dense` voltam ao de base. Um registro mudado perde a
   linha e é refeito, como já é. Nunca misture tamanhos: o `denseHits` já ignora vetores de outra dimensão.
4. **`memory.engine dense status`** ganha: `loaded` (bool), `error` (string ou ausente), e `vectors`
   (`{dense: n, other: n, missing: n}`), para o dono ver o progresso.
5. **Injeção para teste:** `DaemonConfig.denseLoader: (@Sendable (URL) throws -> DenseModel)?`; `nil` usa
   `DenseModel.load(from:)`. Os testes instalam um arquivo de mentira (como o do aceite de d1) e injetam um `DenseModel`
   com tokenizador e backend falsos.
6. O motor atual (`MemoryIndex.search`) trata vetores `dense` como de uma língua que só reordena (como `pt`), nunca sozinho:
   confirme em `MemoryIndex` e cubra com um teste.

## Testes (`DenseWiringTests`, ao menos 8)

- desligado, o embedder é o de base e os vetores guardados são os dele (o daemon se comporta como antes);
- ligado com o modelo carregado, uma memória nova ganha vetor `dense` de 768 valores;
- as linhas antigas (`pt`/`en`/`-`) viram `dense` depois do preenchimento, e voltam ao desligar (espere por um portão do
  preenchimento, não por tempo; existe um padrão parecido em `MemoryService` para o preenchimento de hoje);
- enquanto a carga está presa num portão, `embed` responde na hora com o de base e `recall` não espera;
- falha de carga: `status` mostra `error`, `embed` segue com o de base;
- subir o daemon com `dense` ligado e o modelo instalado dispara a carga;
- com o `denseLoader` falso devolvendo vetores `dense`, `memory.engine recall` no momento `start` passa a calar um pedido
  sem relação (o que `denseHits` faz) e a trazer o parecido em significado, sem palavra em comum;
- vetor `dense` não é usado sozinho pela busca atual.

Aceite: `DenseWiringTests` e `MemoryEngine` passam; `DenseModelStoreTests` continuam passando.
