# Rascunho: como o Collie construiu o Collie (loop, work factory, software factory)

> Rascunho de estrutura e fatos, para outra pessoa desenvolver. Números marcados com (aprox.) vêm de `collie work history` e do git em 2026-11-28 e devem ser reconferidos antes de publicar. Nada aqui foi medido de forma controlada: é relato de uso, não benchmark.

## Tese em uma frase
Agente que escreve código parece certo e passa no próprio teste; o que o torna confiável é a fábrica em volta dele: spec, check que começa vermelho, revisão por personas e uma revisão independente repetida até uma rodada sem falha grave.

## 1. O problema
- O agente entrega código que compila, tem teste verde e uma explicação convincente. Nada disso prova que está certo.
- Em tarefas longas e encadeadas, o erro cresce: uma decisão ruim na tarefa 2 vira base da 3.
- O humano vira o gargalo: ler tudo, rodar tudo, lembrar de tudo.

## 2. A fábrica, em quatro peças
1. **Spec por tarefa.** Cada tarefa tem um arquivo de spec: o problema, o que construir, critérios de aceite e o que não fazer. O agente não escreve o próprio critério de aceite.
2. **Check que começa vermelho.** O check é um script fixo, escrito antes. Exige uma suíte nova que ainda não existe e um número mínimo de testes. Assim "filtro que não casa nenhum teste" não passa por verde, e o agente não consegue marcar a tarefa como feita sem criar o teste.
3. **Laço (`collie work run`).** As tarefas rodam encadeadas, sem humano no meio, com teto de tentativas e portão de lint e arquitetura. Tarefa que não passa é adiada, não forçada. Uma tarefa adiada é descartada e refeita como spec nova, já com as restrições que a revisão apontou.
4. **Revisão por personas dentro do laço.** Cinco olhares (correção, concorrência, segurança, simplicidade, testes), cada um com poder de veto a partir de um "major".

## 3. A revisão independente, fora do laço
- Depois de cada onda, revisores read-only em terminais próprios, cada um com um foco (por exemplo: execução fora do sandbox; máscara de segredos; fluxo ponta a ponta). Só reportam "major", com arquivo, linha e cenário concreto; se não acharem, respondem "sem majors".
- Repete-se a rodada até uma rodada vir sem major. Os revisores não escrevem nada; as correções voltam como novas specs para o laço.
- Regra de ouro: quem revisa não é quem escreveu, e o revisor não herda a convicção do autor.

## 4. Exemplos reais (da onda 6, "publicar PR com um clique do dono")
**Rodada 1, 3 majors que os checks verdes não viram:**
- *Hook fora do sandbox.* O push do dono rodava como o daemon, com os hooks do repositório. Num repo com `core.hooksPath=.husky`, o agente podia editar `.husky/pre-push` e o clique do dono executaria isso com acesso a chaves e credenciais.
- *ReDoS.* Uma regex de máscara de credencial tinha custo quadrático: ~110 s para 64 mil caracteres, travando o daemon inteiro com uma saída longa de servidor.
- *Marcador de landing.* Publicar o PR de uma baia com landing interrompido deixava um marcador no disco; um reinício podia fazer `reset --hard` na base do dono.

**Rodada 2, 1 major, e é a parte mais instrutiva:** a correção do hook confiava em `<common>/hooks` "pelo lugar". Mas os shims de pre-commit, lefthook e husky v4 ficam exatamente ali e leem a configuração da working tree, que o agente escreve. A correção certa foi simples e mais radical: o push do dono nunca executa hooks do repositório.

**Rodada 3:** 0 majors. Só então a onda é dada como fechada.

Lição: segurança que depende de *onde* o arquivo está não é barreira se o que ele executa vem de outro lugar. Uma autoridade de segurança tem de sair do alcance do agente (lista de permissão fixada pelo dono, não lista de bloqueio no repositório).

## 5. Outras histórias possíveis (escolher uma ou duas)
- **Rename em massa por script** ("andar" para "bay", incluindo a UI em pt e en): script com tokenizador, revisão achou chave de dicionário livre que o script não convertia e uma palavra quebrada ("mbay"); o dono cortou o alias, e os dados antigos continuam sendo lidos por um único arquivo de compatibilidade.
- **Auto-land com pin do dono:** a regra de "aterrissar sozinho" vive no repositório, que o agente edita; a decisão foi fixar o hash da regra no app e usar lista de permissão de caminhos.
- **Busca ativa de memória:** o prompt do laço manda o agente buscar memórias pelos termos da tarefa e citar o id; a medição de uso real ainda está pendente.

## 6. Números (aprox., reconferir)
- 20 laços registrados, 76 tarefas concluídas, 3 adiadas (em `collie work history`).
- Pastor (sessão principal): ~226 M tokens em índice relativo, ~11 mil mensagens.
- Última etapa (rede, land, rename, PR): 50 commits, 268 arquivos, +24.960 / −3.059 linhas.
- Onda 6: 4 tarefas + 4 correções, 3 rodadas de revisão, majors 3 → 1 → 0. Todas as tarefas de correção passaram na 1ª tentativa, menos a f6-4 (2ª).
- Falta puxar: tentativas por onda, tempo por laço, custo por laço (o `collie work summary` deu timeout no daemon recém-instalado).

## 7. Limites e custos (seção honesta)
- Custa tokens e tempo: revisão em rodadas multiplica o gasto.
- O check só garante o que a spec pede; spec fraca dá check fraco.
- Os revisores são modelos também: vimos falso alarme e achado "plausível". Por isso só "major com cenário concreto".
- O dono ainda decide merge, bundle, push e tudo que sai da máquina; o laço nunca faz push.
- Verificação manual no mundo real (por exemplo, o proxy e a CA do modo host no Mac) continua sendo humana.

## 8. Como o Collie aparece em cada peça
| Peça | Recurso do Collie |
|---|---|
| Laço sem humano | `collie work run`, tarefas com `--spec`, `--check`, `--needs` |
| Revisão por personas | revisão automática por tarefa, veto a partir de major |
| Revisão independente | `collie summon --field`, terminais só leitura, `collie check`, `collie field drop` |
| Isolamento | cercado (git worktree) por trabalho; baia por tarefa; sandbox |
| Memória | `collie memory save/search`, injeção por prompt, lição vira memória citável |
| Controle do dono | tudo que sai da máquina (push, tag, release, bundle) só com OK |

## 9. Sugestão de formato
Post longo (8 a 10 min), abrindo com o caso do hook (o major da rodada 2), depois a fábrica em quatro peças, depois os limites. Um diagrama simples: spec → check vermelho → laço → revisão → rodadas → merge. Evitar nomes internos que ainda não são públicos.
