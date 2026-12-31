#!/bin/sh
# Fase 4: jogos reais do Lichess + sparring ternaria x ternaria.
# Reproduz a partir dos arquivos ja baixados; downloads sao manuais
# pelos modos baixar/baixar-banco para respeitar rate limit.
set -e
cd "$(dirname "$0")"
export PATH="$HOME/.nimble/bin:$PATH"
nim c -d:release -d:ssl -d:fase3Include --mm:orc --threads:on \
  --hints:off --warnings:off -o:fase4 fase4.nim
./fase4 extrair
./fase4 selecionar
echo "Rotule os 4 shards no Daytona (rotular-daytona 0) e rode:"
echo "  ./fase4 montar && ./fase4 treinar 25 && ./fase4 partidas 5000"
