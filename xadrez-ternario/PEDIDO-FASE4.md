# Fase 4: xadrez ternário aprendendo com jogos reais do Lichess

## VISÃO
A fase 3 treinou a rede ternária com posições de auto-jogo nosso
rotuladas pela NNUE pura do Stockfish: 330 mil posições, C3 com erro
de teste de 159,4 cp e C2 melhor na validação. A fase 4 troca a
comida: posições de partidas reais já terminadas do Lichess, começando
pelos jogos públicos do bot do usuário (conta kbelludoo) e, se o
download couber, uma amostra do banco público do Lichess. Pergunta
central: dado real e mais variado, em escala maior, baixa o erro da
ternária e melhora a força de partida?

## PRIORIDADES
1. Dado real de partida terminada, nunca ajuda ao vivo: só estudo
   pós-jogo, que é o uso permitido e o desenho desta fase.
2. Escala maior que as 330 mil posições da fase 3, com tamanho
   escolhido por velocidade de rotulagem medida, nunca pelo resultado.
3. Treino estável: ritmo de aprendizado que freia no fim e
   checkpoint pelo melhor ponto de validação, porque a fase 3
   oscilou muito entre épocas.
4. Comparação honesta com a fase 3 na mesma régua quando possível.

## RESTRIÇÕES P0
- Código novo 100% em Nim puro, sem Python; reaproveitar motor e
  treino das fases 2 e 3 sem sobrescrever arquivos delas; tudo novo
  com nome fase4.
- Stockfish só como professor e oponente externo em processo
  separado via UCI; nenhum código nem peso da NNUE dele entra na
  nossa rede, só a nota numérica de cada posição.
- Pesos ternários -1/0/+1 desde a primeira época; nada de converter
  rede float pronta nem warm-start de float.
- Só partidas públicas já terminadas, baixadas pela API pública do
  Lichess sem token quando possível; nenhuma ajuda durante partida
  valendo, nenhum acesso a conta de ninguém.
- Sem push, sem release, sem repo novo: só ~/workspace/xadrez-ternario/.
- Teste separado por partida de origem; posição de partida de teste
  não aparece no treino, conferido em 100% das posições.
- Critérios escritos antes de treinar; resultado sai como der.
- Daytona autorizado pelo usuário para treinar as IAs dele, com as
  travas do conector: caixinha com prazo de auto-apagar, tamanho
  limitado, timeout em tudo e listagem conferida zerada no fim.

## ALVO P1
- Dataset de posições reais rotuladas pela NNUE pura, nota em
  centipeões na perspectiva das brancas cortada em ±1500 cp, maior
  que 330 mil posições no total, com manifesto de origem, contagens
  por fonte, semente e velocidade de rotulagem medida.
- Variante principal C4: ternária 768->128->1 estilo BitLinear/QAT
  com escala absmean por neurônio e gradiente direto, nascendo
  ternária, ritmo de aprendizado com freio no fim e checkpoint pelo
  melhor erro de validação.
- Métricas do alvo: erro médio absoluto em centipeões e acerto de
  sinal em % com |nota| de pelo menos 20 cp no teste da fase 4 e,
  para comparar com a fase 3, também no teste da fase 3; tamanho do
  arquivo de pesos em bytes com teto de 25000 bytes; avaliações por
  segundo; placar contra Stockfish Elo 1320 em 40 partidas pareadas
  no protocolo da fase 2, se couber no tempo.

## ESCOPO
- Baixar partidas públicas terminadas do bot kbelludoo pela API
  pública do Lichess e uma amostra contida do banco público de
  partidas do Lichess se o tamanho do download for viável; declarar
  quantas partidas e posições vieram de cada fonte e onde bateu o
  limite, sem inventar número.
- Extrair posições reais ao longo das partidas com teto por partida,
  pulando o começo de abertura decorada e posições com nota extrema
  já decidida quando isso for declarado no manifesto.
- Piloto de rotulagem medindo posições por segundo da NNUE pura e
  escolha do tamanho do dataset por tempo alvo declarado antes da
  rotulagem oficial.
- Treino da C4 no Daytona e/ou local, sem conflitar com a fase 3
  ainda rodando; se o Daytona falhar, declarar e fechar local.
- Diretriz do usuário de mirar o nível máximo do Stockfish:
  professor no máximo viável, com NNUE pura em massa e busca
  profunda em amostra menor para qualidade, medindo a diferença
  entre as duas notas; rotulagem e treino em paralelo no Daytona
  em várias caixinhas com travas e auto-apagar, dentro da
  autorização dele de usar o Daytona como quiser sem avisar custo,
  parando lote se o gasto sair do contido e declarando tempo por
  lote; auto-jogo ternária contra ternária gerando posições; escada
  de oponentes Stockfish 1320, 1600 e 2000 para medir progresso,
  subindo só com pelo menos 40% dos pontos, sem prometer alcançar
  o máximo.
