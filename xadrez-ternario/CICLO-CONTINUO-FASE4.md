# Ciclo contínuo: o bot aprendendo com as partidas do Lichess

Desenho pedido pelo usuário em 2026-12-30: o bot aprende o tempo
todo com as partidas terminadas do Lichess. Só estudo pós-jogo.
Nada de ajuda ao vivo, nada de trocar peso durante partida, nada de
mexer em conta ou rating.

## O ciclo, etapa por etapa

1. **Vigia de partidas terminadas** — onde: ambiente de Muse
   (ou PC do usuário). Frequência sugerida: 1 vez por dia.
   Baixa só partidas novas do bot `kbelludoo` pela API pública do
   Lichess, sem token, respeitando rate limit (espera e tenta de
   novo em 429). Amostra pública entra 1 vez por semana, das contas
   que mais jogam com o bot, também só partidas terminadas.
   Custo: zero, só rede e disco local.
2. **Fila de posições** — onde: ambiente de Muse.
   Extrai posições reais das partidas novas (a partir do meio-lance
   12, a cada 2, teto de 40 por partida, fora de xeque), com
   deduplicação por id da partida e split por partida. Posições
   novas entram numa fila; nada é rotulado na Oracle fraca.
3. **Rotulagem NNUE em lote** — onde: Daytona ou PC do usuário ou
   ambiente de Muse, nunca na Oracle (2 núcleos, 1 GB de RAM, já
   carrega 22 bots). Frequência: quando a fila passar de 50 mil
   posições novas, ou junto do retreino semanal.
   A NNUE pura do Stockfish rotula em lote; velocidade medida na
   fase 4 fica no manifesto do dataset. Custo no Daytona: minutos
   de caixinha pequena por lote, com prazo de auto-apagar e
   listagem conferida zerada no fim.
4. **Retreino periódico** — onde: Daytona (sementes em paralelo) ou
   PC/local. Frequência sugerida: 1 vez por semana, ou quando
   acumularem 200 mil posições novas rotuladas.
   A rede nasce ternária toda vez, do zero, com o dataset acumulado
   (jogos do bot + amostra pública + sparring local ternária contra
   ternária). Nada de warm-start de rede float, nada de converter
   rede pronta.
5. **Prova de promoção** — onde: ambiente de Muse.
   A candidata só vira a rede atual se bater a rede atual nas duas
   provas: erro menor no teste separado por partida e placar de
   pelo menos 50% em 40 partidas pareadas de sparring contra a rede
   atual, zero lances ilegais. Se não bater, fica guardada como
   candidata reprovada e a atual segue jogando.
6. **Promoção com volta atrás** — a troca é de arquivo de pesos, um
   nome só, com backup único da versão anterior fora da vista.
   Volta atrás é restaurar o backup e reiniciar o serviço do bot
   fora de partida. Peso nunca muda durante partida.
7. **Log legível** — cada rodada grava em `ciclo-continuo.log`:
   data, partidas novas, posições novas, onde rotulou e treinou,
   erro da candidata contra a atual, placar do sparring, decisão
   (promoveu ou não) e custo aproximado. Humano e IA leem depois.

## Frequência, custo e onde roda — resumo

| etapa | frequência | onde | custo |
|---|---|---|---|
| vigia de partidas | diária | Muse/PC | zero |
| amostra pública | semanal | Muse/PC | zero |
| fila de posições | diária | Muse | zero |
| rotulagem NNUE | fila > 50 mil | Daytona/PC/local | minutos de caixinha |
| retreino ternário | semanal ou 200 mil novas | Daytona/PC/local | minutos de caixinha |
| prova de promoção | a cada retreino | Muse | zero |
| promoção/volta atrás | só se bater na prova | Oracle, fora de partida | zero |

## Travas

- Só partida terminada; estudo pós-jogo, nunca ajuda ao vivo.
- Oracle fraca não rotula nem treina; ela só joga e vigia bots.
- Candidata que não bate a atual não promove, sem exceção.
- Um executável e um arquivo de pesos atual, sempre o mesmo nome;
  backup único escondido para volta atrás.
- Daytona sempre com prazo de auto-apagar, tamanho limitado e
  listagem zerada conferida; gasto é decisão do usuário.
- Senha, token e chave nunca entram no ciclo, no log ou no dataset.

## Estado

Desenho pronto e comandos da fase 4 (`baixar`, `extrair`,
`sparring`, `rotular`, `treinar`, `partidas`) são as peças do ciclo.
A ativação em agendamento diário/semanal fica para decisão do
usuário, porque consome cota de execuções agendadas da conta.
