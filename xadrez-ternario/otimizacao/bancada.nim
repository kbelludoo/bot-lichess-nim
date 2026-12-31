## Bancada fixa da otimizacao: mesmas 20 posicoes de meio-jogo
## (geradas uma vez com o motor base) para base, rapido e forte.
## Compilar: nim c -d:release -d:fase3Include --opt:speed bancada.nim
##           nim c -d:release -d:fase3Include -d:rapido ... (motor_rapido)
##           nim c -d:release -d:fase3Include -d:forte ... (motor_forte)
when defined(forte):
  include motor_forte
elif defined(rapido):
  include motor_rapido
else:
  include motor_base
  proc genPseudoSeq(st: State, moves: var seq[Move]) =
    genPseudo(st, moves)

const BenchFens: array[20, (string, string)] = [
  ("inicial", "r1b1k2r/ppp2ppp/2nqpn2/3p4/3P3P/P7/1PP1PPP1/R1BQKBNR w KQkq - 0 7"),
  ("Ruy Lopez", "2b1kbnr/rpp2pp1/p1p4p/8/8/3N1K2/PPPP1PPP/RNB4R w k - 0 10"),
  ("Siciliana Najdorf", "1r1qk2r/1p2pp1p/p1npb3/6Q1/2B1N3/2b5/PPP2PPP/R1B1K2R w KQk - 7 12"),
  ("Francesa", "1rb1k2r/ppp2ppp/2nbp3/1N1p2B1/3P2qP/3B1N2/PPP2PP1/R2QK2R w KQk - 9 11"),
  ("Caro-Kann", "rn2k1nr/pp3ppp/2p5/3q1b2/4p3/2P1BN2/PP2BPPP/R2QK2R w KQkq - 2 11"),
  ("Gambito da Dama recusado", "rnbbk2r/pp3ppp/4p3/2p5/2NP4/5N2/PP1qPPPP/R3KB1R w KQkq - 0 11"),
  ("India do Rei", "r1b1k2r/pp1nppb1/2np2pp/2pP4/Q1P1PP2/P1N1B3/1q4PP/2R1KBNR w Kkq - 2 11"),
  ("Inglesa", "r1b1k2r/ppp3pp/2nb4/5pN1/4p3/2P3P1/PP2PPBP/R1B1K2R w kq - 2 11"),
  ("Londres", "r1b2rk1/p3bppp/1qp1pn2/3pB3/3P4/5N2/PPPN1PPP/R2Q1RK1 w - - 3 11"),
  ("Italiana", "1rbqk2r/p1p2p2/1bpp1n1p/4p1p1/3PP2B/2P2N1P/PP3PP1/RN1QK2R w KQk - 0 11"),
  ("Escandinava", "rnb1k2r/ppp2p1p/3b1p2/q3p3/3P3P/2NB1N1R/PPP2PP1/R2QK3 w Qkq - 0 10"),
  ("Pirc", "rnb1k2r/pp2ppbp/2p3p1/P7/1q1P4/2N1PN2/1PP3PP/R2QKB1R w KQkq - 1 11"),
  ("Eslava", "r1bqk2r/p4pp1/n1pbpn1p/8/NpNP4/P7/1P2PPPP/R1BQKB1R w KQkq - 1 11"),
  ("Nimzo-India", "r1b2rk1/pppn1ppp/5q2/3p4/3Pn2P/2PBPN2/PB3PP1/R2QK2R w KQ - 0 11"),
  ("Petroff", "1rb1k2r/ppp1bp1p/2np4/8/3P4/5N2/PPP2PPP/RN2KB1R w KQk - 2 10"),
  ("Holandesa", "1rbqk2r/ppp3pp/2n1p3/3n1p2/3P4/P4NP1/1P2PPBP/RN1Q1RK1 w k - 3 11"),
  ("Benoni", "r1b2k1r/pp2bpp1/1q1p1n1p/2pPn3/4PN1P/P1NQ4/1P3PP1/R1B1KB1R w KQ - 7 12"),
  ("Gambito do Rei aceito", "1rb1k1nr/ppp1qp1p/7b/3PQ3/3P1ppP/2N5/PPP3P1/R1B1KB1R w KQk - 1 10"),
  ("Catala", "r1b1k2r/ppp2ppp/2n2q2/8/3P4/6P1/PP3PBP/R2QK1NR w KQkq - 0 11"),
  ("Grunfeld", "1rb1k2r/ppp3bp/2n1qpp1/8/3P4/Q1P2N2/PB2PPPP/R3KB1R w KQk - 0 12")]