- Partidas de prova contra Stockfish Elo 1320 no protocolo da fase
  2: 20 aberturas pareadas, 40 partidas, 5000 nós por lance, zero
  lances ilegais e zero travamentos como checagem.
- Ciclo contínuo desenhado e pronto em CICLO-CONTINUO-FASE4.md:
  vigia diária de partidas terminadas do bot e amostra pública
  semanal, fila de posições, rotulagem NNUE em lote fora da Oracle
  fraca (Daytona, PC ou local), retreino periódico nascendo
  ternário, promoção só se a candidata bater a rede atual em erro
  de teste e sparring pareado, volta atrás por backup único e log
  legível de cada rodada. Ativação em agendamento é decisão do
  usuário; peso nunca muda durante partida.
- Sparring local escolhido pelo usuário: ternária contra ternária
  aqui no nosso ambiente, por exemplo C2 contra C3 e variantes da
  fase 4, partidas pareadas nas 20 aberturas, sem desafio oficial no
  Lichess e sem mexer em conta ou rating de ninguém. As posições
  dessas partidas entram no estudo e são rotuladas depois pela NNUE
  pura; no sparring o Stockfish não é oponente, só professor depois.

## INTERFACES
- Arquivos novos com nome fase4 na mesma pasta: PEDIDO-FASE4.md,
  dataset-fase4 com manifesto, pesos_C4.bin, resultado-fase4.txt e
  README-FASE4.md em português leigo primeiro, números depois.
- Comando ou sequência documentada que reproduz coleta, rotulagem,
  treino e medição, com exit code 0 somente se as checagens
  passarem e exit code 1 nomeando a falha.

## VERIFICAÇÃO
- Comando executável de conferência: ./rodar-fase4.sh roda a suíte
  automatizada inteira e termina com exit code 0 somente se todas as
  checagens abaixo passarem; qualquer falha termina com exit code 1
  nomeando a checagem que falhou, sem relatório de sucesso parcial.
- Perft conhecido continua batendo: posição inicial profundidade 3
  igual a 8902 e Kiwipete profundidade 3 igual a 97862.
- Nenhuma posição de teste vaza para o treino, conferência por
  partida de origem em 100% das posições do dataset.
- Erro médio absoluto e acerto de sinal no teste da fase 4 e no
  teste da fase 3, lado a lado com C3 e C2 da fase 3.
- Tamanho real do arquivo de pesos e avaliações por segundo.
- Placar V/E/D e % de pontos contra Stockfish Elo 1320 em 40
  partidas pareadas, lado a lado com a fase 2, se as partidas
  couberem; se não couberem, declarar como limite.
- Listagem do Daytona zerada ao fim, nenhuma caixinha esquecida.

## PRONTO QUANDO
- Tabela de erro, sinal, tamanho e velocidade da C4 contra a fase 3
  e, se couber, tabela de partidas completa.
- Critério prévio: dado real em escala maior resolve se a C4 bater o
  erro de teste da C3 da fase 3, 159,4 cp, medido no teste da fase 3,
  e pontuar pelo menos 50% contra o Stockfish 1320 nas 40 partidas.
  Se não acontecer, dizer que não aconteceu e por quanto faltou.
- Limites declarados: partidas do bot são contra oponentes variados
  e podem ser poucas; amostra do banco público é recorte, não o
  banco inteiro; imitar a nota não é copiar a rede do professor;
  teto da aluna de 21 KB é muito menor que o da NNUE; uma semente
  principal só, salvo sementes extras declaradas.

## FIXO × VARIÁVEL
- Fixo: arquitetura 768->128->1, pesos ternários desde o início,
  NNUE pura como professora, corte de ±1500 cp, split por partida,
  critérios acima, Nim puro, só estudo pós-jogo.
- Variável: tamanho do dataset pela velocidade medida, mistura de
  fontes conforme o download real, épocas e ritmo de aprendizado
  escolhidos pela validação, treino no Daytona ou local conforme
  disponibilidade, desde que declarado no relatório.

## AMBIENTE
- Ambiente de Muse Linux com Nim 2.4.4 em ~/.nimble/bin e Stockfish
  16 em /usr/games/stockfish como professor e oponente externo.
- Fase 3 ainda pode estar rodando na mesma pasta; não sobrescrever
  arquivos dela e não disputar CPU a ponto de travar o fechamento.
- Daytona pelo conector custom.daytona já provado, com chave de
  projeto guardada no cofre e travas de gasto do helper.
- Rede só para a API pública do Lichess e para o Daytona; nenhuma
  credencial do usuário entra no código, no dataset ou no relatório.
