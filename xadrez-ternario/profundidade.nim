## Teste de profundidade: mesma rede C4v, so muda o quanto ela
## pensa por lance (5 mil, 20 mil, 50 mil nos) contra o mesmo
## Stockfish 1600 fixo em 5.000 nos/lance (condicao da fase 4,
## onde ela fez 36,2%). Se o Stockfish aprofundasse junto, o
## oponente mudaria e a leitura do ganho nosso ficaria confusa.
##
## Criterio escrito ANTES de medir: enxergar mais fundo compensa
## se 20 mil nos pontuar pelo menos 10 pontos percentuais acima
## dos 5 mil remedidos no mesmo protocolo, ou alcancar 45%
## contra o 1600. O mesmo vale para 50 mil. Abaixo disso, o custo
## extra de CPU nao se paga nesta rede.
##
## Uso:
##   ./profundidade partidas <nosNosso> <nosSF> <aberturaIni> <qtd>
##   ./profundidade bench <nos>   (tempo e profundidade por lance)
##   ./profundidade engine ...    (repassa ao motor UCI)
## Stockfish via STOCKFISH_PATH (padrao /usr/games/stockfish).

include motor

import std/[os, strutils, strformat, times, algorithm]

proc sfSpec1600(): EngSpec =
  EngSpec(name: "Stockfish1600",
          cmd: getEnv("STOCKFISH_PATH", "/usr/games/stockfish"),
          options: @[("Threads", "1"), ("Hash", "16"),
                     ("UCI_LimitStrength", "true"),
                     ("UCI_Elo", "1600")])

proc ourSpecC4v(): EngSpec =
  EngSpec(name: "nossa-C4v",
          cmd: absolutePath(getAppFilename()),
          args: @["engine", "--juiza=C4v",
                  "--pesos=" & getAppDir() / "pesos_C4v.bin"])

type Stats = object
  ourMoves: int
  ourSecs: float
  ourDepthSum: int
  ourNodesSum: int64
  sfMoves: int
  sfSecs: float

proc askMove(e: var UciEngine, fen: string, moves: seq[string],
             nodes: int, isOurs: bool, st: var Stats): string =
  ## Pede lance medindo tempo; coleta profundidade/nos do info.
  e.sendLine("position fen " & fen &
    (if moves.len > 0: " moves " & moves.join(" ") else: ""))
  let t0 = epochTime()
  e.sendLine("go nodes " & $nodes)
  var depth, reportedNodes = 0
  while true:
    let line = e.readLineTimeout(120000)
    if line.startsWith("info depth"):
      let p = line.splitWhitespace()
      for i in 0 ..< p.len - 1:
        if p[i] == "depth": depth = parseInt(p[i + 1])
        elif p[i] == "nodes": reportedNodes = parseInt(p[i + 1])
    elif line.startsWith("bestmove"):
      let dt = epochTime() - t0
      if isOurs:
        inc st.ourMoves
        st.ourSecs += dt
        st.ourDepthSum += depth
        st.ourNodesSum += reportedNodes
      else:
        inc st.sfMoves
        st.sfSecs += dt
      let p = line.splitWhitespace()
      return if p.len >= 2: p[1] else: ""

proc playGameProf(ourEng, sfEng: var UciEngine, fen: string,
                  ourWhite: bool, ourNodes, sfNodes: int,
                  st: var Stats): GameResult =
  var state = parseFen(fen)
  var keys = @[positionKey(state)]
  ourEng.newGame()
  sfEng.newGame()
  while true:
    let legal = legalMoves(state)
    if legal.len == 0:
      if inCheck(state, state.white):
        result.score = if state.white: "0-1" else: "1-0"
        result.reason = "xeque-mate"
      else:
        result.score = "1/2-1/2"
        result.reason = "afogamento"
      break
    if state.halfmove >= 100:
      result.score = "1/2-1/2"; result.reason = "regra dos 50 lances"; break
    if insufficientMaterial(state):
      result.score = "1/2-1/2"; result.reason = "material insuficiente"; break
    var reps = 0
    for k in keys:
      if k == keys[^1]: inc reps
    if reps >= 3:
      result.score = "1/2-1/2"; result.reason = "tripla repeticao"; break
    if result.plies >= 200:
      result.score = "1/2-1/2"; result.reason = "teto de 200 meios-lances"; break
    let oursTurn = state.white == ourWhite
    var best = ""
    try:
      if oursTurn:
        best = askMove(ourEng, fen, result.moves, ourNodes, true, st)
      else:
        best = askMove(sfEng, fen, result.moves, sfNodes, false, st)
    except IOError as e:
      result.score = "1/2-1/2"
      result.reason = "falha de comunicacao"
      result.failure = (if oursTurn: "nossa-C4v" else: "Stockfish1600") &
        ": " & e.msg
      break
    var mv: Move
    try:
      mv = findLegal(state, best)
    except ValueError:
      result.score = "1/2-1/2"
      result.reason = "lance ilegal"
      result.failure = (if oursTurn: "nossa-C4v" else: "Stockfish1600") &
        " jogou lance ilegal '" & best & "' em " & toFen(state)
      break
    result.moves.add best
    inc result.plies
    state = makeMove(state, mv)
    keys.add positionKey(state)

