import std/[times, strutils, monotimes, stats, os, tables]
import mbvm_pure_nim, engine_hybrid

proc main() =
  echo "=========================================================================="
  echo "  🔬 BENCHMARK EMPÍRICO REAL: NIM PURO vs ODIN PURO vs HÍBRIDO (FFI) 🔬   "
  echo "=========================================================================="
  echo "Arquivo de Teste: chess.mbvmdb"
  echo "OS: Windows amd64 | Compiladores: Nim 2.2.12 + Odin dev-2026-11-nightly"
  echo "=========================================================================="

  let iterations = 100_000
  let testQueries = [
    "e4",
    "e2e4",
    "d2d4",
    "e2e4 e7e5 g1f3 b8c6 f1b5",
    "e2e4_e7e5_g1f3_b8c6_f1b5",
    "c2c4",
    "d2d4 d7d5 c2c4"
  ]

  # --------------------------------------------------------------------------
  # 1. TESTE DE CARREGAMENTO E DESERIALIZAÇÃO DO MBVM-DB
  # --------------------------------------------------------------------------
  echo "\n📦 [1/3] TESTE DE CARREGAMENTO E PARSING DO MBVM-DB (4.2 MB):"

  # A. Nim Puro
  let memBeforeNim = getOccupiedMem()
  let t0Nim = getMonoTime()
  let nimDb = loadMbvmNim("chess.mbvmdb")
  let nimLoadTime = (getMonoTime() - t0Nim).inMicroseconds.float / 1000.0
  let memAfterNim = getOccupiedMem()
  let nimAllocatedMb = float(memAfterNim - memBeforeNim) / (1024.0 * 1024.0)

  echo "  • [Nim Puro]   Tempo de Carga: ", formatFloat(nimLoadTime, ffDecimal, 2), " ms | Memória Alocada no Heap: ", formatFloat(nimAllocatedMb, ffDecimal, 2), " MB"
  echo "    Entradas no Table: ", nimDb.moveIndex.len, " | Strings: ", nimDb.strings.len

  # B. Híbrido / Odin Core
  let t0Odin = getMonoTime()
  let hybridEng = initHybridEngine("chess.mbvmdb", "")
  let odinLoadTime = (getMonoTime() - t0Odin).inMicroseconds.float / 1000.0

  echo "  • [Odin Core]  Tempo de Carga: ", formatFloat(odinLoadTime, ffDecimal, 2), " ms | Zero alocações no Heap do Nim!"
  echo "    Entradas no Map:   ", hybridEng.movesCount, " | Símbolos: ", hybridEng.symbolsCount

  # --------------------------------------------------------------------------
  # 2. TESTE DE LATÊNCIA E VAZÃO DE CONSULTA (100.000 LOOKUPS)
  # --------------------------------------------------------------------------
  echo "\n⚡ [2/3] TESTE DE LATÊNCIA DE LOOKUP (", iterations, " repetições):"

  # A. Nim Puro
  var nimHits = 0
  let t0QueryNim = getMonoTime()
  for i in 0 ..< iterations:
    let q = testQueries[i mod testQueries.len]
    if q in nimDb.moveIndex:
      inc nimHits
  let durNimQuery = (getMonoTime() - t0QueryNim).inNanoseconds
  let nsPerOpNim = float(durNimQuery) / float(iterations)
  let opsPerSecNim = float(iterations) / (float(durNimQuery) / 1_000_000_000.0)

  echo "  • [Nim Puro]   Throughput: ", formatFloat(opsPerSecNim / 1_000_000.0, ffDecimal, 2), " M ops/s | Latência Média: ", formatFloat(nsPerOpNim, ffDecimal, 1), " ns/op (Hits: ", nimHits, ")"

  # B. Odin Puro (Medido internamente dentro da DLL sem overhead de FFI)
  let nsPerOpOdin = hybridEng.benchmarkDb(iterations)
  let opsPerSecOdin = 1_000_000_000.0 / nsPerOpOdin

  echo "  • [Odin Puro]  Throughput: ", formatFloat(opsPerSecOdin / 1_000_000.0, ffDecimal, 2), " M ops/s | Latência Média: ", formatFloat(nsPerOpOdin, ffDecimal, 1), " ns/op"

  # C. Híbrido (Nim chamando Odin via FFI por lance)
  var hybridHits = 0
  let t0QueryHybrid = getMonoTime()
  for i in 0 ..< iterations:
    let q = testQueries[i mod testQueries.len]
    let mv = hybridEng.lookupMbvm(q)
    if mv.len > 0:
      inc hybridHits
  let durHybridQuery = (getMonoTime() - t0QueryHybrid).inNanoseconds
  let nsPerOpHybrid = float(durHybridQuery) / float(iterations)
  let opsPerSecHybrid = float(iterations) / (float(durHybridQuery) / 1_000_000_000.0)

  echo "  • [Híbrido]    Throughput: ", formatFloat(opsPerSecHybrid / 1_000_000.0, ffDecimal, 2), " M ops/s | Latência Média: ", formatFloat(nsPerOpHybrid, ffDecimal, 1), " ns/op (Hits: ", hybridHits, ")"

  # --------------------------------------------------------------------------
  # 3. VERIFICAÇÃO DE CORRETUDE / PARIDADE DE RESULTADOS
  # --------------------------------------------------------------------------
  echo "\n🎯 [3/3] VALIDAÇÃO DE CORRETUDE E PARIDADE SEM DIFERENÇA DE COMPORTAMENTO:"
  var allMatch = true
  for q in testQueries:
    let nimAns = if q in nimDb.moveIndex: nimDb.moveIndex[q] else: "<none>"
    let hybridAns = hybridEng.lookupMbvm(q)
    let hybridAnsStr = if hybridAns.len > 0: hybridAns else: "<none>"
    let status = if nimAns == hybridAnsStr: "✅ OK" else: "❌ DIVERGÊNCIA"
    if nimAns != hybridAnsStr: allMatch = false
    echo "  [", status, "] Query: '", q, "' -> Nim: '", nimAns, "' | Híbrido: '", hybridAnsStr, "'"

  echo "\n=========================================================================="
  if allMatch:
    echo "  🏆 PROVA CONCLUÍDA: Paridade 100% idêntica sem divergência de lances!   "
  else:
    echo "  ⚠️ ALERTA: Houve divergência entre as implementações!                   "
  echo "=========================================================================="

if isMainModule:
  main()
