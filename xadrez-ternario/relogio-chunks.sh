#!/bin/bash
# Pedaços curtos no Daytona (exec longo cai por conexao fechada
# depois de ~5 min): cada job roda < ~3,5 min de parede.
# Uso: ./relogio-chunks.sh
set -u
cd "$(dirname "$0")"
CONN="$HOME/workspace/custom-connectors/custom.daytona/bin/daytona_connector"

job() {
  local ms="$1" elo="$2" ini="$3" qtd="$4"
  local rot="relogio-${ms}-${elo}-${ini}"
  local res="resultado-${rot}.txt"
  if [ -s "$res" ] && grep -q "^RESUMO" "$res"; then
    echo "pula $rot (ja tem RESUMO)"
    return 0
  fi
  "$CONN" treino ./relogio-daytona ./pesos_C4v.bin 600 1800 2 8192 \
    "./$res" "./pesos-${rot}-dummy.bin" -- /bin/sh -c \
    "chmod +x /tmp/fase3-daytona && /tmp/fase3-daytona partidas $ms $elo $ini $qtd > /tmp/resultado-daytona.txt 2>&1; echo exit=\$? >> /tmp/resultado-daytona.txt; cp /tmp/resultado-daytona.txt /tmp/pesos-daytona.bin" \
    > "daytona-${rot}.log" 2>&1
  echo "job $rot exit=$? $(grep -c '^RESUMO' "$res" 2>/dev/null) resumo"
}
export -f job
export CONN

{
  # 200 ms cheio: pedaço 0..4 ja fechou, faltam 5..19
  for ini in 5 10 15; do echo "200 0 $ini 5"; done
  # 1000 ms cheio: 1 abertura por job (2 partidas)
  for ini in $(seq 0 19); do echo "1000 0 $ini 1"; done
  # degraus com Elo limitado a 200 ms
  for elo in 2000 2400; do
    for ini in 0 5 10 15; do echo "200 $elo $ini 5"; done
  done
} | xargs -P 8 -L 1 bash -c 'job "$@"' _

echo "== RESUMOS =="
grep -h "^RESUMO" resultado-relogio-*.txt 2>/dev/null | sort
