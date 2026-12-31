# Avaliador de xadrez em ternário — experimento pequeno (fase 1)

## Em linguagem simples

A ideia era testar se a "juíza da posição" de uma IA de xadrez — a rede
que olha o tabuleiro e diz quem está melhor e por quanto — pode ser
feita só com pesos em -1, 0 e +1 (ternário, 1,58 bit por peso), em vez
de números float comuns, sem perder muita qualidade.

Resultado honesto: **ainda não empata**. A rede ternária treinada já
ternária desde o começo (variante C) erra a nota em média por 60
centipeões, contra 36 da rede float comum — ou seja, o erro é 69%
maior, e o critério que a gente escreveu antes de rodar pedia no
máximo 25% maior. **Nesse critério, não passou.**

Mas duas coisas passaram e importam:

- Ela acerta **quem está melhor** em 97,5% das posições (a float
  acerta 99,5%) — só 2 pontos pior, dentro do limite de 3 que a gente
  tinha cravado.
- O arquivo de pesos dela é **18,6 vezes menor** (21 KB contra
  394 KB) e o estado pra treinar é ~1,25 byte por peso contra ~12 da
  float com Adam — quase 10 vezes menos memória de treino.

E o caminho errado ficou provado de novo: pegar a rede float pronta e
apertar pra ternário sem retreinar (variante B) desaba — erro de
295 centipeões, quase 5 vezes pior que treinar ternário de nascença.
Converter rede pronta não funciona; treinar já ternário funciona bem
melhor, só ainda não o bastante nesta régua.

A variante larga D (4 vezes mais larga, arquivo ainda 4,6 vezes menor
que o da float) melhorou só um pouco: erro de 59 centipeões. Não
empatou com a float, que era o resultado forte que a gente queria ver.
Largura sozinha, com este método de treino por votos, rendeu pouco —
o gargalo parece ser o jeito de treinar, não o tamanho da rede.

Velocidade: a ternária do mesmo tamanho avalia na mesma velocidade da
float nesta implementação (~507 mil contra ~518 mil posições por
segundo, 1 núcleo). O ganho aqui foi tamanho e memória de treino, não
velocidade.

## Os números

Teste: 10.000 posições nunca vistas, de partidas diferentes das do
treino. MAE = erro médio absoluto da nota, em centipeões (100 cp =
1 peão). Acerto de sinal = % em que concorda com a professora sobre
quem está melhor, ignorando posições quase empatadas (|nota| < 20 cp;
n = 9.626).

| variante | MAE (cp) | acerto de sinal | arquivo de pesos (bytes) | avaliações/s | estado de treino (B/peso) |
|---|---|---|---|---|---|
| A float 768→128→1 | 35,6 | 99,5% | 394.256 | 517.978 | 12,02 |
| B = A convertida p/ ternário | 295,0 | 89,8% | 20.223 | 535.736 | 0 (derivado de A) |
| C ternária 768→128→1 de nascença | 60,2 | 97,5% | 21.239 | 506.983 | 1,25 |
| D ternária 768→512→1 de nascença | 58,6 | 98,1% | 84.907 | 127.469 | 1,25 |

Critério prévio (escrito em `PEDIDO.md` antes de medir, sem ajuste
depois):

- C com MAE até 25% pior que A (≤ 44,5 cp): C = 60,2 → **NÃO PASSA**
  (69% pior, 15,7 cp acima do limite).
- C com acerto de sinal até 3 pontos pior que A: 97,5% contra 99,5%
  → **PASSA**.
- C com arquivo pelo menos 10× menor: 18,6× menor → **PASSA**.
- D empatar ou ganhar de A em MAE: 58,6 contra 35,6 → **NÃO PASSA**.

## Como foi feito

- **Código 100% Nim puro** (`experimento.nim`, Nim 2.4.4), sem Python,
  sem baixar Stockfish nem dataset.
- **Posições:** partidas aleatórias com viés de captura a partir da
  posição inicial, geradas pelo próprio programa (semente fixa
  20261230). 60.000 posições de treino (2.018 partidas) e 10.000 de
  teste (337 partidas diferentes — posição da mesma partida não
  aparece dos dois lados). Amostra de 1 posição a cada 2 meios-lances,
  no máximo 30 por partida; média de 23,9 peças por posição.
- **Regras simplificadas, declaradas:** sem roque, sem en passant,
  promoção sempre vira dama. Lances que deixam o próprio rei em xeque
  são filtrados (gerador legal conferido por perft: 20 / 400 / 8.902
  nas profundidades 1/2/3 da posição inicial).
