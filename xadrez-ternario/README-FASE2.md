# Xadrez ternário — fase 2: partidas contra Stockfish limitado

## Em linguagem simples

Na fase 1, a juíza ternária (C) errava a nota da posição mais que a
juíza float comum (A): erro médio de 60 contra 36 centipeões. A
pergunta da fase 2 era: **em partida de verdade, com a calculadora de
lances procurando vários lances à frente, esse erro maior custa
força?**

Resposta desta rodada: **no confronto direto, não custou nada
mensurável.** C e A empataram o confronto de 40 partidas em exatamente
50% — 17 vitórias pra cada lado e 6 empates. O critério que a gente
escreveu antes de jogar pedia pelo menos 40% pra declarar que "a
busca compensa"; C fez 50%, então **passou com folga**. A calculadora
de lances corrige na prática boa parte do erro da juíza, porque ela
não confia numa nota só: ela testa os lances e fica com o melhor
resultado que encontra.

Mas a régua externa conta uma história mais fina, e seria desonesto
esconder: contra o Stockfish limitado a Elo 1320, **A fez 78,8% dos
pontos e C fez 62,5%**. Ou seja, contra um oponente que erra de
propósito (é assim que o Stockfish limitado joga fraco), a juíza
float aproveita os erros melhor. Empate no confronto direto não quer
dizer juízas iguais — quer dizer que, nesta configuração e nesta
amostra pequena, a diferença de erro não apareceu no placar entre
elas, mas apareceu contra o oponente de fora.

A ternária larga D (4 vezes mais larga que C) fez 52,5% contra o
Stockfish — pior que C, de novo sugerindo que largura sem melhorar o
treino não resolve, igual ao que a fase 1 já tinha mostrado no erro
da nota.

E um aviso importante sobre a régua: o Stockfish aqui jogou limitado
duas vezes — Elo 1320 **e** teto de 5.000 nós por lance, igual ao
nosso. Isso deixa ele mais fraco que um "1320" de verdade em partida
com tempo normal. Ganhar dele aqui não significa que a nossa IA tenha
Elo 1400+ contra gente; significa que ela joga xadrez coerente,
aproveita erro e dá mate — o que, pra uma rede de 21 KB treinada
imitando um avaliador clássico simples, já é um resultado respeitável.

## Os números

40 partidas por confronto (20 aberturas fixas, cada uma jogada de
brancas e de pretas), 5.000 nós por lance pra todo mundo, teto de
200 meios-lances por partida (empate). Placar sempre do ponto de
vista do primeiro nome. Elo estimado é a diferença pro oponente,
com intervalo aproximado de 95% — amostra de 40 partidas tem
intervalo largo mesmo, não é precisão de torneio.

| confronto | V/E/D | pontos | Elo estimado |
|---|---|---|---|
| nossa-C (ternária 128) x nossa-A (float) | 17V 6E 17D | 20,0/40 (50,0%) | +0 (intervalo aprox. −102 a +102) |
| nossa-C x Stockfish 1320 | 22V 6E 12D | 25,0/40 (62,5%) | +86 (intervalo aprox. −9 a +203) |
| nossa-A x Stockfish 1320 | 31V 1E 8D | 31,5/40 (78,8%) | +220 (intervalo aprox. +118 a +406) |
| nossa-D (ternária 512) x Stockfish 1320 | 19V 4E 17D | 21,0/40 (52,5%) | +17 (intervalo aprox. −86 a +124) |

Critério prévio (escrito em `PEDIDO-FASE2.md` antes de jogar):

- A busca compensa se C fizer pelo menos 40% contra A: C fez
  **50,0% → PASSA**.
- Sanidade: A deve pontuar pelo menos tanto quanto C contra o
  Stockfish: 78,8% contra 62,5% → **OK**, sem inversão.
- Escada C x Stockfish 1600 só se C passasse de 65% contra o 1320:
  C fez 62,5%, então a escada **não foi acionada**.
- D x Stockfish era adicional "se o tempo permitir" (regra fixada
  antes: confrontos obrigatórios em até 15 min; fecharam em 9,4 min),
  então D jogou e fez 52,5%.

Lances ilegais: **0**. Travamentos: **0**. 160 partidas no total,
todas registradas lance a lance em `partidas-fase2.txt`.

## Como foi feito

- **Motor nosso 100% Nim puro** (`motor.nim`), falando UCI, com a
  juíza escolhida por parâmetro (`--juiza=A|C|D`) carregando os pesos
  da fase 1 (`pesos_A.bin`, `pesos_C.bin`, `pesos_D.bin`) **sem
  retreinar**.