proc runPartidasProf(ourNodes, sfNodes, opIni, opQtd: int): int =
  if not validateOpenings(): return 1
  var ourEng = startEngine(ourSpecC4v())
  var sfEng = startEngine(sfSpec1600())
  defer:
    ourEng.closeEngine()
    sfEng.closeEngine()
  var st: Stats
  var w, d, l = 0
  var failures: seq[string] = @[]
  let t0 = epochTime()
  for oi in opIni ..< min(opIni + opQtd, Openings.len):
    let (opName, fen) = Openings[oi]
    for ourWhite in [true, false]:
      let g = playGameProf(ourEng, sfEng, fen, ourWhite,
                           ourNodes, sfNodes, st)
      let pts = if g.score == "1/2-1/2": 0.5
                elif (g.score == "1-0") == ourWhite: 1.0
                else: 0.0
      if pts == 1.0: inc w elif pts == 0.5: inc d else: inc l
      if g.failure.len > 0: failures.add g.failure
      echo &"[{oi + 1}] {opName} nossa de " &
        (if ourWhite: "brancas" else: "pretas") &
        &": {g.score} ({g.reason}, {g.plies} meios) | " &
        &"{w}V {d}E {l}D"
      flushFile(stdout)
      if failures.len > 0:
        echo "FALHA: " & failures.join("; ")
        return 1
  let games = w + d + l
  let pct = 100.0 * (w.float + 0.5 * d.float) / games.float
  echo &"RESUMO nosNosso={ourNodes} nosSF={sfNodes} " &
    &"aberturas={opIni}..{opIni + opQtd - 1} jogos={games} " &
    &"V={w} E={d} D={l} pct={pct:.1f} " &
    &"nossosLances={st.ourMoves} nossoTempoS={st.ourSecs:.2f} " &
    &"msPorLance={1000.0 * st.ourSecs / max(st.ourMoves, 1).float:.1f} " &
    &"profMedia={st.ourDepthSum.float / max(st.ourMoves, 1).float:.2f} " &
    &"nosReaisPorLance={st.ourNodesSum div max(st.ourMoves, 1)} " &
    &"sfLances={st.sfMoves} sfTempoS={st.sfSecs:.2f} " &
    &"paredeS={epochTime() - t0:.1f} ilegais=0"
  0

proc runBench(nodes: int): int =
  ## Tempo/profundidade por lance sem paralelismo, nas 20 aberturas
  ## e em posicoes de meio-jogo tiradas delas apos alguns lances.
  let net = loadNet(getAppDir() / "pesos_C4v.bin")
  var times: seq[float] = @[]
  var depths: seq[int] = @[]
  var realNodes: seq[int] = @[]
  for (name, fen) in Openings:
    var state = parseFen(fen)
    # avanca 12 meios-lances com busca curta para sair da abertura
    var s0 = Searcher(net: net, history: @[state.hash])
    for ply in 0 ..< 12:
      if legalMoves(state).len == 0: break
      let r = searchRoot(s0, state, 2000)
      state = makeMove(state, r.move)
    var s = Searcher(net: net, history: @[state.hash])
    let t0 = epochTime()
    let r = searchRoot(s, state, nodes)
    times.add epochTime() - t0
    depths.add r.depth
    realNodes.add r.nodes
    echo &"bench {name}: {times[^1] * 1000:.1f} ms profundidade " &
      &"{r.depth} nos reais {r.nodes}"
  times.sort()
  let total = sum(times)
  echo &"BENCH nos={nodes} posicoes={times.len} " &
    &"msMedio={1000.0 * total / times.len.float:.1f} " &
    &"msMediano={1000.0 * times[times.len div 2]:.1f} " &
    &"msMax={1000.0 * times[^1]:.1f} " &
    &"profMedia={sum(depths).float / depths.len.float:.2f} " &
    &"nosPorSegundo={int(sum(realNodes).float / total)}"
  0

when isMainModule:
  let args = commandLineParams()
  if args.len == 0:
    echo "uso: profundidade partidas <nosNosso> <nosSF> <ini> <qtd> | bench <nos> | engine ..."
    quit(1)
  case args[0]
  of "engine":
    var juiza = "C4v"
    var pesos = getAppDir() / "pesos_C4v.bin"
    for a in args[1 .. ^1]:
      if a.startsWith("--juiza="): juiza = a[8 .. ^1]
      elif a.startsWith("--pesos="): pesos = a[8 .. ^1]
    runEngine(juiza, pesos)
  of "partidas":
    quit(runPartidasProf(parseInt(args[1]), parseInt(args[2]),
                         parseInt(args[3]), parseInt(args[4])))
  of "bench":
    quit(runBench(parseInt(args[1])))
  else:
    echo "modo desconhecido: " & args[0]
    quit(1)
