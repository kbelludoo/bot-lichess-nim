# Banco de melhores jogadas — prova em fatia pequena

Ideia do usuário (2026-12-30): abertura e meio de jogo consultam
banco de melhores jogadas, pensar fundo mesmo só no fim de jogo, e
guardar as melhores jogadas para ficar mais rápido e poderoso com o
tempo, usando o mbvm-db dele. Critério prévio em `CRITERIO.md`.

## O que foi construído (Nim puro)

- `banco.nim` — leitor do `chess.mbvmdb` (cópia do PC, 4,3 MB):
  extrai as 4.240 sequências ECO, rejoga cada linha desde o início
  e indexa posição → lances do banco com contagem de linhas atrás
  de cada lance. Lance do banco só entra se for legal e tiver pelo
  menos 2 linhas; senão a rede decide. O arquivo original nunca é
  escrito (hash idêntico antes e depois:
  `f50a7f856cb8bae5...`). O banco de 261 MB da Oracle não foi tocado.
- Cache companheiro `melhores-jogadas.mbvmdb` (arquivo novo, no
  espírito do mbvm-db: magic MBVM + versão, registros binários de
  24 bytes): chave = hash da posição, valor = lance + nota +
  profundidade + nós + fase. Busca grava, posição repetida responde
  sem pensar. Teto de 50 mil registros (~1,2 MB) com limpeza dos
  mais fracos, provada em teste com teto 100.
- Regra de uso: abertura/meio de jogo consulta banco e cache
  primeiro (10 mil nós se precisar pensar); fim de jogo pensa fundo
  (50 mil nós) e grava o resultado para o futuro.
- `lichess.nim` — fonte offline de pontuação: explorador de
  aberturas do Lichess (base de mestres) e avaliação em nuvem já
  calculada, API pública sem token, 1 pedido por segundo, cache em
  arquivo. **Só estudo offline e construção do livro. Consulta ao
  vivo durante partida valendo seria assistência externa e fica
  fora do desenho.**

## Números

Leitor do banco:
- 3.335 das 4.240 sequências rejogadas inteiras (905 quebram em
  algum SAN), 4.925 posições indexadas, carga em ~7–10 s (uma vez,
  na abertura do programa; dá para pré-compilar o índice depois).
- Cobertura: **15/20** aberturas de prova com lance de banco legal
  (meta ≥ 15: passa no limite). Francesa, Inglesa, Londres,
  Holandesa e Grünfeld ficam para a rede.
- Consulta: **~20 microssegundos** em média (100 mil consultas).
- Seguindo só o banco desde a posição inicial: 23 meios-lances sem
  pensar.

Partidas contra Stockfish 1600 (5 mil nós/lance dele; nós 10 mil
meio de jogo / 50 mil fim de jogo; 40 partidas por condição, 20
aberturas pareadas, rede C4v):

| condição | placar | pensamento nosso | banco | cache | buscas |
|---|---|---|---|---|---|
| sem banco/cache | 18V 8E 14D = 55,0% | 442,9 s | 0 | 0 | 2.190 |
| banco + cache aprendendo | 19V 10E 11D = 60,0% | 367,4 s | 34 | 25 | 1.949 |
| repetição, cache quente | 20V 5E 15D = 56,2% | 415,0 s | 27 | 26 | 2.069 |

Zero lances ilegais nas 120 partidas. Cache após as três condições:
~4,5 mil posições, arquivo de 109.541 bytes.

Veredito contra o critério prévio: cobertura passa (15/20), placar
passa (não piorou), **economia de tempo não passa**: 6,3% na
repetição contra meta de 30%. Leitura honesta: o banco/cache acerta
os lances que responde (placar se mantém ou melhora), mas responde
poucos lances (53 de ~2.100 na repetição) porque o livro ECO é raso
e posição de meio/fim de jogo quase nunca repete entre partidas. O
tempo total é dominado pela busca funda de fim de jogo, que é
justamente onde a ideia manda pensar. O ganho real aparece em
relógio de abertura (lance instantâneo) e cresce com livro mais
fundo e cache acumulado por semanas de partidas do bot, não numa
tarde de prova. Amostra de 40 partidas por condição é pequena e o
Stockfish com Elo limitado tem aleatoriedade; placares são régua
interna.

Nota: a primeira execução foi interrompida no meio da condição
quente (12/40 partidas) e o Stockfish sumiu da VM; a condição
quente foi refeita inteira com o Stockfish 16 extraído do binário
embutido do Daytona (`stockfish-extraido`, ligado em
`/usr/games/stockfish`), reaproveitando os números já fechados de
base/aprende de `resultado-prova.txt`. A refeita está em
`resultado-quente.txt`.

## Explorador do Lichess (offline)

Nas 20 aberturas de prova, com pausa de 1 s entre pedidos e cache
em `lichess-cache/`:
- Cobertura mestres: **18/20** com lance e estatística (melhor que
  os 15/20 do livro ECO local). Base de jogadores: **0/20** — o
  endpoint responde 401 sem autenticação hoje; sem token, fica fora.
- Avaliação em nuvem: **5/20** posições têm avaliação já calculada.
- Nosso lance = melhor lance dos mestres (por pontuação esperada):
  só **1/20**. A nota nossa contra a da nuvem: diferença média de
  21 cp e mesmo sinal em 5/5 — a juíza enxerga o lado certo, mas
  escolhe outro lance que o dos mestres quase sempre. É exatamente
  onde o livro pontuado pelo explorador pode ensinar: construir o
  livro offline com os lances de mestres e a pontuação deles, em
  vez de só contar linhas do ECO.

## Próximo passo sugerido (não promovido ao bot)

1. Construir o livro offline a partir do explorador de mestres
   (cobertura 18/20, estatística real de vitória/empate/derrota),
   gravado no arquivo companheiro, e medir de novo cobertura e
   placar.
2. Pré-compilar o índice do livro para a carga não custar segundos
   na Oracle.
3. Deixar o cache acumular no ciclo semanal e medir o ganho depois
   de semanas, que é onde a ideia promete.

Reproduzir: `./rodar.sh` (prova completa, ~25 min) e
`./lichess` depois de compilar com `-d:ssl` (usa o cache local,
sem rede se já baixado).
