# d4: ciclo de vida do modelo carregado

Regras: `common.md`. Desenho: §3 (memória e carga) e §8. Depende de d3.

O modelo carregado custa ~330 a 345 MB de RAM (e o tokenizador ~87 MB, que continua depois de descarregar o modelo). Quando
ninguém pede vetor, ele não deve ficar ali para sempre; quando alguém pede de novo, volta sem travar nada.

## O que muda

1. **Descarregar por ociosidade.** O `SwitchingEmbedder` guarda o instante da última consulta (relógio injetado: o
   `now` que o `MemoryService` já recebe, ou um parâmetro igual). Passado `DenseModel.idleUnload` (20 minutos; é um
   chute, deixe uma constante com esse comentário) sem consulta, o modelo é solto. Sem `Task.sleep` novo: a checagem roda
   no gancho de manutenção que o daemon já tem (ache o que chama `memory.engine tick` ou o consolidador periódico; se não
   houver gancho periódico, na próxima chamada ao embedder) e em `status`.
2. **Recarregar sob demanda.** A próxima consulta depois de descarregado dispara uma carga em segundo plano (como em d3)
   e responde na hora com o embedder de base. Nada espera pela carga.
3. **Uma carga de cada vez.** Consultas durante uma carga não disparam outra. Depois de falha de carga, nova tentativa só
   depois de um intervalo (`DenseModel.retryAfter`, 5 minutos, também pelo relógio injetado), para não refazer uma falha a
   cada prompt.
4. **`status`** mostra `loaded`, `lastUsed` (instante) e, se descarregou por ociosidade, `unloadedIdle: true`.
5. **Desligar (`enable off`) e `remove`** soltam o modelo na hora.

## Testes (`DenseLifecycleTests`, ao menos 6; relógio falso e portões, sem esperar tempo real)

- depois de `idleUnload` sem consulta o modelo é solto, e `status` mostra `loaded: false`;
- antes disso, continua carregado;
- a consulta seguinte a um descarregamento responde na hora com o de base e dispara uma carga só, mesmo com várias
  consultas seguidas;
- depois da carga terminada, volta a devolver vetores `dense`;
- falha de carga: nova tentativa só depois de `retryAfter`;
- `enable off` e `remove` soltam o modelo e o `denseLoader` não é chamado de novo até ligar.

Aceite: `DenseLifecycleTests`, `DenseWiringTests` e `DenseModelStoreTests` passam.
