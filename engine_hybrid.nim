import std/[strutils, asyncdispatch]

const DllName = when defined(windows): "engine_core.dll" else: "./libengine_core.so"

# FFI Declarations
proc engine_init(mbvm_path: cstring, stockfish_path: cstring): bool {.importc, dynlib: DllName.}
proc engine_lookup_mbvm(moves: cstring): cstring {.importc, dynlib: DllName.}
proc engine_compute_best_move(moves: cstring, movetime_ms: cint): cstring {.importc, dynlib: DllName.}
proc engine_get_stats(out_symbols: ptr cint, out_moves: ptr cint, out_strings: ptr cint) {.importc, dynlib: DllName.}
proc engine_benchmark_db(iterations: cint): cdouble {.importc, dynlib: DllName.}
proc engine_free_string(str: cstring) {.importc, dynlib: DllName.}

type
  HybridEngine* = ref object
    mbvmPath*: string
    stockfishPath*: string
    isInitialized*: bool
    symbolsCount*: int
    movesCount*: int
    stringsCount*: int

var gHybridEngine*: HybridEngine

proc initHybridEngine*(mbvmPath: string = "chess.mbvmdb", stockfishPath: string = ""): HybridEngine =
  if gHybridEngine != nil and gHybridEngine.isInitialized:
    return gHybridEngine

  let eng = HybridEngine(
    mbvmPath: mbvmPath,
    stockfishPath: stockfishPath,
    isInitialized: false
  )

  let ok = engine_init(mbvmPath.cstring, stockfishPath.cstring)
  if ok:
    eng.isInitialized = true
    var syms, mvs, strs: cint
    engine_get_stats(addr syms, addr mvs, addr strs)
    eng.symbolsCount = int(syms)
    eng.movesCount = int(mvs)
    eng.stringsCount = int(strs)
    echo "⚡ [Hybrid Engine] Odin Core inicializado com sucesso via C-ABI FFI!"
    echo "   • Símbolos MBVM-DB: ", eng.symbolsCount
    echo "   • Aberturas / Lances Mapeados: ", eng.movesCount
    echo "   • StringPool: ", eng.stringsCount
  else:
    echo "⚠️ [Hybrid Engine] Falha ao inicializar Odin Core com '", mbvmPath, "'!"

  gHybridEngine = eng
  return eng

proc lookupMbvm*(eng: HybridEngine, moves: string): string =
  if eng == nil or not eng.isInitialized:
    return ""
  let cRes = engine_lookup_mbvm(moves.cstring)
  if cRes != nil:
    result = $cRes
    engine_free_string(cRes)
  else:
    result = ""

proc bestMove*(eng: HybridEngine, moves: string, movetimeMs: int): string =
  if eng == nil or not eng.isInitialized:
    return "e2e4"
  let cRes = engine_compute_best_move(moves.cstring, movetimeMs.cint)
  if cRes != nil:
    result = $cRes
    engine_free_string(cRes)
  else:
    result = "e2e4"

proc bestMoveAsync*(eng: HybridEngine, moves: string, movetimeMs: int): Future[string] {.async.} =
  # Yield non-blocking execution to event loop
  await sleepAsync(1)
  return eng.bestMove(moves, movetimeMs)

proc benchmarkDb*(eng: HybridEngine, iterations: int): float =
  if eng == nil or not eng.isInitialized:
    return 0.0
  return float(engine_benchmark_db(iterations.cint))
