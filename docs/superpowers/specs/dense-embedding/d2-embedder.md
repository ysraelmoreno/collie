# d2: alvo `CollieDense` (tokenizador + Core ML)

Regras: `common.md`. Desenho: §3. Depende de d1 (a pasta `model.mlpackage` + `tokenizer/`).

## Package.swift

- `.package(url: "https://github.com/huggingface/swift-transformers", exact: "1.4.0")`.
- `.target(name: "CollieDense", dependencies: [.product(name: "Tokenizers", package: "swift-transformers")])`, e o alvo de
  teste `CollieDenseTests` (depende de `CollieDense`). `CollieDaemonKit` passa a depender de `CollieDense` (d3 usa).
- O produto `Tokenizers` aparece em **um** alvo só. Atualize `Package.resolved`.
- Plataforma e modo de linguagem como o resto do pacote (macOS 15). Compile com `swift build --disable-sandbox`.

## API (`Sources/CollieDense/`, pública, sem importar nada do Collie)

```swift
public protocol DenseTokenizer: Sendable { func encode(_ text: String) -> [Int] }          // com <s> no começo e </s> no fim
public protocol DenseBackend: Sendable { func embed(ids: [Int32], mask: [Int32]) throws -> [Float] }   // tamanho fixo
public final class DenseModel: Sendable {
    public static let inputLength = 256, dimension = 768, padId: Int32 = 1
    public init(tokenizer: any DenseTokenizer, backend: any DenseBackend)
    public func embed(_ text: String) -> [Float]?        // nil: falha do backend ou vetor inválido
    public static func load(from dir: URL) throws -> DenseModel   // dir: model.mlpackage + tokenizer/
}
```

`embed`:
1. `ids = tokenizer.encode(text)`; mais que 256: fica com os 255 primeiros e o último (o `</s>`), como o Hugging Face.
2. Preenche até 256 com o id **1**; `mask` = 1 nos reais e 0 no preenchimento. Sempre 256, nunca outro tamanho.
3. O vetor do backend precisa ter 768 valores finitos, senão `nil`. Renormalize (L2) por segurança; norma 0 é `nil`.

`load(from:)`: o tokenizador é `AutoTokenizer.from(modelFolder: dir/tokenizer)`; o backend é Core ML com
`MLModelConfiguration.computeUnits = .cpuAndGPU`. O `.mlpackage` é compilado uma vez (`MLModel.compileModel`) para
`model.mlmodelc` ao lado dele e reaproveitado nas cargas seguintes (se o `.mlmodelc` já existe, não recompila). Entradas
`input_ids` e `attention_mask` (`int32`, `[1, 256]`), saída `embedding`.

## Testes (`CollieDenseTests`, ao menos 8; sem modelo)

Com um tokenizador e um backend falsos: preenche com o id 1 e máscara 0 até 256; texto curto, exato e longo (corta mantendo
o último id); sempre chama o backend com 256; backend que lança, que devolve tamanho errado ou NaN dá `nil`; a saída sai
normalizada; o mesmo texto dá o mesmo vetor.

Um teste com o modelo real, `DenseRealModelTests`, só roda com `COLLIE_DENSE_MODEL` (se pula sem ela): dimensão 768, norma
próxima de 1, e uma paráfrase fica mais perto do texto original do que um texto sem relação. **Este não roda no check do
laço** (o modelo não está no worktree); o dono o roda.

Aceite: `swift build` passa e `DenseModelTests` passa (≥ 8).