proc benchSearch(pesos: string, nodes, reps: int): int =
  let net = loadNet(pesos)
  var totalSecs = 0.0
  var totalNodes = 0'i64
  var depthSum = 0
  for rep in 0 ..< reps:
    for (name, fen) in BenchFens:
      let state = parseFen(fen)
      var s = Searcher(net: net, history: @[state.hash],
                       tt: newSeq[TTEntry](1 shl 18))
      let t0 = epochTime()
      let r = searchRoot(s, state, nodes)
      let dt = epochTime() - t0
      totalSecs += dt
      totalNodes += r.nodes
      depthSum += r.depth
      if rep == 0:
        echo &"pos {name}: lance={moveToUci(r.move)} nota={r.score} " &
             &"prof={r.depth} nos={r.nodes} ms={dt * 1000:.1f}"
  echo &"BENCH pesos={pesos.extractFilename} nos={nodes} " &
       &"posicoes={20 * reps} tempoS={totalSecs:.3f} " &
       &"nosPorSegundo={int(totalNodes.float / totalSecs)} " &
       &"profMedia={depthSum.float / (20 * reps).float:.2f}"
  0

proc benchEval(pesos: string, reps: int): int =
  let net = loadNet(pesos)
  var states: seq[State] = @[]
  for (_, fen) in BenchFens: states.add parseFen(fen)
  var acc = 0
  let t0 = epochTime()
  for rep in 0 ..< reps:
    for st in states: acc += evalWhite(net, st)
  let dt = epochTime() - t0
  echo &"EVAL pesos={pesos.extractFilename} H={net.H} " &
       &"avaliacoes={reps * 20} tempoS={dt:.3f} " &
       &"avalPorSegundo={int((reps * 20).float / dt)} soma={acc}"
  0

proc benchMicro(pesos: string): int =
  ## Perfil por pecas: custo isolado de avaliar, gerar+ordenar e
  ## fazer+conferir legalidade, nas mesmas posicoes.
  let net = loadNet(pesos)
  var states: seq[State] = @[]
  for (_, fen) in BenchFens: states.add parseFen(fen)
  # gerar + ordenar
  var s = Searcher(net: net, history: @[states[0].hash])
  var sink = 0
  var t0 = epochTime()
  for rep in 0 ..< 20000:
    for st in states:
      var moves: seq[Move] = @[]
      genPseudoSeq(st, moves)
      orderMoves(s, st, moves, 3, Move(fromSq: -1, toSq: -1, promo: 0))
      sink += moves.len + moves[0].toSq
  var dt = epochTime() - t0
  echo &"MICRO gerar+ordenar: {int(400000.0 / dt)}/s sink={sink}"
  # fazer lance + legalidade (como a busca antiga fazia: 2x makeMove)
  sink = 0
  t0 = epochTime()
  for rep in 0 ..< 20000:
    for st in states:
      var moves: seq[Move] = @[]
      genPseudoSeq(st, moves)
      for m in moves:
        if isLegalAfter(st, m):
          let ns = makeMove(st, m)
          sink += ns.board[m.toSq].int
  dt = epochTime() - t0
  echo &"MICRO gerar+legal+fazer: {int(400000.0 / dt)} posicoes/s sink={sink}"
  # empate/repeticao como a busca chama
  sink = 0
  var hist: seq[uint64] = @[]
  for i in 0 ..< 80: hist.add uint64(i * 2654435761)
  var s2 = Searcher(net: net, history: hist)
  s2.path = hist[0 ..< 12]
  t0 = epochTime()
  for rep in 0 ..< 200000:
    for st in states:
      if isDrawish(s2, st): inc sink
  dt = epochTime() - t0
  echo &"MICRO isDrawish: {int(4000000.0 / dt)}/s sink={sink}"
  0

