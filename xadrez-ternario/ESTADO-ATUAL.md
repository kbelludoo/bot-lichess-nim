# Estado atual — 2026-12-31

## Em linguagem simples

O bot do Lichess joga hoje com um conjunto de 4 redes ternárias G512
(média simples das 4), motor forte com acumulador incremental, livro
dos mestres e cache de melhores jogadas, pensando 50 mil nós por lance.

A primeira rodada do ciclo diário de aprendizado (2026-12-31) estudou
82 partidas novas do bot, partidas contra o Stockfish limitado a Elo
2000 (placar 33,8%, nível mantido) e auto-jogo de cada rede. A rede
candidata passou nas duas provas combinadas: erro 91,95 cp contra
92,17 cp da anterior no mesmo teste de 40 mil posições, e 50,0% em
40 partidas pareadas contra o conjunto anterior, zero lances ilegais.
Ela foi instalada no bot no mesmo dia.

## Formatos de conta (2026-12-31)

Teste com os pesos reais, checksum idêntico nos três formatos
(`formatos/resultado-formatos.txt` e `formatos/resultado-expansao.txt`):

- Int8 + tabela de contribuição (formato atual do bot): 772 mil
  avaliações/s no modo incremental, 2.082 KB de trabalho.
- Planos de bits (+1 e -1 separados, zero deduzido) com expansão em
  vetor AVX-512: 777 mil/s, 929 KB — empatou e passou por margem
  fina, com menos da metade da memória.
- A VPS onde o bot roda é um AMD EPYC Zen1, sem AVX-512, então lá o
  int8 segue sendo o formato certo. Planos com expansão valem em CPU
  moderna.

## Pesos

Pesos, dataset e binários não entram no histórico do Git. Os pesos
atuais do conjunto (erro 91,95 cp) vão para a próxima release, quando
o dono decidir publicar; a v0.1.0 ainda traz os pesos antigos
(G512 sozinha, erro 99,1 cp).

O Stockfish entra só como professor e oponente externo, via UCI, em
processo separado. Nenhum código nem peso dele entra na nossa rede.
