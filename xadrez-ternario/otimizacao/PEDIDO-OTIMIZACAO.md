# Otimização do Stockfish ternário: mais rápido e melhor, ainda leve

Diretriz do usuário (2026-12-30): focar em deixar o Stockfish
ternário o mais rápido e melhor possível, apostando que ainda fica
mais leve que o original. Nada entra no bot sem prova.

Base: `troca-lichess/motor_ternario.nim` (o que joga no bot, mira
50 mil nós/lance com guarda de relógio), rede C4v 128 (erro
106,6 cp, ~380 mil avaliações/s, busca ~180 mil nós/s aqui).
G512 fez 99,1 cp a 119 mil avaliações/s. Profundidade: 50 mil nós
fez 85% contra Stockfish 1600 a 5 mil nós.

## Critério (escrito antes de medir)

1. **Perfil com número**: onde o tempo vai hoje (avaliação, geração
   de lances, ordenação, alocação, empate/repetição), medido na
   bancada fixa de 20 posições de meio-jogo.
2. **Velocidade**: pelo menos **2x nós/s** na mesma bancada, mesmos
   nós por posição, **sem mudar a nota de nenhuma posição** —
   provado por teste de igualdade (avaliação incremental contra
   avaliação cheia em árvore de lances, e mesma assinatura de busca:
   lance, nota, profundidade e nós por posição da bancada).
3. **Força**: poda/extensão clássica que faltar, medida em partidas
   contra Stockfish 1600 nos mesmos nós de antes e depois
   (20 aberturas pareadas, 40 partidas por versão), mais confronto
   direto novo contra antigo nos mesmos nós. Zero lances ilegais.
4. **Leveza contra o original**: binário+pesos, memória e CPU
   estimados/medidos contra Stockfish 16 (binário de ~40 MB com
   NNUE embutida, ~15% de um núcleo na Oracle com teto de 70%).
   A aposta do usuário passa se o nosso continuar ordens de
   grandeza menor em disco/memória e não passar do teto de CPU
   mirando 50 mil nós/lance.

Tudo em Nim puro. Stockfish só oponente externo via UCI.
