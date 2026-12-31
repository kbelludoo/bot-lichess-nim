# Fase 2: partidas da nossa IA contra Stockfish limitado

## VISÃO
Medir força de verdade, em partida, do avaliador ternário da fase 1:
colocar a calculadora de lances em Nim em volta das juízas A (float),
C (ternária 128) e D (ternária 512) e jogar contra o Stockfish 16
limitado e entre elas, para saber quanto o erro maior da ternária
(60,2 cp contra 35,6 da float) custa em força quando a busca compensa.

## PRIORIDADES
1. Regras completas e corretas: nenhum lance ilegal, nenhuma partida
   travada; correção vale mais que força nesta fase.
2. Comparação justa: mesma busca, mesmo limite de nós por lance para
   A, C e D; aberturas pareadas (cada posição jogada de brancas e de
   pretas) para cancelar a vantagem de sair jogando.
3. Número com incerteza: placar, % de pontos e diferença de Elo
   estimada com intervalo aproximado, sem vender precisão que uma
   amostra pequena não tem.

## RESTRIÇÕES P0
- Código novo 100% em Nim puro, sem Python; reaproveitar o gerador de
  lances de experimento.nim completando o que falta.
- Regras completas obrigatórias nesta fase: roque, en passant,
  promoção com subpromoção, xeque-mate, afogamento, regra dos 50
  lances, tripla repetição e material insuficiente. A fase 1 omitia
  roque/en passant; contra o Stockfish isso não pode faltar.
- Stockfish é só oponente externo em processo separado
  (/usr/games/stockfish, versão 16, licença GPL): nenhum código dele
  entra no nosso; comunicação só pelo protocolo UCI.
- Sem push, sem release, sem repo novo: só ~/workspace/xadrez-ternario/.
- Critérios escritos antes de jogar; resultado sai como der.

## ALVO P1
- Motor nosso em Nim falando UCI (uci, isready, position, go, quit),
  escolhendo a juíza A, C ou D por parâmetro, carregando os pesos
  pesos_A.bin, pesos_C.bin, pesos_D.bin da fase 1 sem retreinar.
- Busca negamax alfa-beta com busca de quietude em capturas e
  ordenação de lances simples (captura valiosa primeiro), limite por
  nós por lance igual para as três juízas.
- Corredor de partidas em Nim que sobe os dois motores por UCI,
  aplica as regras de fim de partida, teto de 200 lances (empate) e
  grava o placar partida a partida em arquivo.
- Métricas do alvo: 3 confrontos de 40 partidas cada (120 partidas
  no total), limite inicial de 20000 nós por lance para A, C e D
  (ajustável só no piloto de velocidade), 0 lances ilegais em 120
  partidas e placar de C contra A medido em % de pontos com meta de
  pelo menos 40% para declarar que a busca compensa.

## ESCOPO
- Conjunto fixo de 20 posições de abertura variadas (FEN embutido no
  código), cada uma jogada dos dois lados: 40 partidas por confronto.
- Confrontos, nesta ordem: C contra A (a pergunta central), C contra
  Stockfish limitado, A contra Stockfish limitado (régua). D contra
  Stockfish só se o tempo dos três primeiros permitir.
- Stockfish limitado: UCI_LimitStrength com UCI_Elo 1320 (mínimo
  dele), Threads 1; se a nossa pontuar acima de 65% contra ele,
  repetir C contra 1600 como escada, declarado como adicional.
- Piloto de velocidade antes das partidas para escolher o limite de
  nós por lance mirando fechar os três confrontos em tempo razoável
  (declarar o limite escolhido e o motivo; ajuste por velocidade,
  nunca pelo placar).

## INTERFACES
- Um comando documentado roda a fase 2 inteira e imprime a tabela.
- Saída partida a partida em arquivo (abertura, cores, resultado,
  número de lances) para conferência posterior.
- Relatório em português leigo primeiro, números depois, em
  README-FASE2.md na mesma pasta.

## VERIFICAÇÃO
- Comando único documentado (./rodar-fase2.sh) compila e roda tudo,
  terminando com exit code 0 somente se todas as checagens passarem;
  qualquer checagem falhando sai com exit code 1 e a falha nomeada.
- Teste automatizado de perft em posições conhecidas cobrindo roque,
  en passant e promoção (posição inicial profundidade 3 = 8902;
  Kiwipete profundidade 3 = 97862; posição de en passant conhecida
  profundidade 4 = 43238), saída colada no relatório com os 3 valores
  conferidos um a um.
- Zero lances ilegais e zero travamentos em todas as partidas;
  qualquer ocorrência é reportada como falha, não escondida.
- Placar V/E/D, % de pontos e Elo estimado com intervalo por confronto.
- Conferência de sanidade: A deve pontuar pelo menos tão bem quanto C
  contra o Stockfish; se inverter, investigar e declarar.

## PRONTO QUANDO
- Tabela dos confrontos completa com placar, % e Elo estimado.
- Leitura honesta contra o critério prévio: a busca compensa se C
  fizer pelo menos 40% dos pontos contra A (diferença de Elo melhor
  que cerca de -70); abaixo disso, o erro da ternária custa força de
  verdade nesta configuração. Contra o Stockfish 1320, o placar de C
  e de A lado a lado é a régua externa.
- Limites declarados: amostra pequena (intervalo largo), Stockfish
  limitado não é Stockfish cheio, abertura fixa, uma configuração de
  busca só, juízas treinadas contra professora clássica e não contra
  a NNUE dele.

## FIXO × VARIÁVEL
- Fixo: juízas e pesos da fase 1 sem retreinar, aberturas pareadas,
  Stockfish Elo 1320 Threads 1, critérios acima, Nim puro.
- Variável: limite de nós por lance e detalhes da busca, escolhidos
  no piloto de velocidade e registrados antes das partidas oficiais.

## AMBIENTE
- Ambiente de Muse (Linux, 4 núcleos, Nim 2.4.4 em ~/.nimble/bin).
- Stockfish 16 em /usr/games/stockfish (pacote Ubuntu; se sumir,
  reinstalar com apt-get install -y stockfish e declarar).
- Sem GPU, sem rede além do apt se precisar, sem credencial.
