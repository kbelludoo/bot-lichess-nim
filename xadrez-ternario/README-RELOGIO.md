# Mesmo relógio contra o Stockfish: velocidade contra poda

Teste pedido pelo usuário em 2026-12-30: se a nossa rede gasta
menos CPU, ela pode pensar mais lances que o Stockfish no mesmo
tempo? Desenho: mesmo `go movetime` para os dois, Stockfish 16
com 1 thread, 20 aberturas pareadas, 40 partidas por condição,
zero lances ilegais em 160 partidas. Rodado em caixinhas limpas
do Daytona em pedaços curtos (exec longo cai por conexão
fechada depois de ~5 min), porque a máquina local estava com
carga alta de outros agentes e o relógio sairia torto.

Critério escrito antes de medir (no cabeçalho de `relogio.nim`):
a velocidade compensa de verdade se pontuarmos ≥ 25% contra o
Stockfish cheio no mesmo relógio; 10–25% é encostar sem
compensar; abaixo de 10% a poda dele vence a nossa velocidade
nesta escala, e o degrau com Elo limitado localiza onde
encostamos.

## Resultado

| condição | placar nosso | nós/lance nosso × SF | nós/s nosso × SF | profundidade mediana nosso × SF |
|---|---|---|---|---|
| 200 ms, SF cheio | 0V 0E 40D = **0,0%** | 203 mil × 205 mil | 1,01 M × 1,10 M | ~8 × ~18 |
| 1 s, SF cheio | 0V 0E 40D = **0,0%** | 1,15 M × 1,17 M | 1,14 M × 1,28 M | ~10–11 × ~22 |
| 200 ms, SF Elo 2000 | 12V 7E 21D = **38,8%** | 245 mil × 278 mil | 1,23 M × 1,44 M | 9 × 15 |
| 200 ms, SF Elo 2400 | 4V 0E 36D = **10,0%** | 257 mil × 292 mil | 1,29 M × 1,52 M | 8–9 × 15–16 |

Tempo real por lance: nosso 199–201 ms (1.001 ms na condição
de 1 s); o Stockfish parou um pouco antes do relógio,
187–193 ms (918 ms), pelo gerenciamento de tempo dele. Ou
seja, nós tivemos até um pouco mais de tempo, e mesmo assim.

## Leitura

**Não passou no critério: 0% contra o cheio nos dois
relógios.** E a surpresa está nos nós: a gente NÃO olha mais
posições que ele. Os nós por segundo são parecidos, com ele
um pouco na frente (1,10–1,52 M contra 1,01–1,29 M). A juíza
ternária é barata, mas o custo de cada nó nosso é dominado
pelo resto da busca (gerar lances, ordenar, copiar posição),
não pela avaliação. Velocidade bruta não é vantagem nossa
nesta implementação.

Onde ele ganha é profundidade por nó: com praticamente o
mesmo número de nós, ele enxerga profundidade mediana 18
contra 8 a 200 ms, e 22 contra 10–11 a 1 s. Isso é a poda e
as reduções dele: ele descarta cedo o que não importa e só
aprofunda no que importa. A profundidade média dele passa de
40 porque em final ganho/mate a busca dele explode em
profundidade; a mediana é a comparação honesta.

Os degraus localizam onde encostamos com o mesmo relógio de
200 ms: **38,8% contra o Elo 2000** e **10,0% contra o
2400**. Força efetiva nossa nesse relógio fica um pouco
abaixo de 2000 nessa régua (o UCI_Elo é a régua do próprio
Stockfish, não Elo humano absoluto).

## O que isso muda no plano

- Gastar mais CPU pensando mais nós ajuda contra oponente
  limitado (teste de profundidade: 85,0% contra SF 1600 a
  5 mil nós), mas não fecha o buraco contra o Stockfish
  cheio no mesmo relógio: quintuplicar o tempo de 200 ms
  para 1 s não comprou nem um empate.
- A alavanca que falta não é velocidade da juíza, é busca:
  poda/redução melhor (LMR mais agressivo, futility, poda
  por margem), ordenação melhor e gerador de lances mais
  rápido para subir nós/s de verdade.
- A outra alavanca continua sendo a juíza: rede maior
  destilada e o ciclo semanal de aprendizado.

## Arquivos

- `relogio.nim` — corredor do teste + motor nosso com relógio
  de verdade na busca (o motor original converte movetime a
  20 nós/ms, taxa velha que subusaria o tempo).
- `relogio_motor.nim` — cópia do `motor.nim` com deadline na
  busca; o original não foi tocado, nada do bot mudou.
- `relogio-chunks.sh` — pedaços curtos no Daytona, retomável
  (pula pedaço que já tem RESUMO).
- `resultado-relogio-*.txt` — saída bruta de cada pedaço, com
  o RESUMO de cada condição.
- Reproduzir local: compilar com
  `nim c -d:release -d:fase3Include --mm:orc -o:relogio relogio.nim`
  e rodar `./relogio partidas 200 0 0 20` (200 ms, cheio,
  20 aberturas). Para o Daytona, `-d:daytonaEmbed` embute
  Stockfish e pesos no binário único.
