## Partidas de relogio com e sem ponderacao contra Stockfish 1600.
## Nosso motor: movetime fixo por lance. Stockfish: movetime maior
## (e o tempo em que ponderamos). Uso:
##   ponder-bancada <sem|com> <pesos> <opIni> <opQtd>
## Compilar: nim c -d:release -d:fase3Include --opt:speed ponder-bancada.nim
include motor_ponder

type PStats = object
  ourMoves: int
  depthSum: int
  nodesSum: int64
  replySecs: float   # tempo do nosso relogio por lance
  ponderTries: int
  ponderHits: int
  hitDepthSum: int
  hitMoves: int

proc cpuSecs(pid: int): float =
  ## utime+stime do processo em segundos (clock ticks de 100 Hz).
  try:
    let parts = readFile("/proc/" & $pid & "/stat").splitWhitespace()
    (parseInt(parts[13]) + parseInt(parts[14])).float / 100.0
  except CatchableError:
    0.0

proc logSend(e: var UciEngine, line: string) =
  writeLine(stderr, ">> " & e.spec.name & ": " & line[0 ..< min(line.len, 80)])
  flushFile(stderr)
  e.sendLine(line)

proc readBest(e: var UciEngine, st: var PStats,
              countStats: bool): tuple[move, ponder: string] =
  while true:
    let line = e.readLineTimeout(20000)
    if line.startsWith("info depth") and countStats:
      let parts = line.splitWhitespace()
      for i in 0 ..< parts.len - 1:
        if parts[i] == "depth":
          st.depthSum += parseInt(parts[i + 1])
        elif parts[i] == "nodes":
          st.nodesSum += parseInt(parts[i + 1])
    elif line.startsWith("bestmove"):
      let parts = line.splitWhitespace()
      writeLine(stderr, "<< " & e.spec.name & ": " & line)
      flushFile(stderr)
      result.move = parts[1]
      if parts.len >= 4 and parts[2] == "ponder":
        result.ponder = parts[3]
      return

proc askClock(e: var UciEngine, fen: string, moves: seq[string],
              movetimeMs: int, st: var PStats,
              countStats: bool): tuple[move, ponder: string] =
  var pos = "position fen " & fen
  if moves.len > 0: pos &= " moves " & moves.join(" ")
  logSend(e, pos)
  let t0 = epochTime()
  logSend(e, "go movetime " & $movetimeMs)
  result = readBest(e, st, countStats)
  if countStats:
    inc st.ourMoves
    st.replySecs += epochTime() - t0