# ---------------------------------------------------------- partidas
type Stats = object
  ourMoves: int
  ourSecs: float
  ourDepthSum: int
  ourNodesSum: int64

proc askMove(e: var UciEngine, fen: string, moves: seq[string],
             nodes: int, isOurs: bool, st: var Stats): string =
  var pos = "position fen " & fen
  if moves.len > 0: pos &= " moves " & moves.join(" ")
  e.sendLine(pos)
  let t0 = epochTime()
  e.sendLine("go nodes " & $nodes)
  while true:
    let line = e.readLineTimeout(120000)
    if line.startsWith("info depth") and isOurs:
      let parts = line.splitWhitespace()
      for i in 0 ..< parts.len - 1:
        if parts[i] == "depth":
          st.ourDepthSum += parseInt(parts[i + 1])
        elif parts[i] == "nodes":
          st.ourNodesSum += parseInt(parts[i + 1])
    elif line.startsWith("bestmove"):
      if isOurs:
        inc st.ourMoves
        st.ourSecs += epochTime() - t0
      return line.splitWhitespace()[1]

proc playVs(first, second: EngSpec, firstNodes, secondNodes,
            opIni, opQtd: int, label: string): int =
  ## first x second, aberturas pareadas (cada abertura dos dois lados).
  var a = startEngine(first)
  var b = startEngine(second)
  var w, d, l = 0
  var stats: Stats
  let t0 = epochTime()
  for oi in opIni ..< opIni + opQtd:
    let (name, fen) = Openings[oi]
    for firstWhite in [true, false]:
      var state = parseFen(fen)
      var moves: seq[string] = @[]
      var keys = @[positionKey(state)]
      a.newGame(); b.newGame()
      var score = ""
      var reason = ""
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
        let firstTurn = state.white == firstWhite
        let uci = if firstTurn:
                    askMove(a, fen, moves, firstNodes, true, stats)
                  else:
                    askMove(b, fen, moves, secondNodes, false, stats)
        var found = false
        for m in legal:
          if moveToUci(m) == uci:
            state = makeMove(state, m)
            found = true
            break
        if not found:
          echo &"ILEGAL {label} {name}: {uci} em {toFen(state)}"
          return 1
        moves.add uci
        let key = positionKey(state)
        keys.add key
        if keys.count(key) >= 3:
          score = "1/2-1/2"; reason = "tripla repeticao"; break
      let firstScore = if score == "1/2-1/2": 0.5
                       elif (score == "1-0") == firstWhite: 1.0
                       else: 0.0
      if firstScore == 1.0: inc w
      elif firstScore == 0.5: inc d
      else: inc l
      let lado = if firstWhite: "brancas" else: "pretas"
      echo &"{label} {name} {lado}: " &
           &"{score} ({reason}, {moves.len} meios) | {w}V {d}E {l}D"
      flushFile(stdout)
  closeEngine(a); closeEngine(b)
  let games = w + d + l
  let pct = 100.0 * (w.float + 0.5 * d.float) / games.float
  echo &"RESUMO {label} jogos={games} V={w} E={d} D={l} pct={pct:.1f} " &
       &"lances={stats.ourMoves} tempoS={stats.ourSecs:.2f} " &
       &"msPorLance={1000.0 * stats.ourSecs / max(stats.ourMoves, 1).float:.1f} " &
       &"profMedia={stats.ourDepthSum.float / max(stats.ourMoves, 1).float:.2f} " &
       &"paredeS={epochTime() - t0:.1f} ilegais=0"
  0

