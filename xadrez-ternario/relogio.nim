## Teste do mesmo relogio: nossa rede ternaria C4v contra o
## Stockfish com o MESMO tempo de pensamento por lance
## (go movetime igual para os dois, Stockfish 1 thread).
## Mede se a velocidade bruta do ternario (juiza barata, muitos
## nos/s) compensa a poda do Stockfish (menos nos, mais fundo).
##
## A busca nossa aqui usa relogio de verdade (relogio_motor.nim,
## copia do motor.nim com deadline na busca); o motor original
## converte movetime a 20 nos/ms, taxa velha que subusaria o
## tempo. Nada do bot e tocado.
##
## Criterio escrito ANTES de medir: a velocidade compensa de
## verdade se pontuarmos >= 25% contra o Stockfish cheio no
## mesmo relogio; entre 10% e 25% e encostar sem compensar;
## abaixo de 10% a poda dele vence a nossa velocidade nesta
## escala, e o degrau com Elo limitado localiza onde encostamos.
##
## Uso:
##   ./relogio partidas <movetimeMs> <sfElo 0=cheio> <ini> <qtd>
##   ./relogio engine ...   (motor nosso UCI com relogio)
## Stockfish via STOCKFISH_PATH (padrao /usr/games/stockfish).

include relogio_motor

import std/[os, strutils, strformat, times, algorithm]

when defined(daytonaEmbed):
  # Binario unico para a caixinha do Daytona: Stockfish (so
  # oponente externo, processo separado) e pesos C4v embutidos,
  # extraidos em /tmp na primeira chamada de partidas.
  const SfEmb = staticRead("/usr/games/stockfish")
  const PesosEmb = staticRead("pesos_C4v.bin")
  proc extractEmbedded() =
    let sfPath = getTempDir() / "stockfish-emb"
    if not fileExists(sfPath):
      writeFile(sfPath, SfEmb)
      setFilePermissions(sfPath, {fpUserExec, fpUserRead, fpUserWrite})
    putEnv("STOCKFISH_PATH", sfPath)
    let pesosPath = getAppDir() / "pesos_C4v.bin"
    if not fileExists(pesosPath):
      writeFile(pesosPath, PesosEmb)

proc sfSpecRelogio(elo: int): EngSpec =
  var opts = @[("Threads", "1"), ("Hash", "16")]
  if elo > 0:
    opts.add ("UCI_LimitStrength", "true")
    opts.add ("UCI_Elo", $elo)
  EngSpec(name: if elo > 0: "Stockfish" & $elo else: "StockfishCheio",
          cmd: getEnv("STOCKFISH_PATH", "/usr/games/stockfish"),
          options: opts)

proc ourSpecRelogio(): EngSpec =
  EngSpec(name: "nossa-C4v",
          cmd: absolutePath(getAppFilename()),
          args: @["engine", "--juiza=C4v",
                  "--pesos=" & getAppDir() / "pesos_C4v.bin"])

# ------------------------------------------------ motor nosso com relogio
proc runEngineRelogio(juiza, pesosPath: string) =
  let net = loadNet(pesosPath)
  var st = parseFen(StartFen)
  var history: seq[uint64] = @[st.hash]
  var tt = newSeq[TTEntry](1 shl 18)
  var line: string
  while stdin.readLine(line):
    let parts = line.splitWhitespace()
    if parts.len == 0: continue
    case parts[0]
    of "uci":
      echo "id name XadrezTernario-" & juiza & "-relogio"
      echo "id author kbelludoo experimento relogio"
      echo "uciok"
    of "isready":
      echo "readyok"
    of "ucinewgame":
      st = parseFen(StartFen)
      history = @[st.hash]
      tt = newSeq[TTEntry](1 shl 18)
    of "setoption":
      discard
    of "position":
      var i = 1
      if parts.len > 1 and parts[1] == "startpos":
        st = parseFen(StartFen)
        i = 2
      elif parts.len > 7 and parts[1] == "fen":
        st = parseFen(parts[2 .. 7].join(" "))
        i = 8
      history = @[st.hash]
      if i < parts.len and parts[i] == "moves":
        for j in i + 1 ..< parts.len:
          st = makeMove(st, findLegal(st, parts[j]))
          history.add st.hash
    of "go":
      var movetime = 0
      var nodes = 20000
      var i = 1
      while i < parts.len:
        if parts[i] == "movetime" and i + 1 < parts.len:
          movetime = parseInt(parts[i + 1]); i += 2
        elif parts[i] == "nodes" and i + 1 < parts.len:
          nodes = parseInt(parts[i + 1]); i += 2
        else:
          inc i
      if legalMoves(st).len == 0:
        echo "bestmove 0000"
      else:
        var s = Searcher(net: net, history: history, tt: tt)
        let r = if movetime > 0: searchRootTime(s, st, movetime)
                else: searchRoot(s, st, nodes)
        tt = s.tt
        echo &"info depth {r.depth} score cp {r.score} nodes {r.nodes}"
        echo "bestmove " & moveToUci(r.move)
    of "quit":
      break
    else:
      discard
    stdout.flushFile()

# ------------------------------------------------ partidas mesmo relogio
type Stats = object
  moves: array[2, int]        # 0 = nossa, 1 = Stockfish
  secs: array[2, float]
  depthSum: array[2, int]
  depths: array[2, seq[int]]
  nodesSum: array[2, int64]

