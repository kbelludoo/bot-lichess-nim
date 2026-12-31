# Banco de melhores jogadas — critério antes de medir (2026-12-30)

Ideia do usuário: abertura e meio de jogo consultam banco de melhores
jogadas; pensar fundo mesmo só no fim de jogo; guardar as melhores
jogadas para ficar mais rápido e poderoso com o tempo, em mbvm-db.

Critérios prévios desta fatia de prova:
1. Leitor do chess.mbvmdb (cópia do PC, 4,3 MB; o de 261 MB da
   Oracle fica intacto e sem ser tocado): pelo menos 15 das 20
   aberturas de prova com lance de banco legal, consulta média
   abaixo de 1 ms depois de carregado.
2. Cache companheiro melhores-jogadas.mbvmdb (arquivo novo, nunca
   sobrescreve o chess.mbvmdb): na repetição das mesmas aberturas,
   tempo de pensamento nosso pelo menos 30% menor que sem
   banco/cache, placar contra Stockfish 1600 não pior que o da
   condição sem banco por mais de 10 pontos percentuais
   (amostra pequena, declarar).
3. Zero lances ilegais, teto de registros com limpeza provada,
   chess.mbvmdb com hash idêntico antes e depois.
