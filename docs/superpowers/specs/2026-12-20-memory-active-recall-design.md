# Memória: gravação pelo agente, ligações entre memórias e gatilhos de recordação

Data: 2026-12-20. Estado: aprovado pelo dono em 2026-12-20. Continua `2026-12-11-memory-engine-design.md` (motor e1–e5, na
`feat/trust-roadmap`, padrão `off`). As decisões abaixo foram tomadas em conversa com o dono em 2026-12-20 (Q1–Q17).

## 1. Intenção

O dono disse "lembre-se disso" e, tempos depois, falou de algo relacionado e o agente não lembrou da decisão. A cadeia
tem três elos, e hoje nenhum é medido:

1. **Gravação.** Não existe detector nem instrução de quando gravar. A orientação diz só "save: collie memory save"
   (`CollieOrientation.swift:133`); o `CorrectionDetector` reconhece correções e procedimentos, não "lembre-se". Uma decisão
   só vira memória se o agente resolver chamar `memory_save`.
2. **Recuperação.** A busca por palavras erra quando a decisão é retomada com outras palavras; o grafo do acervo real é
   ralo (29% das memórias têm alguma ligação do texto, 2% entre memórias).
3. **Uso.** A memória chega e o agente a ignora. Não é medido.

Este desenho ataca 1 e 2 e põe medição em 1, 2 e 3. Só memória: regras, documentos, mural, comentários e estado da tarefa
ficam como estão.

## 2. Metas, não metas, antimetas

**Metas.**
- O agente grava o que vale além da sessão, **qualquer que seja o prompt**, por um critério de intenção, e você vê na hora.
- As memórias se ligam entre si de verdade (grafo de memórias), e a recordação segue essas ligações.
- Gatilhos fazem uma situação, um arquivo ou um trecho de código lembrar a decisão certa.
- Dá para dizer com número se o motor novo é melhor que o antigo.

**Não metas.** Tela de grafo ou desenho de memórias; detectores de frases fixas; nós de símbolos de código; o laço dos
embeddings densos (adiado, §9); trocar o `.md` como fonte da verdade; outras fontes de contexto; ligar o motor novo como
padrão.

**Antimetas (falha mesmo que "funcione").** Um hook que espera carga ou fica mais lento; gravar lixo em volume (o dono
passa a ter de limpar); entregar memória demais ao agente; perder ou alterar memória existente; piorar a entrega com o
motor desligado; dados reais do dono no git (o repositório é público).

## 3. Caminhos considerados

| Caminho | Troca | Escolha |
|---|---|---|
| A. Detector de frases ("lembre-se", "guarde") | simples, mas só acha o que prevemos; frágil por idioma | recusado pelo dono |
| B. Instrução de gravação ao agente + passe de rede de segurança + ligações + gatilhos | depende de o agente obedecer, por isso há medição e passe de rede | **escolhido** |
| C. Só retomar os embeddings (granite) | melhora o recall, não o que nunca foi gravado | adiado |
| D. Só empurrar a busca ativa | barato, depende do agente buscar | absorvido na instrução (§4.1) |

## 4. Decisões

### 4.1 Gravação pelo agente (Q1, Q2, Q3, Q8)

- **Regra de intenção**, na orientação de todo agente (Claude, Codex, Cursor): o agente grava quando o dono declarou algo
  que deve valer depois da sessão (decisão, preferência, restrição, "assim não"), mesmo sem o dono pedir. Não grava o que
  é só da tarefa corrente nem o que o código já mostra. Nenhuma lista de frases no código.
- **Buscar antes de gravar.** Se há memória relacionada, usa `memory_supersede` (ou a ligação `substitui`/`contradiz`, §4.2)
  em vez de criar duplicata ou conflito.
- **Passe de rede de segurança** no fim da sessão: relê a transcrição e **propõe** o que o agente não gravou. Só propõe;
  nada é gravado sozinho. Reaproveita `MemoryLearning` e `ConversationCapture`.
- **Linha visível:** toda gravação do agente aparece como uma linha curta no terminal ("guardei: <título>") e entra no
  digest com desfazer (`undoDigest` já existe). Decisão declarada pelo dono entra com o peso mais alto do ciclo atual.

