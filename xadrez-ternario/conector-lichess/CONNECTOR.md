# Lichess (custom.lichess)

API pública do Lichess, **sem token**, só para estudo offline.
Helper em Nim puro, um binário só:
`~/workspace/custom-connectors/custom.lichess/bin/lichess_connector`
(fonte `lichess_connector.nim` ao lado; recompilar com
`nim c -d:ssl -d:release --mm:orc -o:lichess_connector lichess_connector.nim`).

## Fronteira: estudo offline, nunca assistência ao vivo

- Só partida **terminada**, estatística de abertura e avaliação já
  calculada entram aqui. Isso monta livro de jogadas e dataset de
  treino, igual jogador humano que estuda em casa.
- **Nunca** consultar explorador ou avaliação durante partida
  valendo, nunca jogar, desafiar ou mexer na conta do usuário por
  este conector. Ajuda ao vivo é assistência externa e arrisca a
  conta.
- Nenhum token é pedido, guardado ou usado nesta fatia. Se um dia
  o usuário quiser ações na conta, isso é decisão separada, com
  cofre.

## Comandos

```sh
~/workspace/custom-connectors/custom.lichess/bin/lichess_connector saude
~/workspace/custom-connectors/custom.lichess/bin/lichess_connector perfil kbelludoo
~/workspace/custom-connectors/custom.lichess/bin/lichess_connector partidas kbelludoo 10
~/workspace/custom-connectors/custom.lichess/bin/lichess_connector explorador "<FEN>" masters
~/workspace/custom-connectors/custom.lichess/bin/lichess_connector explorador "<FEN>" lichess
~/workspace/custom-connectors/custom.lichess/bin/lichess_connector avaliacao "<FEN>"
```

- `saude` — explorador responde; devolve total de partidas da base
  de mestres na posição inicial.
- `perfil <user>` — perfil público: título, online, rating e
  partidas por ritmo, contagens.
- `partidas <user> [max]` — partidas terminadas recentes (máx.
  300 por chamada): id, ritmo, resultado, jogadores com rating,
  abertura e lances em SAN. Sem cache, para sempre trazer as novas.
- `explorador <FEN> [masters|lichess]` — estatística por lance:
  partidas, % de vitória/empate/derrota, rating médio e nome da
  abertura. `masters` é a base de mestres; `lichess` é a base de
  jogadores (blitz/rapid/clássico, ratings 1600–2500).
- `avaliacao <FEN>` — avaliação em nuvem já calculada pelo
  Lichess: profundidade, nota em centipeões, mate se houver e a
  melhor linha. Posição sem avaliação guardada devolve 404 tratado.

Saída sempre JSON no stdout; erro em português/inglês curto no
stderr com exit 1.

## Rate limit e cache

- User-Agent identificável, intervalo mínimo de 1,1 s entre
  chamadas reais e cache local contido em
  `~/.cache/lichess-connector/` com validade de 1 hora (exceto
  `partidas`, que não usa cache).
- HTTP 429 vira mensagem limpa pedindo espera, sem quebrar; o
  cache continua respondendo. Observado em 2026-12-30: o endpoint
  de perfil respondeu 429 a partir deste IP sem token ("Use an
  oauth token to get more requests per minute"), enquanto
  partidas, explorador e avaliação responderam normalmente. O
  comando `perfil` está implementado e trata o limite; ele volta a
  responder quando a janela do Lichess liberar ou se um dia houver
  token guardado no cofre por decisão do usuário.

## Prova ao vivo (2026-12-30)

- `saude`: ok, base de mestres com 2.997.412 partidas na posição
  inicial.
- `partidas kbelludoo 3`: partidas reais terminadas do bot, ex.
  `G6YD5B0X` blitz, mate, BRS-Pro (BOT 2537) venceu kbelludoo
  (BOT 2466); `pzILRrPp`, kbelludoo (2478) venceu neryba (2296).
- `explorador` após 1.e4 (masters): 1.368.125 partidas; c5
  Siciliana 627.286 partidas, 30% brancas / 43% empate / 25%
  pretas; e5 332.635; e6 Francesa 158.336.
- `avaliacao` posição inicial: profundidade 75, +19 cp, melhor
  linha começando e2e4 e7e5 g1f3.
- `perfil kbelludoo`: HTTP 429 tratado com mensagem limpa, exit 1,
  sem travar os demais comandos.
