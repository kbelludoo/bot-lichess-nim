#!/bin/sh
# Um comando reproduz o experimento inteiro (semente fixa):
#   ./rodar.sh
# Compila o Nim puro e roda: gera dados, treina A/B/C/D, mede no teste
# e escreve pesos_A.bin, pesos_B.bin, pesos_C.bin, pesos_D.bin aqui.
set -e
cd "$(dirname "$0")"
export PATH="$HOME/.nimble/bin:$PATH"
nim c -d:release --opt:speed --hints:off -o:experimento experimento.nim
./experimento "$@"