### 4.2 Ligações entre memórias (Q9, Q10, Q14, Q15)

- `.md` continua a fonte da verdade. O grafo em SQLite é derivado (`sync`, idempotente, apagável e refeito). Sem migração
  destrutiva.
- Nós: memória, arquivo, tarefa, commit. Ligações do motor e1–e5 (`about-file`, `cites`, `supersedes`, `contradicts`,
  `helped`, `hurt`) mais `relacionada` entre memórias. **Sem tela de grafo.**
- O **agente declara** as ligações ao gravar (a que memórias a nova se liga, o tipo e uma frase de motivo, depois de ter
  buscado). O **Collie deriva** as certas: `cites` pelo id no texto, `supersedes` pelo `memory_supersede`, `helped`/`hurt`
  pelo uso, `about-file` pelos arquivos da sessão e pelos caminhos citados.
- `recall` segue **um salto** a partir da memória achada; a vizinha só é entregue se passar no mesmo filtro de relevância.
- **Acervo existente:** uma passada única liga o que se prova sem adivinhar (ids citados, arquivos em comum,
  substituições registradas), **na hora**. O resto não é ligado por palpite.

### 4.3 Gatilhos (Q5, Q6, Q7)

- Duas fontes: (a) automática, pelas ligações com arquivos; (b) o campo opcional `quando`, texto livre escrito pelo agente
  (a situação, o padrão de erro ou o trecho de código que deve lembrar a decisão). Sem `quando`, só vale (a). O `quando` é
  propriedade da memória, não nó novo.
- Quatro disparos: o pedido (`start`), a **primeira edição de um arquivo**, um **comando que falhou** e uma **edição cujo
  conteúdo bate com um `quando` de código**. Mais o `query`, que serve à busca do agente.
- Regras do motor mantidas: sem sinal próprio nada é entregue; no máximo 5 memórias e 2 048 bytes por disparo; os filtros
  de visibilidade, proveniência, `enforcedBy`, revisor sem memória e "já vista" continuam.
- **O Collie empurra só o de alto peso** (decisões do dono, restrições, armadilhas conhecidas). O resto o agente puxa com
  `memory_search`, e a orientação manda buscar antes de decidir algo não trivial, não só no início.

### 4.4 O motor novo e o sistema atual (Q11, Q12)

- O motor volta por uma **branch nova** a partir da `feat/trust-roadmap`; a `feat/trust-roadmap` fica intacta. Padrão `off`;
  depois `shadow`; `on` só com a métrica provando ganho. Nada é publicado.
- O motor troca **só a recuperação** (`MemoryIndex.search` e a injeção). Ficam: ciclo de vida (provisória, conquistada,
  longo prazo, 12 vagas), curador, checagem de afirmações, digest com desfazer, proveniência. Nada é aposentado agora.

### 4.5 Medição (Q4, Q12, Q16)

- Toda entrega de memória ao agente recebe um carimbo `{motor, momento, ids, bytes, ms}`; `memory.stats` separa os
  contadores por motor.
- Cinco números: **precisão** (do entregue, quanto foi útil), **silêncio** (não entregar nada quando nada servia),
  **cobertura** (a necessária foi entregue), **taxa de gravação** (decisões ditas que viraram memória) e **latência** p50 e
  p95. O uso pelo agente (elo 3) entra pelo sinal de uso útil que já existe (`UseEvidence`).
- `shadow` calcula os dois motores sobre o **mesmo** pedido (comparação pareada, dados vivos). Os casos reais ficam fora do
  git, em `~/Documents/collie-memory-eval/`, e dão a linha de base do motor antigo. No git só vão o executor e exemplos
  inventados.

## 5. Ordem de entrega (Q17)

1. **Medição primeiro**, no sistema atual: carimbos e contadores por motor, para existir linha de base antes de mudar algo.
2. Trazer o motor para a branch nova, padrão `off`.
3. Instrução de gravação, passe de rede de segurança e linha visível. Medir a taxa de gravação antes e depois.
4. Ligações entre memórias (agente e Collie, mais a passada do acervo), `quando` e os quatro disparos.
5. `shadow`, depois `on`, só com a métrica provando ganho.

## 6. Restrições

