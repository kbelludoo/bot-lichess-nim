# Fase 3 — nossa juíza ternária aprendendo com a NNUE do Stockfish

## Em linguagem simples

A ideia era a nossa rede pequena, com pesos só em -1/0/+1, aprender
imitando a juíza do Stockfish. No meio do caminho você corrigiu o
rumo duas vezes, e as duas ordens foram seguidas: **o professor virou
a NNUE em si** (a nota estática dela, sem a busca do Stockfish por
cima) e **a rede float foi cortada de vez** — só ternárias treinaram.

O resultado honesto: **não bateu a fase 2**. A melhor ternária nova
(C2, método de votos da fase 1) fez 56,2% contra o Stockfish
limitado a 1320, contra 62,5% da C da fase 2 no mesmo confronto. A
variante com a receita BitNet (C3) foi a pior das três, no erro e nas
partidas. Imitar a nota da NNUE com uma redezinha de 21 KB que só
enxerga peça-e-casa é difícil: o erro médio ficou em 138 centipeões
na melhor de 128, e a busca não compensou isso em força.

Isso não diz que ternário não serve — a fase 2 já mostrou a C
empatando com a float em partidas. Diz que **trocar a professora
clássica pela NNUE, neste tamanho de rede e com estas posições, não
melhorou**. O gargalo parece ser o que a rede enxerga (só peça e
casa, sem mobilidade, sem estrutura de peões, sem rei) e o tamanho,
não o fato de o peso ser ternário.

## O que foi feito

- **Posições:** 340.297 coletadas de partidas jogadas de verdade —
  auto-jogo nosso (juízas A/C/D da fase 1, busca de 400 nós, 10% de
  lance aleatório) a partir das 20 aberturas da fase 2 com variação
  inicial, mais 100 partidas contra Stockfish 1320. Teto de 44
  posições por partida.
- **Professor:** NNUE pura do Stockfish 16, comando `eval`, linha
  "NNUE evaluation", sem busca. Exceção declarada: em posição de
  xeque o `eval` não devolve nota, então só nessas entrou busca
  curtíssima de profundidade 2. Nota cortada em ±1500 cp, média
  absoluta de 420 cp (posições bem decididas, porque auto-jogo de
  rede fraca desanda rápido).
- **Dataset:** 300.000 de treino (7.290 partidas) e 30.000 de teste
  (726 outras partidas), split por partida conferido sem vazamento,
  guardado em `dataset-fase3-nnue.bin` com manifesto — dá para
  retreinar sem chamar o Stockfish de novo.
- **Variantes, todas nascendo ternárias:**
  - **C3** — receita BitNet/BitLinear que você trouxe: QAT desde o
    início, pesos latentes float só no treino, forward sempre
    ternário reescalado pela média dos valores absolutos (absmean)
    **por neurônio**, mais fino que o per-tensor do BitNet original,
    arredondamento com clamp em [-1,1] e gradiente direto (STE) no
    backward. Nada de converter rede pronta.
  - **C2** — ternária 128 pelo método de votos int8 da fase 1.
  - **D2** — ternária larga 512 por votos.
  - A float A2 foi cortada por sua ordem antes de virar régua.
- **Treino:** 40 épocas, lote 128, mesmos hiperparâmetros da fase 1,
  melhor época escolhida em validação separada dentro do treino
  (30.313 posições de partidas fora do ajuste). Tudo rodou aqui na
  CPU local; Kaggle, PC e Colab foram autorizados mas não trouxeram
  ganho para rede deste tamanho, então não foram usados.
- **Partidas:** mesmo protocolo da fase 2 — 20 aberturas pareadas,
  40 partidas por confronto, 5.000 nós/lance para todos, teto de
  200 meios-lances, contra Stockfish Elo 1320.

## Números

Erro contra a nota da NNUE no teste de 30.000 posições nunca vistas:

| variante | MAE teste (cp) | acerto de sinal | arquivo | avaliações/s | melhor época |
|---|---:|---:|---:|---:|---:|
| C3 BitLinear/QAT 128 | 159,4 | 87,6% | 21.239 B | ~82 mil* | 8 |
| C2 votos 128 | 138,1 | 90,8% | 21.239 B | ~56 mil* | 28 |
| D2 votos 512 | 134,1 | 91,4% | 84.907 B | ~20 mil* | 36 |

