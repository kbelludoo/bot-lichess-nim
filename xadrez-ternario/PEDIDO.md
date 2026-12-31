# Experimento pequeno: avaliador de xadrez em ternário (fase 1)

## VISÃO
Testar com número honesto se a "juíza da posição" de uma IA de xadrez
(rede avaliadora estilo NNUE) pode ser ternária (pesos só -1/0/+1,
1,58 bit) sem perder muita qualidade, treinando já ternária desde o
começo em vez de converter uma rede float pronta. Fase 1 mede só a
qualidade da avaliação; partidas/Elo são fase 2, fora deste escopo.

## PRIORIDADES
1. Comparação justa: mesmo dado, mesmo split, mesma arquitetura base,
   só muda o jeito de treinar/guardar os pesos.
2. Número reproduzível: semente fixa, comando único de reprodução.
3. Declarar limites: professora é avaliador clássico (material +
   tabelas peça-casa), não é a NNUE do Stockfish; sem partida nesta fase.

## RESTRIÇÕES P0
- Código novo 100% em Nim puro (Nim 2.4.4), sem Python.
- Sem baixar/instalar Stockfish nem dataset externo nesta fase.
- Sem push, sem release, sem repo novo: só pasta local
  ~/workspace/xadrez-ternario/.
- Teste separado por partida gerada (posição da mesma partida não
  aparece em treino e teste ao mesmo tempo).
- Critérios de sucesso escritos antes de medir; resultado sai como
  der, sem ajustar a régua depois.

## ALVO P1
Quatro variantes da mesma rede avaliadora (entrada esparsa 12x64=768
peça-casa, saída 1 nota em centipeões):
- A float: oculta 128, treino usual float32 (referência).
- B convertida: A pronta apertada para ternário por escala de camada,
  sem retreinar (caminho esperado ruim).
- C ternária de nascença: oculta 128, treino direto no ternário sem
  sombra float, acumulador de votos int8 (método já provado em
  ~/workspace/treino-ternario/).
- D ternária larga: oculta 512 ternária (4x mais larga que A,
  arquivo ainda menor que o float de A).

## ESCOPO
- Gerador de posições em Nim: partidas aleatórias a partir da posição
  inicial com viés de captura, regras simplificadas declaradas
  (sem roque/en passant se forem omitidos, dizer no relatório).
- Professora clássica em Nim: material + tabelas peça-casa + par de
  bispos, nota em centipeões cortada em ±1500.
- 60.000 posições de treino e 10.000 de teste, semente fixa.
- Relatório em português leigo primeiro, números depois, em
  ~/workspace/xadrez-ternario/README.md.

## INTERFACES
- Um comando compila e roda tudo: script ou nimble task documentado
  no README, saída com a tabela final das 4 variantes.
- Pesos ternários empacotados 5 por byte (1,58 bit); vieses e escalas
  float pequenos são permitidos e contados no tamanho do arquivo.

## VERIFICAÇÃO
- Erro médio absoluto (MAE) em centipeões no teste nunca visto.
- Acerto de sinal: % de posições em que a variante concorda com a
  professora sobre quem está melhor (ignorando |nota| < 20 cp).
- Tamanho do arquivo de pesos em bytes, medido de verdade.
- Velocidade: avaliações por segundo, mesma máquina, lote igual.
- Estado de treino em bytes/peso de cada variante.
- Rodar a suíte/checagens do próprio experimento e colar a saída.

## PRONTO QUANDO
- Tabela A/B/C/D completa com as 5 métricas acima, reproduzível pelo
  comando documentado.
- Leitura honesta contra o critério prévio: C interessa se o MAE
  ficar até 25% pior que A e o acerto de sinal até 3 pontos pior,
  com arquivo pelo menos 10x menor; D empatar ou ganhar de A em MAE
  é o resultado forte. Se não bater, dizer que não bateu.
- Limites declarados: professora clássica não é Stockfish, posição
  de partida aleatória não é partida de mestre, fase 1 não mede Elo.

## FIXO × VARIÁVEL
- Fixo: arquitetura base 768->128->1 (D: 512), split por partida,
  métricas e critérios acima, Nim puro.
- Variável: épocas, taxa de aprendizado, limiar de votos e detalhes
  do gerador, desde que iguais em esforço para A e C e registrados.

## AMBIENTE
- Ambiente de Muse (Linux, 4 núcleos, Nim 2.4.4 em ~/.nimble/bin).
- Reaproveitar o método de ~/workspace/treino-ternario/ (votos int8).
- Sem GPU, sem rede, sem credencial.
