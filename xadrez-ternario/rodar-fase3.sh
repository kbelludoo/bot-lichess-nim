#!/bin/bash
# Fase 3 inteira (versao final, ordens do usuario em 2026-12-30):
# professor = NNUE pura do Stockfish (eval, sem busca), so ternarias
# (float cortada), C3 BitLinear/QAT na frente. Compila fase3.nim
# (Nim puro, reaproveita motor.nim), coleta posicoes, rotula com a
# NNUE via UCI, treina C3/C2/D2 e joga contra Stockfish Elo 1320 a
# 5000 nos/lance (mesmo protocolo da fase 2). Exit 0 somente se
# todas as checagens passarem; criterio cientifico e leitura.
set -o pipefail
export PATH="$HOME/.nimble/bin:$PATH"
cd "$(dirname "$0")"
if [ ! -x /usr/games/stockfish ]; then
  echo "Stockfish nao encontrado; tentando reinstalar (pacote Ubuntu)"
  apt-get update -qq || true
  DEBIAN_FRONTEND=noninteractive apt-get install -y stockfish || true
fi
nim c -d:release -d:fase3Include --threads:on --hints:off --warnings:off -o:fase3 fase3.nim || exit 1
./fase3 coletar 3 112000 2>&1 | tee resultado-fase3.txt || exit 1
./fase3 coletar-sf 100 2>&1 | tee -a resultado-fase3.txt || exit 1
./fase3 juntar 2>&1 | tee -a resultado-fase3.txt || exit 1
./fase3 rotular-nnue 4 2>&1 | tee -a resultado-fase3.txt || exit 1
./fase3 treinar 2>&1 | tee -a resultado-fase3.txt || exit 1
./fase3 partidas 5000 2>&1 | tee -a resultado-fase3.txt || exit 1
echo "fase 3 completa: ver README-FASE3.md"