proc askMoveRelogio(e: var UciEngine, fen: string, moves: seq[string],
                    movetimeMs: int, side: int, st: var Stats): string =
  e.sendLine("position fen " & fen &
    (if moves.len > 0: " moves " & moves.join(" ") else: ""))
  let t0 = epochTime()
  e.sendLine("go movetime " & $movetimeMs)
  var depth, reportedNodes = 0
  while true:
    let line = e.readLineTimeout(180000)
    if line.startsWith("info depth"):
      let p = line.splitWhitespace()
      for i in 0 ..< p.len - 1:
        if p[i] == "depth": depth = parseInt(p[i + 1])
        elif p[i] == "nodes": reportedNodes = parseInt(p[i + 1])
    elif line.startsWith("bestmove"):
      let dt = epochTime() - t0
      inc st.moves[side]
      st.secs[side] += dt
      st.depthSum[side] += depth
      st.depths[side].add depth
      st.nodesSum[side] += reportedNodes
      let p = line.splitWhitespace()
      return if p.len >= 2: p[1] else: ""

proc playGameRelogio(ourEng, sfEng: var UciEngine, fen: string,
                     ourWhite: bool, movetimeMs: int,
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
        best = askMoveRelogio(ourEng, fen, result.moves, movetimeMs, 0, st)
      else:
        best = askMoveRelogio(sfEng, fen, result.moves, movetimeMs, 1, st)
    except IOError as e:
      result.score = "1/2-1/2"
      result.reason = "falha de comunicacao"
      result.failure = (if oursTurn: "nossa-C4v" else: "Stockfish") &
        ": " & e.msg
      break
    var mv: Move
    try:
      mv = findLegal(state, best)
    except ValueError:
      result.score = "1/2-1/2"
      result.reason = "lance ilegal"
      result.failure = (if oursTurn: "nossa-C4v" else: "Stockfish") &
        " jogou lance ilegal '" & best & "' em " & toFen(state)
      break
    result.moves.add best
    inc result.plies
    state = makeMove(state, mv)
    keys.add positionKey(state)

proc sideReport(tag: string, st: Stats, side: int): string =
  let m = max(st.moves[side], 1)
  var ds = st.depths[side]
  ds.sort()
  let med = if ds.len > 0: ds[ds.len div 2] else: 0
  &"{tag}Lances={st.moves[side]} {tag}TempoS={st.secs[side]:.2f} " &
  &"{tag}MsPorLance={1000.0 * st.secs[side] / m.float:.1f} " &
  &"{tag}ProfMedia={st.depthSum[side].float / m.float:.2f} " &
  &"{tag}ProfMediana={med} " &
  &"{tag}NosPorLance={st.nodesSum[side] div m} " &
  &"{tag}NosPorSegundo={int(st.nodesSum[side].float / max(st.secs[side], 0.001))}"

proc runPartidasRelogio(movetimeMs, sfElo, opIni, opQtd: int): int =
  when defined(daytonaEmbed):
    extractEmbedded()
  if not validateOpenings(): return 1
  var ourEng = startEngine(ourSpecRelogio())
  var sfEng = startEngine(sfSpecRelogio(sfElo))
  defer:
    ourEng.closeEngine()
    sfEng.closeEngine()
  var st: Stats
  var w, d, l = 0
  let t0 = epochTime()
  for oi in opIni ..< min(opIni + opQtd, Openings.len):
    let (opName, fen) = Openings[oi]
    for ourWhite in [true, false]:
      let g = playGameRelogio(ourEng, sfEng, fen, ourWhite, movetimeMs, st)
      let pts = if g.score == "1/2-1/2": 0.5
                elif (g.score == "1-0") == ourWhite: 1.0
                else: 0.0
      if pts == 1.0: inc w elif pts == 0.5: inc d else: inc l
      echo &"[{oi + 1}] {opName} nossa de " &
        (if ourWhite: "brancas" else: "pretas") &
        &": {g.score} ({g.reason}, {g.plies} meios) | {w}V {d}E {l}D"
      flushFile(stdout)
      if g.failure.len > 0:
        echo "FALHA: " & g.failure
        return 1
  let games = w + d + l
  let pct = 100.0 * (w.float + 0.5 * d.float) / games.float
  echo &"RESUMO movetimeMs={movetimeMs} sfElo={sfElo} " &
    &"aberturas={opIni}..{opIni + opQtd - 1} jogos={games} " &
    &"V={w} E={d} D={l} pct={pct:.1f} " &
    sideReport("nossa", st, 0) & " " & sideReport("sf", st, 1) &
    &" paredeS={epochTime() - t0:.1f} ilegais=0"
  0

when isMainModule:
  let args = commandLineParams()
  if args.len == 0:
    echo "uso: relogio partidas <movetimeMs> <sfElo 0=cheio> <ini> <qtd> | engine ..."
    quit(1)
  case args[0]
  of "engine":
    var juiza = "C4v"
    var pesos = getAppDir() / "pesos_C4v.bin"
    for a in args[1 .. ^1]:
      if a.startsWith("--juiza="): juiza = a[8 .. ^1]
      elif a.startsWith("--pesos="): pesos = a[8 .. ^1]
    runEngineRelogio(juiza, pesos)
  of "partidas":
    quit(runPartidasRelogio(parseInt(args[1]), parseInt(args[2]),
                            parseInt(args[3]), parseInt(args[4])))
  else:
    echo "modo desconhecido: " & args[0]
    quit(1)
