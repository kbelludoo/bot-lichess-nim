# Fase 3: treinar a ternária do zero com o conhecimento do Stockfish

## VISÃO
Usar o Stockfish 16 como professor: ele rotula posições com a nota da
busca/NNUE dele e a nossa rede nasce ternária (-1/0/+1 desde a
primeira aula) aprendendo a imitar essa nota, em vez da professora
clássica de material e tabelas da fase 1. Pergunta central: com
professor forte, a ternária fecha a distância para a float de mesmo
tamanho e ganha força de partida contra o Stockfish limitado?

## PRIORIDADES
1. Isolar o efeito do professor: mesma arquitetura e mesmo método de
   treino da fase 1 na variante principal, só muda quem rotula.
2. Posições parecidas com partida de verdade, não o caos aleatório da
   fase 1 (nota média de 527 cp lá é irreal): posições vindas de
   partidas jogadas, onde a nossa IA realmente vai atuar.
3. Comparar também o método de treino, porque a fase 1 apontou o
   treino por votos como gargalo: uma variante com método melhorado
   entra declarada como comparação separada, sem misturar conclusões.

## RESTRIÇÕES P0
- Código novo 100% em Nim puro, sem Python; reaproveitar motor,
  gerador e corredor da fase 2.
- Stockfish só como professor externo em processo separado
  (/usr/games/stockfish, versão 16, GPL), comunicação só por UCI;
  nenhum código nem peso da NNUE dele entra na nossa rede — só a nota
  numérica que ele devolve para cada posição.
- Pesos ternários desde o início em todas as variantes ternárias;
  nada de converter rede float pronta nem warm-start de float.
- Sem push, sem release, sem repo novo: só ~/workspace/xadrez-ternario/.
- Teste separado por partida de origem; posição de partida de teste
  não aparece no treino.
- Critérios escritos antes de treinar; resultado sai como der.

## ALVO P1
- Dataset rotulado pelo Stockfish: 300000 posições de treino e 30000
  de teste, nota em centipeões na perspectiva das brancas, cortada em
  ±1500 cp, profundidade de busca do professor fixada no piloto.
- Variantes 768->128->1 salvo indicação: A2 float de referência, C2
  ternária por votos int8 igual à fase 1, C3 ternária com treino
  melhorado (escala por neurônio e gradiente direto frio, pesos
  ternários desde o início), D2 ternária larga 768->512->1 por votos.
- Métricas do alvo: erro médio absoluto de C2 em centipeões contra a
  nota do Stockfish no teste, acerto de sinal em % com |nota| de pelo
  menos 20 cp, arquivo de C2 de no máximo 25000 bytes e placar de C2
  contra Stockfish Elo 1320 em 40 partidas pareadas comparado ao
  placar da C da fase 2 no mesmo confronto.

## ESCOPO
- Origem das posições: partidas do motor nosso (juízas da fase 1)
  contra Stockfish limitado e contra ele mesmo, a partir das 20
  aberturas da fase 2 com variação de lances iniciais para diversificar,
  coletando posições ao longo das partidas com teto por partida.
  Diversidade extra disponível: o chess.mbvmdb do bot-lichess-nim do
  usuário (cópia conferida em ~/workspace/xadrez-ternario/chess.mbvmdb,
  4279377 bytes, 4240 sequências de abertura ECO com estatísticas),
  cujas sequências em notação SAN podem gerar posições de abertura
  variadas se o gerador resolver SAN com o próprio gerador de lances;
  arquivo local de trabalho, não publicar.
- Piloto de rotulagem em 1000 posições medindo posições por segundo
  em profundidade 8, 10 e 12, escolhendo a maior profundidade que
  rotula as 330000 posições em tempo razoável; escolha registrada
  antes da rotulagem oficial, por velocidade e nunca pelo resultado.
- Treino com épocas e esforço comparáveis entre A2, C2, C3 e D2,
  hiperparâmetros escolhidos em validação separada dentro do treino.
