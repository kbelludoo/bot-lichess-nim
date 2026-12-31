# Xadrez ternário

Um motor de xadrez em Nim puro cuja juíza de posição é uma rede neural
**ternária**: cada peso vale só -1, 0 ou +1 (cerca de 1,58 bit por peso,
estilo BitNet). A rede nasce ternária e treina ternária desde a primeira
época — converter uma rede float pronta desabou no experimento, e isso
virou regra do projeto.

Este código mora dentro do repo do bot Lichess porque é ele quem joga:
a casca do bot chama este motor por UCI no lugar do Stockfish.

## A história, com os números honestos

Critério sempre escrito antes de medir, resultado publicado mesmo quando
contraria a hipótese.

- **Fase 1** — avaliador contra professora clássica: a ternária de
  nascença errou 60,2 cp contra 35,6 da float (não bateu o critério de
  44,5), mas o arquivo ficou 18,6x menor (21 KB) e o acerto de sinal
  quase empatou. A float convertida pra ternário desabou: 295 cp.
- **Fase 2** — partidas contra Stockfish limitado a Elo 1320: a
  ternária empatou com a float no confronto direto (50%) e fez 62,5%
  contra o Stockfish limitado.
- **Fase 3** — destilação da NNUE pura do Stockfish (professor só
  rotula, nenhum peso ou código dele entra): não melhorou a fase 2.
  BitLinear/QAT perdeu pro método por votos nesta escala.
- **Fase 4** — aprender com jogo real do Lichess (partidas terminadas,
  estudo pós-jogo) e auto-jogo ternário: erro caiu pra 106,6 cp e o
  placar contra o Stockfish 1600 subiu. A curva de dados mostrou
  retorno decrescente: triplicar de 100 mil pra 300 mil posições comprou
  quase 10 cp; depois, cada salto compra bem menos.
- **Fase 5** — rede grande e destilação pra pequena: a grande G512
  (512 neurônios, 85 KB) fez erro 99,1 cp e 57,5% contra o Stockfish
  1600, e foi promovida ao bot, pensando 50 mil posições por lance com
  guarda de relógio. Encolher de volta pra 128 imitando a grande não
  passou no critério.
- **Fase 6** — escada de tamanho: G1024 erro **97,8 cp** (melhor até
  aqui), G2048 99,0, G4096 99,9. Com o dado atual, 1024 é o teto:
  acima disso a rede decora em vez de aprender. Tamanho acompanha dado.
- **Profundidade**: pensar 4x mais posições comprou cerca de 175 Elo
  contra oponente limitado; 10x, cerca de 320.
- **Mesmo relógio contra o Stockfish cheio: 0%.** Nem um empate, em
  200 ms ou 1 s por lance. A surpresa: olhamos o mesmo número de
  posições que ele. Onde ele ganha é a **poda** — enxerga 18 lances de
  profundidade típica contra 8 nossos. Fechar o buraco pede busca mais
  esperta, não só juíza maior. Contra ele limitado, encostamos um
  pouco abaixo do Elo 2000 nessa régua interna.

## Como ela continua aprendendo

Ciclo semanal automático: baixa partidas terminadas novas, rotula com a
NNUE pura fora do servidor do bot, retreina candidata nascendo ternária,
e só promove se a nova bater a atual em erro e em partidas pareadas.
Partidas de treino contra Stockfish limitado em escada entram na
mistura. Nada de ajuda ao vivo em partida valendo, nunca: aprendizado é
só pós-jogo, e nenhum peso muda durante uma partida.

Banco de jogadas em `banco-jogadas/`: livro de aberturas construído
offline a partir do explorador de mestres do Lichess e cache de
melhores jogadas em mbvm-db. Abertura responde do livro, fim de jogo
pensa fundo e grava pra próxima vez. Consulta ao vivo durante partida
fica fora do desenho.

## O que tem aqui

- `experimento.nim`, `fase3.nim`, `fase4.nim`, `fase5/`, `fase6/` —
  treino e prova de cada fase, com os relatórios `README-FASE*.md` e os
  resultados brutos `resultado*.txt`.
- `motor.nim` — motor UCI com regras completas, busca alfa-beta,
  tabela de transposição, killers/histórico, null-move e LMR.
- `otimizacao/` — velocidade e força da busca, incluindo ponderar no
  tempo do oponente.
- `banco-jogadas/` — leitor do mbvm-db, livro dos mestres e cache.
- `conector-lichess/` — conector da API pública do Lichess, sem token,
  só estudo offline.
- `troca-lichess/motor_ternario.nim` — o motor que o bot chama.

## O que não tem aqui, de propósito

Pesos treinados (`.bin`), datasets, binários compilados e o banco
`chess.mbvmdb` ficam fora do Git: são grandes, regeneráveis pelo código
e pelos scripts `rodar*.sh`, e uma versão só entre máquinas vale mais
que cópia divergindo. Nenhum segredo, token ou endereço de servidor
entra neste repo.

## Stockfish

O Stockfish é GPL e entra só como oponente e professor externo, em
processo separado via UCI, rotulando posições de estudo. Nenhum código,
peso ou dado da NNUE dele faz parte desta rede.

## Licença

MIT, no arquivo `LICENSE` desta pasta.
