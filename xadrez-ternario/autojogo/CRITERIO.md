# Auto-jogo de cada rede contra ela mesma — critério prévio

Pergunta do usuário: cada rede do conjunto 4xG512 jogando contra ela
mesma gera diversidade e dado novo que melhora o conjunto?

Desenho (escrito antes de medir):
1. Cada uma das 4 redes G512 (seed0..3) joga contra si mesma e,
   em mistura declarada, contra as outras redes do conjunto:
   70% auto-jogo puro (ela x ela), 30% cruzado (ela x outra do
   conjunto, cores alternadas). Aberturas: as 20 da prova + variação
   inicial aleatória de 0..6 meios-lances, 10% de lance aleatório,
   busca de 500 nós/lance; 100 mil posições por rede. Posições coletadas a cada 2 meios-lances
   a partir do meio-lance 12, teto de 30 por partida, fora de xeque.
2. Rótulo: NNUE pura do Stockfish (eval, sem busca), professor
   externo via UCI. Split por partida: posições de auto-jogo entram
   só no ajuste; validação e teste seguem os da fase 4, intocados.
   Nenhuma posição de auto-jogo vaza para o teste fase 4.
3. Retreino de cada rede nascendo ternária (votos, mesma receita:
   25 épocas, lote 128), com dado real fase 4 + dado de auto-jogo
   dela, proporção declarada no relatório. Semente de treino nova,
   diferente da original, para não confundir efeito de semente.
   Controle: uma rede retreinada só com dado real e semente nova,
   para separar efeito do auto-jogo do efeito de semente.
4. Conjunto novo por média simples das 4 retreinadas.

Provas:
- Erro e sinal no teste fase 4 intocado: conjunto novo contra o
  4xG512 atual (92,17 cp, 89,9%).
- Diversidade: correlação média entre os erros das redes e desvio
  médio entre as notas das 4, antes e depois.
- Partidas contra Stockfish 1600 e 2000, 5000 nós/lance, 40 por
  condição, conjunto novo e atual nas mesmas condições.

Critério: só vale se o erro cair pelo menos 1,5 cp OU o placar
subir pelo menos 5 pontos numa das réguas sem cair 5 na outra.
Nada é promovido ao bot nesta frente.