- O recall roda **fora do caminho do hook**; um hook nunca espera carga. O `hookContext` de hoje leva de 28 a 64 s
  (medido em 2026-12-20 com o Debug); as sondas internas estão sendo postas para achar onde o tempo vai (P36), e este
  trabalho não pode piorá-lo.
- Nada de texto do Debug em documento público. Memória existente nunca é perdida nem alterada. Texto de interface
  bilíngue (pt/en), sem dinheiro em nenhuma forma.
- Testes: só os alterados ou criados, via `scripts/dev/test-filter.sh` (nunca a suíte inteira). Um terminal compila por vez.

## 7. Riscos e o que a medição precisa responder

- **O agente pode não obedecer à instrução.** Por isso o passe de rede de segurança e a taxa de gravação como número.
- **Sem vetores de significado o motor novo não ganha em cobertura.** No conjunto real de 30 casos (1 156 memórias):
  atual 0,393, motor novo sem vetores 0,357, com granite 0,393 (precisão 0,168 / 0,271 / 0,388; silêncio 0,10 / 0,40 /
  0,90). As ligações entre memórias e os gatilhos existem justamente para recuperar cobertura sem os vetores. A hipótese
  precisa ser confirmada na medição antes do `on`; se não for, o granite volta à mesa.
- **Gravação demais.** Mitigação: critério de intenção, buscar antes de gravar, linha visível, desfazer no digest.
- **Gatilho de código com falso disparo.** Mitigação: o filtro de relevância e o teto de 5 memórias e 2 048 bytes.

## 8. Fica com quem implementa

Nomes internos e esquema do grafo e dos carimbos; a forma do `quando` (texto livre com padrões opcionais); como o passe
de rede de segurança reaproveita `MemoryLearning`; o texto exato da instrução na orientação; limiares de relevância
(calibrados na medição e anotados com o número); limite diário de propostas.

## 9. Adiado

O laço dos embeddings densos (d1–d5, granite Core ML). Antes de retomar: conferir ou reverter os commits de d2 não
verificados (`53eb4cd8`, `a6559387`) e decidir a dependência `swift-transformers` 1.4.0 e onde publicar o modelo
convertido. Só volta se a medição do passo 5 mostrar que a mesma decisão dita com outras palavras ainda escapa.

## 10. Chamadas do desenho (revisão do construtor, 2026-12-20)

Respostas às dúvidas que um construtor teria; as marcadas "minha chamada" não foram decididas pelo dono.

- **Ligações com o motor desligado (minha chamada).** O grafo e as ligações são **derivados e gravados sempre** (`sync`), em
  qualquer modo, porque não mudam o que o agente recebe. Só o motor `shadow` ou `on` os **usa** na recuperação. Com `off`, o
  motor antigo serve igual a hoje e a entrega não muda. O esquema das ligações não depende do motor.
- **Passe de rede de segurança (minha chamada).** O gancho de fim de sessão só **enfileira** um trabalho no daemon (o mesmo
  padrão da captura de tokens: enfileira no gancho, lê fora dele). O trabalho roda assíncrono, estende o `MemoryLearning` e
  usa o curador que ele já usa. As propostas aparecem no digest e como cartão na próxima sessão. O gancho nunca espera.
- **"Alto peso" (minha chamada).** Sem campo novo no `.md`: alto peso = tipo `decision`, `feedback` ou `pitfall` **e** estágio
  conquistada ou longo prazo, ou gravada com a marca de "declarada pelo dono" (proveniência que já existe). Memória antiga sem
  essa marca segue pelo estágio que já tem; nada no `.md` existente é alterado.
- **Sinal de precisão (minha chamada).** `UseEvidence` mede uso real; o conjunto dos 30 casos dá a verdade de referência. Os
  dois entram, e o passo 1 só põe carimbos e contadores, sem instrumentação nova de uso.
- **Campos novos do `memory_save` (minha chamada).** `links[]` (id, tipo, motivo curto) e `quando`, opcionais, no mesmo
  comando que a CLI e o MCP já usam; Claude, Codex e Cursor chegam ao mesmo `collie memory save`. Sem os campos, só valem as
  ligações derivadas.
