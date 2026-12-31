#!/bin/sh
# Reproduz a prova do banco de melhores jogadas (~25 min de partidas).
set -e
export PATH="$HOME/.nimble/bin:$PATH"
cd "$(dirname "$0")"
nim c -d:release -d:fase3Include --hints:off banco.nim
nim c -d:release -d:ssl -d:fase3Include --hints:off lichess.nim
./banco | tee resultado-prova.txt
./lichess | tee resultado-lichess.txt
