# rev-h2: revisão independente da onda h2 (05d3fa6c..2d64d72d), 2026-11-27

rev-h2 (05d3fa6c..2d64d72d), só leitura. Resumo: há MAJORs. Nenhum blocker novo. B1 está fechado dentro do cercado, mas não entre cercados. M1, M3/M4 e M6 continuam com contornos da mesma família. hb5 tem evidência forjável.

MAJOR
1) B1 parcial: um cercado novo nasce sem base. PaddockManager.swift:53 (base = branch atual do checkout principal) + HarnessPin.effective (guard let pin… → a 1ª leitura vira a base). O Shepherd é agente e pode fazer paddock.create. Cenário: no checkout principal, `git switch -c x <commit sem harness>` (ou um commit que afrouxa a harness), depois `collie paddock create p2` e `summon` lá. p2 não tem pin, então HEAD frouxo/sem harness → allow total. A pasta de cercado (--folder) tem o mesmo problema. Fix: semear o pin do cercado novo com o pin do repo/criador (chave por repo, não só por paddockId), ou exigir adopt.

2) M1 não fechado: há outras formas de zerar o env do git. builtIns (HarnessMatcher.swift:217) só olha atribuição e export/declare/typeset/readonly/local/unset. Passam:
 - `read GIT_CONFIG_COUNT <<< 0; git commit -m x`
 - `printf -v GIT_CONFIG_COUNT 0; git commit …`
 - `let GIT_CONFIG_COUNT=0`
 - `for GIT_CONFIG_COUNT in 0; do git commit -m x; done` (`for` não está em keywords)
 - `exec -c git commit -m x`: o `-c` do exec limpa o env e não marca envCleared (wrappers["exec"]=["-a"], :300)
 - `read GIT_CONFIG_VALUE_0 <<< /tmp/vazio` redireciona os hooks
Com COUNT=0 o core.hooksPath some e o pre-commit/pre-push não roda. Fix: tratar read/printf -v/let/mapfile/for-var/getopts/(( )) como atribuição, e `exec -c` como envCleared.

3) M1/M2/M6: os binários "dashed" do git contornam tudo. Verifiquei: /Library/Developer/CommandLineTools/usr/libexec/git-core/git-push → ../../bin/git existe. name = "git-push" (:414), então não há gitInfo nem forma "git push". Passam:
 - `…/git-core/git-push origin main` (deny "git push*")
 - `…/git-core/git-commit --no-verify -m x` (built-in noVerify)
 - `…/git-config alias.c 'commit --no-verify'`
O mesmo vale para Xcode e Homebrew (/opt/homebrew/opt/git/libexec/git-core). Fix: normalizar `git-<sub>` para `git <sub>`.

4) M3/M5: `protect` contornado por link e por plumbing do git.
 - Hard link: `ln scripts/ci/lint.sh /tmp/l && echo 'exit 0' > /tmp/l`. Os alvos do ln são só o último operando (:648), e /tmp fica fora do root. realpath não vê hard link.
 - Symlink no mesmo comando: `ln -sf scripts/ci/lint.sh l; echo x > l`. Na análise `l` ainda não existe, então realPath é só léxico.
 - git sem casar: `h=$(echo 'exit 0'|git hash-object -w --stdin); git update-index --cacheinfo 100755,$h,scripts/ci/gate.sh; git checkout-index -f scripts/ci/gate.sh`. Também `git reset --hard <rev>`, `git stash pop`, `git merge/cherry-pick/am`, `git switch <branch>`. addWrites "git" só cobre checkout/restore/apply (:710).
 - Fix: a fonte do `ln` (com e sem -s) protegida conta como escrita, e esses subcomandos do git fail-closed com protect.
 - Lembrete honesto: `python -c open(...)` continua fora (limite declarado). O protect é rede léxica, não fronteira; a fronteira real é o sandbox.

5) hb5: evidência forjável por TOCTOU. HarnessHookCommand.swift:143 faz o hash da árvore ANTES de rodar o check e grava esse hash. Cenário: com a árvore T0 quebrada, `(sleep 1; cp ok.swift a.swift; sleep 90; git checkout a.swift) & collie harness check gate`. O gate passa sobre a versão boa, o registro diz "passou em T0" e `git push` libera. Fix: hash antes e depois (iguais, senão não registra). Para valer de verdade, rodar o check numa cópia/worktree do tree-hash.

6) hb5: requireBefore de push vê o worktree, não o que é empurrado. Cenário: check passa na árvore atual; `git branch x; git switch x; editar; git commit; git switch -` (árvore de volta igual); `git push origin x:main`. O PreToolUse passa por treeHash. O pre-push também pula o check (checkPassed em HarnessGitHooks.decide, `for name in requires where !checkPassed`). Fix: no pre-push, exigir que o local sha de cada refspec == HEAD do registro; senão rodar o check.

7) M9/hb5: o diff de estado ignora skip-worktree e assume-unchanged. `git update-index --skip-worktree f; sed -i … f` → `git status` (HarnessEvidence.swift:37) não lista f. O turnEnd vê lista vazia e o Stop libera. O treeHash fica igual, e um requireBefore de comando que age no worktree (publish/deploy) passa com a árvore editada. Untracked em .git/info/exclude (modo aberto) idem. Fix: bloquear `update-index --skip-worktree/--assume-unchanged`, ou hash por `git ls-files -v` + conteúdo dos rastreados.

MINOR
- m1: o fail-closed do cliente só vale para timeout (HarnessHookClient.noAnswer). Daemon fora/erro de socket → allow. O policy vem da harness no lançamento: se a harness entrou depois, fica 5 s sem fail-closed e o `ask` morre em 5 s → allow até relançar.
- M4/Cursor: claudePayload só passa `command` e não passa cwd/working_directory do Shell, então um relativo após `cd` persistente do Cursor é resolvido do root. Claude depende do `cwd` do payload acompanhar o cd persistente; vale um teste.
- isAtLeastAsStrict: commit compara run+mode, mas não timeout. Deny não compara message (ok). Um afrouxamento por timeout do commit é adotado sozinho.
- harness.adopt sem harness no HEAD apaga o pin. Só admin (ok), mas o efeito colateral merece confirmação na UI.
- O payload perto de 1 MiB é escapado na Request; se o socket tiver limite de quadro menor, o erro não é timeout → allow. Não achei o limite; vale conferir.
- treeHash ignora arquivos ignorados (caches, .build) que o check usa.

Status dos achados
- B1: fechado no mesmo cercado (pin fora do worktree, adopt admin-only em CommandRouter, built-in protect de collie-work.json e .collie/**, summon lê o mesmo pin). Aberto entre cercados (#1).
- M1: parcial (#2, #3).
- M2: alias por -c e git config ok; aberto via git-config dashed (#3) e escrita direta em ~/.gitconfig (`cat >> ~/.gitconfig`, modo aberto: protect não cobre fora do root).
- M3, M4, M5: caminho abs/~/../cd/caixa/symlink pré-existente ok, writers da lista ok. Abertos por hard link, symlink no mesmo comando e plumbing do git (#4).
- M6: os 11+2 exemplos estão cobertos pelo código. Aberto via git-<sub> (#3) e outros lançadores (tmux new -d, screen -dm, osascript -e "do shell script").
- M7: ok. O regex do file_path não é enganado por conteúdo escapado.
- hb5/M8: wiring ok, mas evidência forjável (#5, #6).
- hb5/M9: parcial (#7).
- hb6: m3, m4, m5, m6, m7, m8 ok no código; m1 parcial.