- Depois do treino, partidas no protocolo da fase 2: C2 e A2 contra
  Stockfish Elo 1320, 40 partidas pareadas cada; C3 entra nas
  partidas se o erro dela no teste for menor que o de C2.

## INTERFACES
- Um comando documentado (./rodar-fase3.sh) roda coleta, rotulagem,
  treino, medição e partidas, terminando com exit code 0 somente se
  todas as checagens passarem e exit code 1 nomeando a falha.
- Dataset rotulado guardado em arquivo binário próprio com manifesto
  (quantidade, profundidade do professor, semente, origem), para
  retreinar sem chamar o Stockfish de novo.
- Relatório em português leigo primeiro, números depois, em
  README-FASE3.md na mesma pasta.

## VERIFICAÇÃO
- Checagens automatizadas com exit code: perft da fase 2 continua
  batendo (8902, 97862, 43238), rotulagem de 3 posições conhecidas
  confere sinal e ordem de grandeza com a nota esperada do Stockfish,
  e nenhuma posição de teste vaza para o treino (conferência por
  partida de origem em 100% das 330000 posições).
- Erro médio absoluto em centipeões e acerto de sinal em % no teste
  de 30000 posições para A2, C2, C3 e D2, na mesma régua.
- Tamanho real do arquivo de pesos em bytes e avaliações por segundo
  de cada variante, mesma máquina.
- Placar V/E/D e % de pontos contra Stockfish Elo 1320 em 40
  partidas pareadas, lado a lado com o placar equivalente da fase 2.
- Zero lances ilegais e zero travamentos nas partidas da fase 3.

## PRONTO QUANDO
- Tabela de erro, sinal, tamanho e velocidade das 4 variantes e
  tabela de partidas completa, reproduzíveis pelo comando único.
- Leitura honesta contra o critério prévio: o professor forte resolve
  se C2 ficar com erro até 25% maior que A2 no teste e pontuar mais
  contra o Stockfish 1320 do que a C da fase 2 pontuou; se C3 bater
  C2 no erro por pelo menos 10%, o gargalo era mesmo o método de
  treino. Se nada disso acontecer, dizer que não aconteceu e por
  quanto faltou.
- Limites declarados: imitar a nota não é copiar a rede dele, teto da
  aluna pequena de 21 KB é muito menor que o da NNUE do professor,
  amostra de partidas pequena com intervalo largo, uma semente só.

## FIXO × VARIÁVEL
- Fixo: arquitetura base 768->128->1 (D2: 512), pesos ternários desde
  o início, Stockfish 16 como único professor, aberturas e protocolo
  de partidas da fase 2, critérios acima, Nim puro.
- Variável: profundidade do professor (piloto de velocidade), épocas
  e hiperparâmetros (validação), detalhes do método melhorado de C3
  desde que declarado antes do treino oficial.

## AMBIENTE
- Referências do próprio usuário, conceito sim e código copiado não:
  kbelludoo/bot-lichess-nim já sobe o Stockfish por UCI em Nim puro
  (engine.nim, /usr/games/stockfish, lê bestmove; a nota exibida lá é
  texto fixo, então o rotulador adiciona a leitura real de info score
  cp) e traz a casca Lichess em bot.nim para partidas reais futuras,
  sem usar o núcleo Odin nem o chess.mbvmdb ausente do repo;
  kbelludoo/poe2-stockfish-ai traz o padrão julgadora treinada por
  professor com holdout e a experiência da julgadora ternária que
  nasceu ternária, que alimenta o método de C3.
- Ambiente de Muse (Linux, 4 núcleos, Nim 2.4.4 em ~/.nimble/bin).
- Stockfish 16 em /usr/games/stockfish; se sumir, reinstalar com
  apt-get install -y stockfish e declarar no relatório.
- Rodar depois da fase 2 fechar, para não disputar CPU com as
  partidas dela e para reaproveitar motor e corredor prontos.
- Sem GPU, sem rede além do apt se precisar, sem credencial.
