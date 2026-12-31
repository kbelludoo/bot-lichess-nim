# Fase 4: a ternária aprendendo com jogos reais do Lichess

## Em linguagem simples

A rede ternária estudou partidas de verdade já terminadas: os jogos
do bot do usuário no Lichess, uma amostra pública e o banco público
mensal do Lichess, mais o sparring local ternária contra ternária
que ele escolheu. Nada de ajuda ao vivo, nada de mexer em conta ou
rating. O Stockfish foi professor depois do jogo, rotulando cada
posição com a NNUE pura, e oponente só nas partidas de prova.

Resultado principal: a variante por votos, C4v, virou a ternária
mais forte até aqui em partida. Contra o Stockfish limitado a
1320 ela fez 68,8% dos pontos, contra 56,2% da melhor da fase 3.
Na escada, contra 1600 fez 36,2% e parou pela regra combinada de
só subir com pelo menos 40%; o degrau 2000 não foi tentado e
ninguém promete alcançar o máximo do Stockfish com uma rede de
21 KB. Mirar o máximo serviu para medir a distância com honestidade.

Quantidade de dados importa, com retorno decrescente: sair de
100 mil para 300 mil posições baixou o erro de 120,0 para 110,7 cp;
600 mil empatou; o dataset completo de ajuste, 755.503 posições,
fechou em 106,6 cp. Em partida, a rede do dataset completo venceu
a de 100 mil por 63,8% a 36,2% no sparring pareado.

O ciclo contínuo de aprendizado pós-jogo está desenhado e pronto em
CICLO-CONTINUO-FASE4.md: vigia diária de partidas terminadas, fila
de posições, rotulagem e retreino fora da Oracle fraca, promoção só
se a candidata bater a rede atual em prova, volta atrás e log
legível. Ativar em agendamento é decisão do usuário.

## Números

Pedido refinado no corretor-cego: 98/100, exit 0, antes de executar.

Dataset: 880.000 posições rotuladas, 840.000 de treino de 32.603
partidas e 40.000 de teste de 1.561 outras partidas, split por
partida conferido em 100%. Fontes: banco público 682.969, bot
96.471, amostra pública 99.251, sparring 1.309. Extraídas no total
1.019.987 posições de 39.964 partidas. Nota média absoluta do
professor de 219 cp, bem mais realista que os 420 cp do auto-jogo
da fase 3.

Rotulagem em massa: 4 caixinhas Daytona em paralelo, cada uma
220.000 posições em 47 a 63 segundos dentro da caixinha, cerca de
2 minutos de parede por lote com subida e descida, todas com prazo
de auto-apagar. Amostra de qualidade: 3.000 posições do teste com
busca profunda de profundidade 16 em 4 caixinhas; a diferença média
para a nota da NNUE pura foi de 89,3 cp, ou seja, a professora
rápida e a busca profunda discordam bastante, e esse é um teto
honesto do método atual.

| variante | erro teste fase 4 | sinal fase 4 | erro teste fase 3 | sinal fase 3 | arquivo |
|---|---|---|---|---|---|
| C4 BitLinear/QAT | 143,3 cp | 77,4% | 189,9 cp | 85,2% | 21.239 B |
| C4v votos seed 0 | 106,6 cp | 86,3% | 162,4 cp | 89,3% | 21.239 B |
| C4v votos seed 1 | 109,6 cp | 85,3% | 172,1 cp | 88,4% | 21.239 B |
| C2 fase 3 | 136,5 cp | 78,1% | 138,1 cp | 90,8% | 21.239 B |
| C3 fase 3 | 172,8 cp | 70,5% | 159,4 cp | 87,6% | 21.239 B |

Curva de aprendizado, mesma receita e semente, teste intocado:

| dados de ajuste | erro | sinal | ganho do salto |
|---|---|---|---|
| 100.000 | 120,0 cp | 84,1% | — |
| 300.000 | 110,7 cp | 85,3% | −9,3 cp |
| 600.000 | 110,7 cp | 85,0% | 0,0 cp |
| 755.503 | 106,6 cp | 86,3% | −4,1 cp |

Partidas de prova, 5.000 nós por lance, 20 aberturas pareadas,
zero lances ilegais e zero travamentos:

| confronto | placar | pontos |
|---|---|---|
| C4v x Stockfish 1320 | 25V 5E 10D | 68,8% |
| C4v x Stockfish 1600, escada | 10V 9E 21D | 36,2% |
| C4v x C2, sparring | 25V 4E 11D | 67,5% |
| C2 x C3, sparring inicial | 24V 7E 9D | 68,8% |
| completa x fatia 100 mil, sparring | 23V 5E 12D para a completa | 63,8% |

## Critério prévio e leitura honesta

O critério escrito antes de treinar era a C4 bater 159,4 cp no
teste da fase 3 e pontuar pelo menos 50% contra o Stockfish 1320.
Não passou inteiro: a C4 BitLinear fez 189,9 cp nesse teste e a
C4v fez 162,4 cp, faltando 3,0 cp; em partida a C4v passou com
folga, 68,8%. A explicação é troca de distribuição: o teste da
fase 3 é auto-jogo nosso com notas extremas, o da fase 4 é jogo
real. No teste real a C4v erra 106,6 cp contra 136,5 cp da C2, e
em partida ela é a mais forte. O método por votos segue ganhando
do BitLinear nesta escala, nas duas fases.

## Limites

- Partidas do bot são 3.970, contra oponentes variados de bot; a
  amostra pública é recorte de 96 MB do banco mensal, filtrada por
  rating médio de pelo menos 1500 e ritmo de pelo menos 180
  segundos, não o banco inteiro.
- Imitar a nota da NNUE não é copiar a rede do Stockfish; nenhum
  código nem peso dele entrou na nossa rede.
- A rede tem 21 KB e 128 neurônios ocultos; o teto dela é muito
  menor que o da professora. Escala de dados ajudou, mas o próximo
  salto provável é rede maior e rótulo mais profundo, não só mais
  do mesmo dado.
- Amostra de partidas de prova é 40 por confronto, intervalo largo.
- Treino BitLinear de 25 épocas no Daytona falhou duas vezes por
  conexão fechada da caixa de ferramentas depois de cerca de
  5 minutos; a C4 fechou local em 1.850 segundos. As caixinhas de
  rotulagem e dos treinos por votos fecharam e foram apagadas.

## Arquivos

PEDIDO-FASE4.md, fase4.nim, dataset-fase4.bin com manifesto,
pesos_C4.bin, pesos_C4v.bin, resultado-fase4.txt,
partidas-fase4.txt, partidas-sparring-fase4.txt,
CICLO-CONTINUO-FASE4.md e rodar-fase4.sh na mesma pasta.
