# Otimização do Stockfish ternário: rápido, forte e leve

Diretriz do usuário (2026-12-30): deixar o Stockfish ternário o
mais rápido e melhor possível, apostando que ainda fica mais leve
que o original; e ponderar no tempo do oponente. Critério escrito
antes de medir em `PEDIDO-OTIMIZACAO.md`. Nada foi promovido ao bot.

Base: motor que jogava no bot (`troca-lichess/motor_ternario.nim`,
mira 50 mil nós/lance), rede C4v 128. Bancada fixa: 20 posições de
meio-jogo, 50 mil nós por posição, mesmo binário de compilação
(`-d:release --opt:speed`, Nim puro). CPU da bancada é
compartilhada e oscila; as razões valem dentro da mesma sessão.

## Perfil: onde o tempo ia

- Avaliação cheia: 120 mil/s (8,3 µs) na C4v; 19 mil/s na G512.
  Era o maior custo isolado: cada nó de quietude remontava a soma
  de ~24 peças x 128 neurônios e calculava 128 tanh.
- Gerar + ordenar lances: 56 mil posições/s (18 µs), com alocação
  de seq e ordenação completa a cada nó, mesmo quando o corte
  descartava quase tudo.
- Gerar + conferir legalidade + fazer lance: 55 mil posições/s;
  o lance era feito duas vezes (legalidade e busca) e o rei era
  procurado varrendo as 64 casas.
- Empate/repetição: varredura linear do histórico a cada nó.

## Motor rápido (`motor_rapido.nim`): mesma nota, mesma busca

- **Acumulador incremental estilo NNUE**: o filho herda a soma do
  pai e só soma/subtrai as 2–4 linhas que o lance mudou, e só
  quando alguém avalia aquele ply (nó que corta na TT não paga).
- **Tabela de contribuição exata**: `t2*s2*tanh(s1*acc+b1)`
  pré-calculada para acc em [-32, 32], mesma conta float, mesmo
  ordem de soma. Nota idêntica bit a bit.
- Lista de lances fixa sem alocação, seletor preguiçoso na mesma
  ordem estável, geração só de capturas na quietude, bitboard de
  ocupação por cor, rei guardado no estado, lance feito uma vez,
  TT por máscara com entrada de 16 bytes, histórico com busca
  binária, checagens do Nim desligadas só no caminho quente.

Provas: igualdade acumulador x avaliação cheia em **1.595.917
posições, 0 divergências** (C4v e G512); perft conhecido OK;
assinatura de busca idêntica à base nas 20 posições (lance, nota,
profundidade e nós).

| rede | base | rápido | ganho |
|---|---:|---:|---:|
| C4v 128 | 239 mil nós/s | 529 mil nós/s | **2,2x** |
| G512 | 156 mil nós/s | 374 mil nós/s | **2,4x** |

Meta prévia de 2x sem mudar nota: **passou** nas duas redes.

## Motor forte (`motor_forte.nim`): poda e extensão clássicas

Sobre o rápido: extensão de xeque, redução interna sem lance da
TT, poda reversa de futilidade, razoring, futilidade em lance
quieto tardio, lance nulo com redução dinâmica, LMR ajustado por
histórico, histórico com gravidade e malus, countermove e
substituição de TT mais agressiva. SEE na quietude foi testado e
descartado: custava 3,4x de velocidade por +0,1 de profundidade.

Na bancada a 50 mil nós: profundidade média **6,35** contra 5,35
da base, a 452 mil nós/s (C4v). Ou seja, enxerga ~1 lance mais
fundo gastando menos relógio que a base.

Partidas de prova, 20 aberturas pareadas, 40 partidas por confronto,
zero lances ilegais:

| confronto | placar | pontos |
|---|---|---:|
| base x Stockfish 1600 (20 mil x 5 mil nós) | 19V 10E 11D | 60,0% |
| forte x Stockfish 1600 (20 mil x 5 mil nós) | 19V 9E 12D | 58,8% |
| **forte x base (20 mil nós, direto)** | **25V 9E 6D** | **73,8%** |

Leitura honesta: contra o Stockfish limitado o placar ficou
empatado dentro do ruído (ele tem aleatoriedade no Elo limitado e
40 partidas têm intervalo largo); no confronto direto, que é a
régua limpa de antes/depois, o forte ganhou com folga (~175 Elo
estimados). Profundidade média nas partidas: forte ~6,3, base
~5,8, com o forte gastando ~40% menos tempo por lance.

## Leveza contra o original: a aposta do usuário passou

| | nosso forte | Stockfish 16 |
|---|---:|---:|
| binário | 353 KB | 40,4 MB (NNUE embutida) |
| pesos | 21 KB (C4v) / 85 KB (G512) | dentro dos 40 MB |
| memória buscando | ~15 MB | ~96 MB |
| memória em repouso | ~9 MB | ~65 MB |

Binário+pesos: **~114x menor** que o original. CPU na Oracle: o
bot com G512 base fazia 50 mil nós em 947 ms e ~8% de um núcleo em
média; o forte é ~2,4x mais rápido na mesma rede, então os mesmos
50 mil nós caem para ~0,4 s estimados, bem abaixo do teto de 70%.
Estimativa declarada, não medição na Oracle.

## Ponderação (`motor_ponder.nim`): pensar no tempo do oponente

Implementado no protocolo UCI padrão: `option Ponder`,
`bestmove X ponder Y` (resposta mais provável do oponente),
`go ponder`, `ponderhit` e `stop`. Depois de jogar, o motor
continua buscando na resposta prevista com teto de gasto (2x os
nós de um lance e teto de tempo de 4x o orçamento, entre 2 s e
20 s); alcançado o teto, dorme esperando ponderhit/stop sem
gastar CPU — não esquenta a máquina entre partidas nem com o
oponente pensando devagar. Se o oponente jogar o previsto, o
ponderhit converte a busca em normal com a TT quente e o
orçamento do lance; se jogar outra coisa, stop descarta e a busca
normal aproveita a TT mesmo assim.

**O bot Lichess atual não pondera**: a casca (`engine.nim` do
bot-lichess-nim) só manda `position ... moves` + `go movetime` e
lê o bestmove. Precisa de ajuste no bot: depois de enviar o lance
ao Lichess, mandar `position` com o lance previsto + `go ponder`;
quando o stream trouxer o lance do oponente, mandar `ponderhit`
se acertou ou `stop` + busca normal se errou; e `stop` ao fim da
partida. O motor já está pronto para isso; nada foi ligado no bot.

Prova de relógio contra Stockfish 1600 (nosso movetime 100 ms,
dele 300 ms — é nesse tempo que ponderamos), 10 aberturas
pareadas, 20 partidas por condição, zero ilegais:
resultados em `partidas-ponder-sem.txt` e `partidas-ponder-com.txt`
(resumo na entrega).

## Arquivos

- `PEDIDO-OTIMIZACAO.md` — critério antes de medir
- `motor_base.nim` — cópia do motor do bot antes da otimização
- `motor_rapido.nim` — mesma busca, 2,2–2,4x mais rápida
- `motor_forte.nim` — rápido + poda/extensão (candidato a promoção)
- `motor_ponder.nim` — forte + ponderação UCI
- `bancada.nim` — bancada fixa, igualdade, partidas
- `ponder_bancada.nim` — partidas de relógio com/sem ponderação
- `rodar-partidas.sh`, `teste-ponder.sh`, `rss.sh` — reprodução

Compilar (exemplo do forte):
`nim c -d:release --opt:speed motor_forte.nim`
