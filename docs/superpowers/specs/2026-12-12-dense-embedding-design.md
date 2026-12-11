# Vetores de significado no motor de memória (granite, Core ML)

Data: 2026-12-12. Estado: proposta para aprovação do dono. Parte do motor de memória
(`2026-12-11-memory-engine-design.md`, §10).

## 1. Por quê

O motor novo já sabe julgar por significado quando o embedder entrega vetores `dense` (`MemoryRecall.denseHits`,
commit `ac519337`). Nos 30 casos reais (1 156 memórias), com os vetores do granite calculados à parte, isso levou o
silêncio de 1/10 para 9/10 e a precisão de 0,168 para 0,388, com a cobertura de hoje (11/28) e 1 021 bytes por pedido
(contra 1 682). **Em produção isso dorme:** o embedder do daemon é o `NLEmbedding`, que o motor ignora de propósito (em
português mediu como ruído, estudo mq-0b). Falta pôr o granite dentro do Collie.

## 2. O que é, e o que não é

**Objetivo.** O dono liga os vetores de significado com um comando; o daemon carrega o modelo em segundo plano, calcula os
vetores das memórias e dos pedidos, e o motor novo passa a calar quando nada serve. Desligado (o padrão), nada muda.

**Fora (não-objetivos).**
- Publicar o modelo convertido como asset de release, e fixar a URL e o SHA-256 definitivos: decisão do dono (§7). A
  entrega aqui funciona com um arquivo local e o SHA que o dono informa.
- Painel de Preferências no app. Só `memory.engine dense ...` (admin).
- Trocar o padrão do motor (`off`) ou ligar o motor novo: decisão do dono.
- Outros modelos (e5-small, bge-m3), ONNX, MLX, int8.
- Mexer na busca por palavras do motor atual (`MemoryIndex.search`).

**Antiobjetivo.** Um download, uma carga ou uma consulta que atrasa o hook, trava o daemon ou muda a resposta do agente
sem o dono ter ligado.

## 3. Decisões já tomadas (o estudo mq-0b e o spike em Swift)

- Modelo: `ibm-granite/granite-embedding-278m-multilingual` (Apache-2.0), revisão
  `a9cb5338491faf32b73dd17b714a31821c021bbf`, convertido para Core ML `mlprogram`, pesos fp16 (555 MB em disco, 426 MB
  comprimido). int8 foi descartado (carga de 20 a 115 s, 1 GB de RAM).
- Contrato do modelo: entradas `input_ids` e `attention_mask`, `int32`, forma `[1, n]`; **pad com o id 1**; saída
  `embedding`, `float` 768, já normalizada (L2, vetor CLS). Posições são calculadas dentro do modelo.
- Entrada de **tamanho fixo 256**: trocar o tamanho na GPU custa ~130 ms por troca; com um tamanho só, p50 35 ms e p95
  41 ms (`.cpuAndGPU`, modelo carregado). Texto com mais de 256 tokens é cortado, mantendo o último token (`</s>`).
  O efeito do corte em pedidos longos não foi medido.
- O texto de uma memória é `título + "\n" + corpo[:500]` (`MemoryIndex.vectorText`); o do pedido, os 1 000 primeiros
  caracteres.
- Tokenizador: `huggingface/swift-transformers` 1.4.0 (Apache-2.0), produto `Tokenizers`, exato. Puxa 7 pacotes
  (swift-huggingface, swift-jinja, swift-crypto, swift-asn1, swift-collections, yyjson, EventSource). Alternativa
  descartada por ora: escrever o Unigram à mão (200 a 300 linhas, não tentado, mais risco).
- Carga: de 0,4 a 3,5 s (modelo) + 0,4 a 0,7 s (tokenizador); a primeira consulta depois custa 150 a 280 ms. Por isso a
  carga é em segundo plano, com uma consulta de aquecimento, e **o hook nunca espera por ela** (sem vetor a tempo, o
  motor usa as palavras, como já faz com `embed(wait:)` de 150 ms).