- **Professora:** avaliador clássico — material + tabelas peça-casa +
  par de bispos (+30 cp) — nota em centipeões cortada em ±1.500.
  Média de |nota| no treino: 527 cp (partida aleatória com viés de
  captura gera desequilíbrio grande; é uma régua dura e diferente de
  posição de mestre).
- **Rede:** entrada esparsa 768 (12 peças × 64 casas, só as peças
  presentes entram), oculta com tanh aproximado (erro máx. 0,0006),
  saída 1 nota. A/C/B com oculta 128; D com oculta 512.
- **A (float):** treino usual float32 com Adam.
- **B (convertida):** A pronta apertada pra ternário por escala de
  camada (escala = média de |peso| da camada), sem retreinar.
- **C/D (ternária de nascença):** treino direto no ternário, sem
  sombra float — acumulador de votos int8 por peso (método de
  `~/workspace/treino-ternario/`): cada lote vota com sinal e
  magnitude normalizada do gradiente, esfriando com o erro do lote e
  com o tempo; passou do limiar, o peso sobe/desce um degrau
  (-1 → 0 → +1). Escalas por unidade oculta e vieses são floats
  pequenos treinados com Adam e contados no tamanho do arquivo.
  Pesos ternários empacotados 5 por byte (1,58 bit).
- **Esforço comparável:** A, C e D treinaram as mesmas 60 épocas,
  mesmo lote (128), mesmo dado e mesma ordem de embaralhamento;
  perda Huber (δ = 0,4 na escala nota/500) igual pra todos.
  Hiperparâmetros: lr Adam de A = 0,004 com decaimento cosseno;
  lr das escalas/vieses = 0,002; voto K = 4,5, limiar de votos = 35;
  escalas iniciais s1 = 0,08 e s2 = 0,20 com diversidade log-normal
  por unidade. Esses valores foram escolhidos numa fatia de
  validação separada por partida dentro do treino (`--val`, 55k/5k),
  **sem olhar o teste**; na validação, C fez MAE ~57 cp e D ~50 cp
  contra ~33 cp de A — o teste confirmou a mesma ordem de grandeza.
- **Estado de treino (B/peso):** estado persistente pra continuar
  treinando. A: peso float32 + 2 momentos do Adam = 12 B/peso.
  C/D: votos int8 (1 B) + peso ternário empacotado (0,2 B) + escalas/
  vieses com Adam rateados ≈ 1,25 B/peso. Buffers temporários de lote
  (gradiente do lote) não entram na conta, mesma régua do experimento
  anterior de treino ternário.
- **Velocidade:** 30 passadas pelo conjunto de teste (300 mil
  avaliações) na mesma máquina, 1 núcleo, tempo de CPU do processo;
  ternária avaliada com soma inteira dos pesos das peças presentes e
  uma multiplicação pela escala por unidade oculta. Números absolutos
  dependem da máquina; a comparação válida é entre as variantes na
  mesma rodada.

## Reproduzir

```sh
cd ~/workspace/xadrez-ternario
./rodar.sh
```

Um comando só: compila o Nim e roda tudo (checagens, dados, treino
das 4 variantes, tabela e critério), escrevendo `pesos_A.bin`,
`pesos_B.bin`, `pesos_C.bin` e `pesos_D.bin`. A saída da rodada que
gerou esta tabela está guardada em `resultado-final.txt`.
`./experimento --val` roda o modo de validação usado pra escolher
hiperparâmetros.

## Limites — o que este experimento NÃO prova

- A professora é um avaliador clássico simples, **não é a NNUE do
  Stockfish**. Imitar a NNUE de verdade é outra tarefa, mais difícil.
- As posições vêm de partidas aleatórias com viés de captura, **não
  de partidas de mestre**; o desequilíbrio médio é bem maior que em
  jogo real.
- Fase 1 mede só qualidade da avaliação. **Não mede força de jogo
  (Elo/partidas)** — isso é a fase 2, com calculadora de lances em
  volta do avaliador. Erro de nota maior não se traduz direto em
  Elo perdido na mesma proporção; a busca compensa parte do erro.
- Uma semente só, um tamanho de rede só por variante, um método de
  treino ternário só (votos int8). O resultado diz "com este método,
  nesta régua, não empatou" — não diz que ternário não serve pra
  avaliador de xadrez.
- Sem roque/en passant no gerador; promoção sempre dama.
