#!/bin/bash
# Fase 2 inteira: compila o motor Nim, roda perft, piloto de
# velocidade e os confrontos oficiais, gravando resultado-fase2.txt
# (saida completa) e partidas-fase2.txt (partida a partida).
# Exit 0 somente se perft/aberturas passarem e nao houver lance
# ilegal nem travamento; o criterio cientifico (C >= 40% contra A)
# e leitura do resultado, nao falha de checagem.
set -o pipefail
export PATH="$HOME/.nimble/bin:$PATH"
cd "$(dirname "$0")"
if [ ! -x /usr/games/stockfish ]; then
  echo "Stockfish nao encontrado em /usr/games/stockfish;"
  echo "tentando reinstalar (pacote do Ubuntu, pode sumir em troca de VM)"
  apt-get update -qq || true
  DEBIAN_FRONTEND=noninteractive apt-get install -y stockfish || true
fi
nim c -d:release --hints:off --warnings:off -o:motor motor.nim || exit 1
./motor partidas 2>&1 | tee resultado-fase2.txt
exit "${PIPESTATUS[0]}"