- **Regras completas**: roque, en passant, promoção com subpromoção,
  xeque-mate, afogamento, regra dos 50 lances, tripla repetição e
  material insuficiente. Conferidas por perft em posições conhecidas:

  ```
  hash incremental (roque/en passant/promocao): OK
  perft inicial profundidade 3: 8902 (esperado 8902) OK
  perft Kiwipete (roque) profundidade 3: 97862 (esperado 97862) OK
  perft en passant profundidade 4: 43238 (esperado 43238) OK
  perft promocao/roque profundidade 3: 9467 (esperado 9467) OK
  ```

- **Busca igual pras três juízas**: negamax alfa-beta com
  aprofundamento iterativo até o limite de nós, busca de quietude em
  capturas, ordenação MVV-LVA + killers/histórico, tabela de
  transposição, poda de lance nulo e redução de lances tardios.
  Mesmo limite de nós por lance pra A, C, D **e** pro Stockfish.
- **Stockfish 16** (`/usr/games/stockfish`, pacote Ubuntu, licença
  GPL) só como oponente externo em processo separado, via UCI, com
  `UCI_LimitStrength` + `UCI_Elo 1320` e `Threads 1`. Nenhum código
  dele entra no nosso. **Declaração de ambiente:** o Stockfish tinha
  sumido do ambiente (troca de VM, como já estava anotado que podia
  acontecer) e foi reinstalado com `apt-get install -y stockfish`
  antes das partidas, conforme o contrato previa.
- **Piloto de velocidade** antes das partidas oficiais (ajuste só por
  velocidade, nunca pelo placar): a 20.000 nós/lance, a juíza A levou
  0,256 s/lance e a C 0,092 s/lance nas posições do piloto, com o
  ambiente compartilhado e disputado por outros trabalhos. A
  estimativa pros 3 confrontos a 20.000 nós era ~66 min; o limite
  escolhido pela escada prévia foi **5.000 nós/lance** (estimativa
  ~16 min; o real foi 13,0 min pras 160 partidas, incluindo D).
- **Corredor de partidas em Nim** (mesmo `motor.nim`, modo
  `partidas`): sobe os dois motores por UCI, valida cada lance contra
  as regras, aplica os fins de partida e grava o registro completo.
  Timeout de 60 s por lance; lance ilegal ou travamento encerraria o
  confronto como falha nomeada e o comando sairia com exit 1. Não
  aconteceu nenhum dos dois.

## Reproduzir

```sh
cd ~/workspace/xadrez-ternario
./rodar-fase2.sh
```

Compila o Nim, roda perft, piloto e os confrontos, escrevendo
`resultado-fase2.txt` (saída completa) e `partidas-fase2.txt`
(partida a partida). Exit 0 somente se perft/aberturas passarem e
não houver lance ilegal nem travamento; o critério científico
(C ≥ 40% contra A) é leitura do resultado, não falha de checagem.
Aviso: o Stockfish limitado sorteia parte dos erros, então uma
repetição dá placar parecido, não idêntico; o piloto também pode
escolher outro limite de nós se a máquina estiver mais livre.

## Limites — o que esta fase NÃO prova

- **Amostra pequena**: 40 partidas por confronto dão intervalo de
  Elo de ±100 ou mais. O empate C x A é compatível com diferença
  real de até ~100 Elo pra qualquer lado.
- **Stockfish limitado não é Stockfish**: Elo 1320 com teto de
  5.000 nós é bem mais fraco que o motor de verdade e que um humano
  1320 com tempo normal. Os % contra ele são régua interna de
  comparação entre A, C e D, não medida de força absoluta.
- **Uma configuração só**: 5.000 nós/lance, aberturas fixas, teto de
  200 meios-lances (várias partidas empataram pelo teto com vantagem
  de alguém — sem teto, alguns placares mudariam). Com muito mais
  nós, a busca profunda pode expor mais o erro da juíza ternária, ou
  compensar ainda mais; não foi medido.
- **Juízas treinadas contra professora clássica**, não contra a NNUE
  do Stockfish, e sem noção de vez de jogar na entrada (a rede só vê
  as peças). Imitar a NNUE de verdade é outra tarefa.
- O resultado diz "nesta configuração, o erro maior da ternária não
  custou força no confronto direto, mas custou contra o oponente
  externo" — não diz que ternário empata com float em geral.