\* velocidade medida com a máquina disputada por outras frentes;
serve para comparar as variantes entre si, não como recorde.

Medição extra estilo BitNet: quantizar a ativação oculta em int8 na
inferência **não custou nada** — MAE igual até a primeira casa
decimal nas três variantes (159,5 / 138,1 / 134,1 cp).

Partidas contra Stockfish 1320, lado a lado com a fase 2:

| confronto | V/E/D | pontos | Elo estimado |
|---|---|---|---|
| C3 × Stockfish 1320 | 14V 4E 22D | 40,0% | -69 (intervalo -185 a +30) |
| C2 × Stockfish 1320 | 19V 7E 14D | 56,2% | +43 (intervalo -54 a +149) |
| D2 × Stockfish 1320 | 18V 9E 13D | 56,2% | +43 (intervalo -51 a +145) |
| C da fase 2 × Stockfish 1320 | 22V 6E 12D | 62,5% | +86 (intervalo -9 a +203) |
| A float da fase 2 × Stockfish 1320 | 31V 1E 8D | 78,8% | +220 |

Zero lances ilegais e zero travamentos nas 120 partidas. Perft
continuou batendo (8.902 / 97.862 / 43.238).

## Critérios, como ficaram

- **Método (prévio):** C3 pelo menos 10% abaixo de C2 no erro
  (≤124,3 cp). **Não passou:** C3 fez 159,4 cp, pior que C2. Nesta
  configuração — taxa de aprendizado herdada da float, sem ajuste
  fino para o STE — a receita BitNet não rendeu; a validação da C3
  oscilou muito entre épocas (165 a 237 cp), sinal de treino
  instável, e o melhor ponto foi cedo (época 8). Não é sentença
  sobre BitNet: é sobre esta receita, neste tamanho, sem varredura
  de hiperparâmetro própria.
- **Força (prévio, ajustado à troca de professor):** pontuar mais
  que os 62,5% da C da fase 2 contra o 1320. **Não passou:** C2 e D2
  fizeram 56,2%, C3 fez 40,0%. Os intervalos de 40 partidas são
  largos e se sobrepõem ao da fase 2, então a leitura certa é "não
  melhorou de forma demonstrável", não "piorou com certeza" — exceto
  a C3, que ficou claramente atrás.
- **Erro contra float:** critério original cancelado junto com a
  float, por sua ordem.

## Comparação com o professor de busca (antes da sua correção)

Antes da troca, o dataset tinha sido rotulado com busca em
profundidade 8 (piloto mediu 80,8 pos/s; profundidade 10 e 12
estouravam o teto de tempo) e a float A2 chegou a treinar nele:
MAE de teste 181,0 cp, sinal 87,5%. Esse dataset continua guardado
(`dataset-fase3.bin`) e o número serve só de referência: nota de
busca é ainda mais difícil de imitar que a da NNUE pura, o que
confirma que a sua correção fez sentido — a juíza que copiamos é a
NNUE, não a busca.

## Limites honestos

- Imitar a nota não é copiar a rede dele: nenhum código nem peso da
  NNUE entrou aqui, só o número que ela devolve por posição. O teto
  de uma aluna de 21 KB que só vê peça-e-casa é muito menor que o da
  professora.
- Posições de auto-jogo fraco são decididas demais (nota média de
  420 cp); posição de partida equilibrada, onde a juíza mais importa,
  está sub-representada. Coletar de partidas mais fortes ou filtrar
  por |nota| mudaria o dataset.
- Uma semente só, hiperparâmetros herdados sem varredura por
  variante, 40 partidas por confronto com intervalo largo.
- A C3 foi treinada com a taxa da float; STE costuma pedir taxa
  menor e mais épocas. Sem essa varredura, o método não foi julgado
  em igualdade de esforço de ajuste.

## Reproduzir

`./rodar-fase3.sh` roda coleta, rotulagem NNUE, treino e partidas,
terminando com exit 0 só se as checagens passarem. Arquivos:
`fase3.nim` (código, reaproveita `motor.nim`), `dataset-fase3-nnue.bin`
+ manifesto, `pesos_C3.bin`, `pesos_C2.bin`, `pesos_D2.bin`,
`resultado-fase3.txt` (saída completa), `partidas-fase3.txt`
(partida a partida). Stockfish é pacote do sistema e some em troca
de VM — aconteceu no meio desta fase e foi reinstalado; o script já
trata isso.
