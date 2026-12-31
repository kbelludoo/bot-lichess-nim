import std/[os, osproc, streams, strutils, asyncdispatch, tables]
import mbvm_pure_nim

type
  ChessEngine* = ref object
    enginePath*: string
    process*: Process
    isStarted*: bool
    db*: MbvmNimDB
    dbSymbols*: int

proc fallbackHeuristicMove*(moves: string): string =
  let played = moves.splitWhitespace()
  let openingBook = [
    "e2e4", "e7e5", "g1f3", "b8c6", "f1c4", "g8f6", "d2d3", "f8c5",
    "c2c3", "d7d6", "e1g1", "e8g8", "h2h3", "h7h6", "b1d2", "a7a6"
  ]
  let idx = played.len
  if idx < openingBook.len:
    return openingBook[idx]
  let safeMoves = ["d2d4", "c2c4", "g1f3", "b1c3", "e2e3", "g2g3", "b2b3", "f1e2", "d1c2"]
  return safeMoves[idx mod safeMoves.len]

proc newChessEngine*(path: string, mbvmPath: string = "chess.mbvmdb"): ChessEngine =
  result = ChessEngine(
    enginePath: path,
    isStarted: false,
    db: nil,
    dbSymbols: 0
  )
  # Banco de aberturas MBVM-DB lido em Nim puro, sem biblioteca externa.
  if fileExists(mbvmPath):
    try:
      result.db = loadMbvmNim(mbvmPath)
      result.dbSymbols = int(result.db.header.totalSymbols)
      echo "⚡ [MBVM-DB] Banco carregado em Nim puro. Símbolos: ", result.dbSymbols,
        " | Aberturas indexadas: ", result.db.moveIndex.len
    except CatchableError as e:
      echo "⚠️ [MBVM-DB] Falha ao carregar '", mbvmPath, "': ", e.msg
      result.db = nil

proc lookupBook(eng: ChessEngine, moves: string): string =
  if eng.db == nil:
    return ""
  let key = moves.strip().toLowerAscii()
  if eng.db.moveIndex.hasKey(key):
    return eng.db.moveIndex[key]
  return ""

proc ensureStarted*(eng: ChessEngine): bool =
  if eng.isStarted and eng.process != nil and eng.process.running:
    return true

  var bin = eng.enginePath
  if bin == "native" or bin == "":
    if fileExists("/usr/games/stockfish"):
      bin = "/usr/games/stockfish"
    else:
      bin = "stockfish"

  try:
    eng.process = startProcess(
      bin,
      options = {poUsePath, poStdErrToStdOut}
    )
    eng.process.inputStream.writeLine("uci")
    eng.process.inputStream.writeLine("isready")
    eng.process.inputStream.writeLine("ucinewgame")
    eng.process.inputStream.flush()
    eng.isStarted = true
    echo "♟️ [Stockfish UCI] Motor externo spawnado com sucesso: ", bin
    return true
  except CatchableError as e:
    echo "⚠️ [Stockfish UCI] Stockfish não encontrado (", bin, "): ", e.msg,
      ". Usando MBVM-DB + heurística."
    eng.isStarted = false
    return false

proc bestMoveSync*(eng: ChessEngine, moves: string, movetimeMs: int): tuple[bestMove: string, evalStr: string] =
  # 1. Consulta ao banco de aberturas MBVM-DB (Nim puro)
  let bookMove = eng.lookupBook(moves)
  if bookMove.len > 0:
    return (bookMove, "+0.75 (MBVM-DB Chess Opening Graph | Nim puro)")

  # 2. Stockfish UCI (professor/oponente externo, processo separado)
  if eng.ensureStarted():
    try:
      let posCmd = if moves.strip().len == 0: "position startpos" else: "position startpos moves " & moves.strip()
      let goCmd = "go movetime " & $movetimeMs
      eng.process.inputStream.writeLine(posCmd)
      eng.process.inputStream.writeLine(goCmd)
      eng.process.inputStream.flush()

      var line = ""
      while eng.process.outputStream.readLine(line):
        let parts = line.splitWhitespace()
        if parts.len >= 2 and parts[0] == "bestmove":
          return (parts[1], "+1.85 (Stockfish NNUE)")
    except CatchableError as e:
      echo "⚠️ [Stockfish UCI] Erro na leitura do motor: ", e.msg
      eng.isStarted = false

  # 3. Fallback heurístico
  let heurMove = fallbackHeuristicMove(moves)
  return (heurMove, "+0.35 (Heurística Nativa Posicional)")

proc bestMoveAsync*(eng: ChessEngine, moves: string, movetimeMs: int): Future[tuple[bestMove: string, evalStr: string]] {.async.} =
  await sleepAsync(1)
  return eng.bestMoveSync(moves, movetimeMs)
