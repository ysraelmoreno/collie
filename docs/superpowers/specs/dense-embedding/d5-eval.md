# d5: avaliação com o modelo real e documentação

Regras: `common.md`. Desenho: §8. Depende de d4.

O laço não tem o modelo (ele vive no disco do dono), então esta tarefa deixa pronto o que o dono roda e escreve o que ele
precisa para ligar. A medição com o modelo real é do dono.

## O que entra

1. **`MemoryQualityTests`:** quando `COLLIE_DENSE_MODEL` aponta para uma pasta com `model.mlpackage` e `tokenizer/`, o
   conjunto real (`COLLIE_MEMORY_EVAL`) roda o motor novo com o embedder denso de verdade (`DenseModel.load`, adaptado a
   `MemoryEmbedder` com a etiqueta `dense`) em vez do `BenchEmbedder`. Sem a variável, tudo como está hoje. E uma terceira
   coluna, `atual + denso`: o motor atual com vetores `dense` (o que o dono veria ligando só os vetores), para medir o que o
   motor atual faz com eles (risco do desenho §8). Mesmos quatro números, p50 e p95 do `recall`.
2. **Paridade** (só com `COLLIE_DENSE_MODEL`): para cada pedido do conjunto real, o cosseno entre o vetor do modelo carregado
   aqui e o do estudo (`bench/results/swift-fp16-gpu128.f32`) é ≥ 0,999; imprime o mínimo e a média (sem texto algum).
   Se o arquivo do estudo não existir, a checagem se pula.
3. **`scripts/dense/convert.py`**: a conversão do estudo, sem nenhum caminho do dono (`--out`, `--hf-cache`, revisão fixa
   `a9cb5338491faf32b73dd17b714a31821c021bbf`), gerando só o fp16 com a entrada de tamanho fixo 256 (uma forma, não
   enumerada) e a saída `embedding` normalizada; e `scripts/dense/package.sh`, que monta o `tar.gz` no layout de d1,
   com `LICENSE` (Apache-2.0) e um `NOTICE` ("convertido para Core ML; modificado") e imprime o SHA-256. Ambos documentados
   no `scripts/dense/README.md` (dependências: `torch`, `coremltools`, `transformers`, em um ambiente virtual do dono; o
   repositório não as instala).
4. **Desenho §10** (`2026-12-11-memory-engine-design.md`): uma seção "Vetores de significado em produção": como ligar
   (`install`, `enable on`, `status`), o que o `status` mostra, como desligar e remover, os riscos de §8 do desenho de
   vetores e o que ainda é do dono (publicar o asset, fixar URL e SHA, medir a latência em uso real).

## Testes

Os testes novos de `MemoryQualityTests` não exigem o modelo para passar (pulam). Um teste que o `package.sh` produz o layout
que a instalação de d1 aceita, montando uma árvore falsa pequena e rodando `install` com o arquivo gerado.

Aceite: `MemoryEngine`, `MemoryQuality` e `DenseModelStoreTests` passam; `scripts/dense/convert.py`,
`scripts/dense/package.sh` e `scripts/dense/README.md` existem; o desenho tem a seção nova.