proc playClock(ponderOn: bool, pesos: string, opIni, opQtd: int): int =
  let ourMs = 100
  let sfMs = 300
  var ours = startEngine(EngSpec(
    name: "nossa-ponder",
    cmd: getAppDir() / "motor_ponder",
    args: @["engine", "--juiza=X", "--pesos=" & pesos]))
  var sf = startEngine(EngSpec(
    name: "Stockfish1600", cmd: "/usr/games/stockfish",
    options: @[("Threads", "1"), ("Hash", "16"),
               ("UCI_LimitStrength", "true"), ("UCI_Elo", "1600")]))
  let cpu0 = cpuSecs(ours.p.processID)
  var stats: PStats
  var w, d, l = 0
  let t0 = epochTime()
  for oi in opIni ..< opIni + opQtd:
    let (name, fen) = Openings[oi]
    for ourWhite in [true, false]:
      var state = parseFen(fen)
      var moves: seq[string] = @[]
      var keys = @[positionKey(state)]
      ours.newGame(); sf.newGame()
      var score = ""
      var reason = ""
      var ponderMove = ""
      var pondering = false
      while true:
        let legal = legalMoves(state)
        if legal.len == 0:
          if inCheck(state, state.white):
            score = if state.white: "0-1" else: "1-0"
            reason = "xeque-mate"
          else:
            score = "1/2-1/2"; reason = "afogamento"
          break
        if state.halfmove >= 100:
          score = "1/2-1/2"; reason = "50 lances"; break
        if insufficientMaterial(state):
          score = "1/2-1/2"; reason = "material"; break
        if moves.len >= 200:
          score = "1/2-1/2"; reason = "teto 200 meios"; break
        let ourTurn = state.white == ourWhite
        var uci = ""
        if ourTurn:
          if pondering:
            # oponente ja jogou (lance esta em moves); decide hit/miss
            let oppMove = moves[^1]
            inc stats.ponderTries
            if oppMove == ponderMove:
              inc stats.ponderHits
              let tHit = epochTime()
              let depthBefore = stats.depthSum
              logSend(ours, "ponderhit")
              let r = readBest(ours, stats, true)
              uci = r.move
              ponderMove = r.ponder
              inc stats.ourMoves
              inc stats.hitMoves
              stats.hitDepthSum += stats.depthSum - depthBefore
              stats.replySecs += epochTime() - tHit
            else:
              logSend(ours, "stop")
              discard readBest(ours, stats, false)
              let r = askClock(ours, fen, moves, ourMs, stats, true)
              uci = r.move
              ponderMove = r.ponder
            pondering = false
          else:
            let r = askClock(ours, fen, moves, ourMs, stats, true)
            uci = r.move
            ponderMove = r.ponder
        else:
          var dummy: PStats
          let r = askClock(sf, fen, moves, sfMs, dummy, false)
          uci = r.move
        var found = false
        for m in legal:
          if moveToUci(m) == uci:
            state = makeMove(state, m)
            found = true
            break
        if not found:
          echo &"ILEGAL {name}: {uci} em {toFen(state)}"
          return 1
        moves.add uci
        let key = positionKey(state)
        keys.add key
        if keys.count(key) >= 3:
          score = "1/2-1/2"; reason = "tripla repeticao"
          if pondering:
            logSend(ours, "stop")
            discard readBest(ours, stats, false)
            pondering = false
          break
        # depois do nosso lance, pondera na resposta prevista
        if ourTurn and ponderOn and ponderMove.len > 0 and
           legalMoves(state).len > 0:
          var pos = "position fen " & fen & " moves " &
                    moves.join(" ") & " " & ponderMove
          logSend(ours, pos)
          logSend(ours, "go ponder movetime " & $ourMs)
          pondering = true
      if pondering:
        logSend(ours, "stop")
        discard readBest(ours, stats, false)
      let ourScore = if score == "1/2-1/2": 0.5
                     elif (score == "1-0") == ourWhite: 1.0
                     else: 0.0
      if ourScore == 1.0: inc w
      elif ourScore == 0.5: inc d
      else: inc l
      let lado = if ourWhite: "brancas" else: "pretas"
      echo &"{name} {lado}: {score} " &
           &"({reason}, {moves.len} meios) | {w}V {d}E {l}D"
      flushFile(stdout)
  let cpu = cpuSecs(ours.p.processID) - cpu0
  closeEngine(ours); closeEngine(sf)
  let games = w + d + l
  let pct = 100.0 * (w.float + 0.5 * d.float) / games.float
  let hitPct = if stats.ponderTries > 0:
                 100.0 * stats.ponderHits.float /
                   stats.ponderTries.float
               else: 0.0
  let modo = if ponderOn: "com" else: "sem"
  echo &"RESUMO ponder={modo} jogos={games} " &
       &"V={w} E={d} D={l} pct={pct:.1f} lances={stats.ourMoves} " &
       &"profMedia={stats.depthSum.float / max(stats.ourMoves, 1).float:.2f} " &
       &"nosPorLance={stats.nodesSum div max(stats.ourMoves, 1)} " &
       &"msRelogioPorLance={1000.0 * stats.replySecs / max(stats.ourMoves, 1).float:.0f} " &
       &"ponderTentativas={stats.ponderTries} acertos={stats.ponderHits} " &
       &"acertoPct={hitPct:.1f} " &
       &"profMediaAcerto={stats.hitDepthSum.float / max(stats.hitMoves, 1).float:.2f} " &
       &"cpuMotorS={cpu:.1f} paredeS={epochTime() - t0:.0f} ilegais=0"
  0

when isMainModule:
  let args = commandLineParams()
  if args.len < 4:
    echo "uso: ponder-bancada <sem|com> <pesos> <opIni> <opQtd>"
    quit(1)
  quit(playClock(args[0] == "com", args[1], parseInt(args[2]),
                 parseInt(args[3])))
