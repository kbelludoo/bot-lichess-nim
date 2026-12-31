#!/bin/bash
# Prova de forca: mesmos nos antes/depois contra Stockfish 1600
# (20 mil nossos x 5 mil dele) e duelo direto forte x base (20 mil).
set -u
cd "$(dirname "$0")"
P="$PWD/pesos_C4v.bin"
for ini in 0 5 10 15; do
  ./bancada_base sf "$PWD/motor_base" "$P" 20000 5000 $ini 5 base-sf-$ini > partidas-base-sf-$ini.txt 2>&1 &
  ./bancada_forte sf "$PWD/motor_forte" "$P" 20000 5000 $ini 5 forte-sf-$ini > partidas-forte-sf-$ini.txt 2>&1 &
  ./bancada_forte duelo "$PWD/motor_forte" "$P" "$PWD/motor_base" "$P" 20000 $ini 5 forte-base-$ini > partidas-forte-base-$ini.txt 2>&1 &
done
wait
grep -h "^RESUMO" partidas-*.txt
echo PARTIDAS_FIM