- Memória: ~330 a 345 MB em uso, ~640 MB indexando; o tokenizador fica carregado (~87 MB) depois de descarregar o modelo.
- Os números de `denseHits` (`0,713`, `0,1`, `10`) são os do estudo, fixados antes de ver os resultados.

## 4. Abordagens consideradas

1. **Granite local em Core ML, baixado sob demanda (escolhida).** Funciona offline, nada do dono sai da máquina, cabe no
   orçamento de 150 ms com o modelo quente. Custo: ~555 MB de disco, uma dependência (swift-transformers) e a
   distribuição do pacote convertido.
2. **e5-small (384 d, MIT, 493 MB em fp32).** Quase igual com limiar (um id a menos, dentro do ruído), menor em RAM. Mesmo
   custo de tokenizador e de distribuição; o ganho de espaço não paga a troca.
3. **Manter NLEmbedding.** Zero custo, mas em português não separa (silêncio 0,1 com a mesma cobertura). Sem ganho.
4. **Servidor de embeddings à parte.** Mais um processo, uma porta e um ciclo de vida; descartado.

## 5. Desenho

Cinco tarefas, em ordem (cada uma tem sua spec em `docs/superpowers/specs/dense-embedding/` e seu check em
`scripts/check-dense.sh`):

| Tarefa | O que entrega |
|---|---|
| d1 | Pasta de modelos e `memory.engine dense status\|install\|remove\|enable`: instalação verificada (SHA-256), extração segura, troca atômica. Sem Core ML. |
| d2 | Alvo `CollieDense`: tokenizador + Core ML atrás de uma costura testável (`DenseBackend`); um embedder que marca os vetores `dense`. |
| d3 | Daemon usa o embedder denso quando ligado: carga em segundo plano com aquecimento, vetores refeitos em lotes, `status` com o progresso. |
| d4 | Ciclo de vida: descarregar após ocioso, recarregar sob demanda, nunca bloquear o hook; relógio injetável. |
| d5 | Avaliação e documentação: `MemoryQuality` com o modelo real (opcional, por variável de ambiente), script de conversão no repositório, §10 do desenho. |

Regras gerais: `dense-embedding/common.md`.

## 6. Segurança

- Nada é baixado sem o dono pedir (`install`). O SHA-256 do arquivo tem de bater com o informado (local) ou com o fixado
  no código (download); sem bater, nada fica no disco.
- Extração: sem caminhos absolutos, sem `..`, sem links simbólicos nem físicos, sem tamanho acima do declarado; só para
  uma pasta nova dentro de `<raiz>/models/dense/`, depois trocada de uma vez.
- O daemon não escreve fora de `<raiz>/models/` nem lê o texto das memórias para fora da máquina: o modelo roda local.

## 7. O que sobra para o dono

1. **Aprovar a dependência** `swift-transformers` 1.4.0 (e as 7 que ela puxa) em `Package.swift`, só no alvo `CollieDense`.
2. **Publicar o pacote convertido** como asset de release (Apache-2.0, com a licença e a nota "modificado: convertido para
   Core ML") e dizer a URL e o SHA-256 definitivos. Até lá, `install from=<arquivo> sha256=<hex>`.
3. Ligar (`memory.engine dense enable on`) e decidir se o motor novo sai de `off`.

## 8. Riscos

- **Latência em uso real:** a GPU divide a máquina com o resto; se cair para CPU, texto longo estoura os 150 ms. O motor
  cai para palavras; a medição fica com o dono.
- **O limiar foi fixado em 30 casos.** Em repositórios pequenos o peso das palavras (`b`) muda.
- **Tempo de compilação do pacote (`MLModel.compileModel`) não medido.**
- **O motor atual** (`MemoryIndex.search`) passa a usar vetores `dense` para reordenar quando ligado (hoje usa os do
  NLEmbedding). Não foi medido; d5 mede e imprime.
- **Não coberto pelos checks do laço:** a paridade com o modelo real (cosseno 1,00000 contra o PyTorch no estudo) só roda
  com o modelo no disco do dono (`COLLIE_DENSE_MODEL`); os checks usam um backend de mentira.