- **Gatilhos por agente (minha chamada).** O gatilho funciona onde o agente expõe o evento (Claude completo; Cursor onde o
  gancho existir). Onde o evento não existe, o gatilho **degrada em silêncio** para o `start` e o `query`. O construtor
  verifica o que cada agente expõe e anota no plano.
- **Linha visível (minha chamada).** A resposta do próprio `memory save` devolve "guardei: <título>" (vale para os três
  agentes e para o CLI); a orientação manda repeti-la ao dono. Não depende de um evento novo do daemon.
- **Casos reais (fato).** O conjunto (`cases.json`, `memories.json`, `revisar.md`) existe em
  `~/Documents/collie-memory-eval/`, e o executor `MemoryQuality` com `scripts/check-memory-quality.sh` já está na
  `feat/trust-roadmap`. O passo 1 reaproveita isso.

**Decidido pelo dono (2026-12-20): o critério numérico para passar de `shadow` a `on`.** no conjunto real e no
`shadow` vivo, cobertura ≥ 0,393 (a de hoje), precisão ≥ 0,30, silêncio ≥ 0,40, bytes por pedido ≤ os de hoje, `recall` p95
≤ 300 ms, e a taxa de gravação ≥ 0,85.

**Revisão de 2026-12-20 (dono):** o critério original, "pelo menos o dobro da linha de base", era inatingível: a linha de base medida
nas transcrições (30 sessões) é 0,69 (65 de 94 afirmações duráveis com memória salva), e dobrar daria 1,38. O critério
passou a ser taxa ≥ 0,85, isto é, as perdas caem de 31% para no máximo 15%.

## 11. Resultados da medição (só números; os casos ficam fora do git)

**Linha de base do motor atual (`off`), conjunto real de 30 casos e 1 156 memórias (2026-12-20):** precisão 0,168 (20/119),
cobertura 0,393 (11/28), silêncio 0,100 (1/10), 1 682 bytes por pedido. Referência do motor novo com vetores granite, na
mesma execução: precisão 0,388, cobertura 0,393, silêncio 0,900, 1 021 bytes, `recall` p95 231 ms (p50 105 ms). Pelo
`MemoryGate`, só a linha de captura não passa, por falta de medida.

**Taxa de gravação, linha de base: sem medida.** O conjunto real tem casos de recuperação (`prompt`, `must`, `may`) e
nenhum caso de captura (`said`, `savedIds`), então não há taxa de gravação para o motor atual. Para construir: o dono
(ou o construtor, com ele) anota, em sessões reais já gravadas, as decisões ditas e os ids das memórias que dali saíram,
em `~/Documents/collie-memory-eval/cases.json` (formato em `memory-eval-examples/cases.example.json`); a taxa é gravadas ÷
ditas. A medida viva (Tarefa 9) usa os carimbos de `memory.stats`.

**Passagem da Tarefa 9 (2026-12-20): motor novo sem vetores granite (o laço denso está adiado), com salto de grafo,
`quando` e gatilhos de empurrar das Tarefas 6 a 8, no mesmo conjunto real (30 casos, 1 156 memórias).** Critérios do
`MemoryGate` (capturas ≥ 0,85, absoluto):

| critério | motor atual | motor novo (só palavras) | limite | resultado |
|---|---|---|---|---|
| cobertura | 0,393 (11/28) | 0,357 (10/28) | ≥ 0,393 | **falha**, 0,036 abaixo (um caso a menos) |
| precisão | 0,168 (20/119) | 0,271 (19/70) | ≥ 0,30 | **falha**, 0,029 abaixo |
| silêncio | 0,100 (1/10) | 0,400 (4/10) | ≥ 0,40 | passa, no limite |
| bytes por pedido | 1 682 | 1 069 | ≤ 1 682 | passa |
| `recall` p95 | n/a | 237 ms (p50 112 ms) | ≤ 300 ms | passa |
| taxa de gravação | 0,691 (65/94, 30 casos de captura) | não medida ainda | ≥ 0,85 | só se mede ao vivo em `shadow` |

Sem os vetores granite, cobertura e precisão ficam abaixo do limite; o gate não passa. Com eles (referência acima) os
cinco critérios medidos passavam. Reabrir o laço denso é decisão do dono. Nenhum modo do motor foi alterado.
