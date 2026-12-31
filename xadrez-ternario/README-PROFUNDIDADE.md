# Profundidade: pensar mais por lance compensa?

Teste pedido pelo usuário em 2026-12-30: fazer a rede ternária
enxergar mais fundo e medir o custo, sem mudar nada no bot ainda.

## Desenho e critério (escrito antes de medir)

Mesma rede C4v, mesmos 20 pares de aberturas pareadas (40 partidas
por profundidade), contra o mesmo Stockfish 1600 fixo em 5.000
nós/lance — a condição da fase 4, onde ela fez 36,2%. Só a nossa
profundidade varia: 5 mil, 20 mil e 50 mil nós/lance. Se o
Stockfish aprofundasse junto, o oponente mudaria e a leitura do
ganho nosso ficaria confusa.

Critério prévio: enxergar mais fundo compensa se 20 mil nós
pontuar pelo menos 10 pontos percentuais acima dos 5 mil
remedidos no mesmo protocolo, ou alcançar 45% contra o 1600.
O mesmo vale para 50 mil.

## Resultado

| nós/lance nossos | placar x SF1600 | pontos | profundidade média | tempo/lance (bancada, 1 núcleo) |
|---|---|---|---|---|
| 5.000 | 15V 8E 17D | 47,5% | 4,0 lances | 28 ms |
| 20.000 | 24V 9E 7D | 71,2% | 5,9 lances | 111 ms |
| 50.000 | 31V 6E 3D | 85,0% | 6,7 lances | 331 ms |

Zero lances ilegais e zero travamentos nas 120 partidas.
Critério: PASSA com folga nos dois saltos (+23,7 e +37,5 pontos
percentuais sobre os 5 mil remedidos).

Em Elo estimado contra esse Stockfish 1600 a 5 mil nós:
47,5% ≈ −17, 71,2% ≈ +158, 85,0% ≈ +301. Pensar 4x mais comprou
cerca de 175 Elo; pensar 10x, cerca de 320 Elo. A busca estava
faminta: a juíza é rápida (cerca de 180 mil nós/s aqui), então
profundidade é a alavanca barata que faltava.

## Custo estimado na Oracle (estimativa declarada)

Tempo por lance medido aqui, um núcleo só, em posições de
meio-jogo: 28 ms (5 mil), 111 ms (20 mil), 331 ms (50 mil).
O núcleo da Oracle é mais fraco; estimando 2 a 4 vezes mais
lento, o custo de CPU por lance lá fica em torno de
0,06–0,11 s, 0,22–0,44 s e 0,66–1,3 s respectivamente.
Num ritmo médio de um lance nosso a cada 3 segundos de relógio,
isso é cerca de 2–4%, 7–15% e 22–44% de um núcleo — os três
abaixo do teto de 70% já configurado. O risco dos 50 mil não é
CPU, é relógio em partida rápida (bullet): pensar até ~1 s por
lance pode estourar o tempo. Em blitz e clássico, cabe.

Observação: o motor que já está no bot usa 20.000 nós como
padrão quando o comando não traz limite, e converte movetime
em nós a 20 nós/ms; ou seja, dependendo do ritmo que o bot pede,
ele já pode estar perto do degrau de 20 mil — o que combina com
os 7,2% de um núcleo medidos. Confirmar o ritmo real antes de
mudar qualquer coisa é o próximo passo, decisão do usuário.

## Limites honestos

- Os 5 mil remedidos fizeram 47,5%, acima dos 36,2% da fase 4
  na mesma condição nominal. O Stockfish com força limitada por
  Elo tem componente aleatório e 40 partidas têm intervalo largo;
  a comparação válida é entre os três degraus medidos agora, no
  mesmo protocolo, e o salto é grande demais para ser só ruído.
- Stockfish 1600 a 5 mil nós é mais fraco que um 1600 real com
  tempo normal; os percentuais são régua interna, não força
  absoluta. Contra oponente que também aprofunda, o ganho seria
  menor — mas no Lichess quem aprofunda somos nós, contra
  humanos e bots no ritmo deles.
- Tempo na Oracle é estimativa a partir da bancada daqui, não
  medição lá. Nada foi mudado no bot.

## Arquivos

profundidade.nim (teste, reaproveita motor.nim), binário
profundidade ao lado. Reproduzir:
`STOCKFISH_PATH=<stockfish> ./profundidade partidas 20000 5000 0 20`
e `./profundidade bench 20000`. O Stockfish 16 usado foi o mesmo
embutido no binário do Daytona da fase 4, recuperado em /tmp
porque o pacote de sistema sumiu da VM de novo.