proc ourSpecBin(bin, pesos, name: string): EngSpec =
  EngSpec(name: name, cmd: bin,
          args: @["engine", "--juiza=X", "--pesos=" & pesos])

proc sfSpec1600(): EngSpec =
  EngSpec(name: "Stockfish1600",
          cmd: getEnv("STOCKFISH_PATH", "/usr/games/stockfish"),
          options: @[("Threads", "1"), ("Hash", "16"),
                     ("UCI_LimitStrength", "true"),
                     ("UCI_Elo", "1600")])

when defined(rapido) or defined(forte):
  proc igualdade(pesos: string): int =
    ## Acumulador incremental contra avaliacao cheia em toda a
    ## arvore de lances legais ate profundidade 3, das 20 posicoes
    ## da bancada e das 20 aberturas. Nota tem que ser identica.
    let net = loadNet(pesos)
    var checked = 0
    var bad = 0
    proc walk(st: State, acc: array[512, int16], depth: int) =
      inc checked
      let viaAcc = evalFromAcc(net, acc)
      let viaFull = evalWhite(net, st)
      if viaAcc != viaFull:
        inc bad
        if bad <= 5:
          echo &"DIVERGE {toFen(st)} acc={viaAcc} cheia={viaFull}"
      if depth == 0: return
      var list: MoveList
      genPseudo(st, list)
      for i in 0 ..< list.len:
        let m = list.moves[i]
        let child = makeMove(st, m)
        if isAttacked(child.board,
                      int(if st.white: child.wk else: child.bk),
                      not st.white):
          continue
        var childAcc: array[512, int16]
        accDelta(net, acc, childAcc, st, m)
        walk(child, childAcc, depth - 1)
    for (_, fen) in BenchFens:
      let st = parseFen(fen)
      var acc: array[512, int16]
      computeAcc(net, st, acc)
      walk(st, acc, 3)
    for (_, fen) in Openings:
      let st = parseFen(fen)
      var acc: array[512, int16]
      computeAcc(net, st, acc)
      walk(st, acc, 3)
    echo &"IGUALDADE pesos={pesos.extractFilename} posicoes={checked} " &
         &"divergencias={bad}"
    if bad == 0: 0 else: 1

when isMainModule:
  let args = commandLineParams()
  if args.len == 0:
    echo "uso: bancada bench|eval|micro|sf|duelo ..."
    quit(1)
  case args[0]
  of "bench":
    quit(benchSearch(args[1], parseInt(args[2]),
                     if args.len > 3: parseInt(args[3]) else: 3))
  of "eval":
    quit(benchEval(args[1], parseInt(args[2])))
  of "micro":
    quit(benchMicro(args[1]))
  of "igualdade":
    when defined(rapido) or defined(forte):
      quit(igualdade(args[1]))
    else:
      echo "igualdade so no motor rapido/forte"
      quit(1)
  of "sf":
    # sf <binNosso> <pesos> <nosNosso> <nosSF> <opIni> <opQtd> <rotulo>
    quit(playVs(ourSpecBin(args[1], args[2], "nossa"), sfSpec1600(),
                parseInt(args[3]), parseInt(args[4]),
                parseInt(args[5]), parseInt(args[6]), args[7]))
  of "duelo":
    # duelo <binA> <pesosA> <binB> <pesosB> <nos> <opIni> <opQtd> <rotulo>
    quit(playVs(ourSpecBin(args[1], args[2], "A"),
                ourSpecBin(args[3], args[4], "B"),
                parseInt(args[5]), parseInt(args[5]),
                parseInt(args[6]), parseInt(args[7]), args[8]))
  else:
    echo "modo desconhecido: " & args[0]
    quit(1)
