## Auto-jogo de cada rede do conjunto 4xG512 contra ela mesma.
## Criterio em CRITERIO.md, escrito antes de medir.
## Modos:
##   gerar <seed> <posicoes> <workers>   auto-jogo 70% + cruzado 30%
##   rotular-auto <seed> <workers>       rotulo NNUE pura
##   treinar-auto <seed> <epocas> <seedTreino>
##   treinar-controle <epocas> <seedTreino>
##   avaliar                              erro/diversidade atual x novo
##   partidas-auto <elo> <atual|novo>
##   dia <seed> <posicoes>                gerar+rotular+treinar (Daytona)

include conjunto

const AutoNodes = 500

proc playAutoGame(rng: var Rng3, nets: array[4, Net], seed: int,
                  cross: bool): seq[string] =
  ## Uma partida: rede `seed` de um lado; do outro ela mesma
  ## (auto-jogo puro) ou outra rede do conjunto (cruzado).
  let op = Openings[rng.randInt(Openings.len)]
  var st = parseFen(op[1])
  var history = @[st.hash]
  let varPlies = rng.randInt(7)
  for _ in 0 ..< varPlies:
    let legal = legalMoves(st)
    if legal.len == 0: break
    st = makeMove(st, legal[rng.randInt(legal.len)])
    history.add st.hash
  var other = seed
  if cross:
    other = (seed + 1 + rng.randInt(3)) mod 4
  let seedWhite = rng.randFloat() < 0.5'f32
  let whiteNet = if seedWhite: nets[seed] else: nets[other]
  let blackNet = if seedWhite: nets[other] else: nets[seed]
  var searchers = [Searcher(nets: @[whiteNet], history: history),
                   Searcher(nets: @[blackNet], history: history)]
  var ply = 0
  while ply < 200 and result.len < 30:
    let legal = legalMoves(st)
    if legal.len == 0: break
    if st.halfmove >= 100 or insufficientMaterial(st): break
    if ply >= 12 and ply mod 2 == 0 and not inCheck(st, st.white):
      result.add toFen(st)
    var mv: Move
    if rng.randFloat() < 0.10'f32:
      mv = legal[rng.randInt(legal.len)]
    else:
      let si = if st.white: 0 else: 1
      searchers[si].history = history
      mv = searchRoot(searchers[si], st, AutoNodes).move
    st = makeMove(st, mv)
    history.add st.hash
    inc ply

type GenArg = tuple[seed, worker, target: int]
proc genWorker(arg: GenArg) {.thread.} =
  {.cast(gcsafe).}:
    let dir = getAppDir()
    var nets: array[4, Net]
    for s in 0 ..< 4:
      nets[s] = loadNet(dir / &"pesos_G512-seed{s}.bin")
    var rng = initRng3(20270101'u64 + uint64(arg.seed) * 1000003'u64 +
                       uint64(arg.worker) * 7919'u64)
    var f = open(dir / &"posicoes-auto{arg.seed}-w{arg.worker}.txt",
                 fmWrite)
    var got, game, crossGames = 0
    while got < arg.target:
      let cross = (game mod 10) >= 7   # 70% auto, 30% cruzado
      if cross: inc crossGames
      let fens = playAutoGame(rng, nets, arg.seed, cross)
      let gid = arg.worker * 1000000 + game
      for fen in fens:
        f.writeLine(fen & "\t" & $gid & "\t" &
                    (if cross: "cruzado" else: "auto"))
        inc got
      inc game
      if game mod 200 == 0:
        f.flushFile()
        echo &"  gerar seed{arg.seed} w{arg.worker}: {got} pos, " &
             &"{game} partidas"
    f.close()
    echo &"  gerar seed{arg.seed} w{arg.worker}: fim {got} pos, " &
         &"{game} partidas ({crossGames} cruzadas)"

proc runGerar(seed, target, workers: int): int =
  let t0 = epochTime()
  let per = (target + workers - 1) div workers
  var threads: seq[Thread[GenArg]] = newSeq[Thread[GenArg]](workers)
  for w in 0 ..< workers:
    createThread(threads[w], genWorker, (seed, w, per))
  joinThreads(threads)
  var outF = open(path3(&"posicoes-auto{seed}.txt"), fmWrite)
  var total, autoN, crossN = 0
  var seen = initTable[string, bool]()
  var dup = 0
  for w in 0 ..< workers:
    for line in lines(path3(&"posicoes-auto{seed}-w{w}.txt")):
      if line.len == 0: continue
      let fen = line.split('\t')[0]
      if fen in seen:
        inc dup
        continue
      seen[fen] = true
      outF.writeLine(line)
      inc total
      if line.endsWith("cruzado"): inc crossN else: inc autoN
  outF.close()
  echo &"gerar seed{seed}: {total} posicoes unicas " &
       &"({autoN} auto, {crossN} cruzado, {dup} duplicadas fora) " &
       &"em {epochTime() - t0:.0f}s"
  0

proc loadAutoPositions(seed: int): seq[(string, int, string)] =
  for line in lines(path3(&"posicoes-auto{seed}.txt")):
    if line.len == 0: continue
    let p = line.split('\t')
    result.add (p[0], parseInt(p[1]), p[2])

type LabArg = tuple[seed, worker, workers: int]
proc labWorker(arg: LabArg) {.thread.} =
  {.cast(gcsafe).}:
    let positions = loadAutoPositions(arg.seed)
    var sf = startTeacher()
    defer: sf.closeEngine()
    var f = open(path3(&"rotulos-auto{arg.seed}-w{arg.worker}.txt"),
                 fmWrite)
    var done = 0
    for i in 0 ..< positions.len:
      if i mod arg.workers != arg.worker: continue
      let s = labelFenNnue(sf, positions[i][0])
      f.writeLine($i & "\t" & $s)
      inc done
      if done mod 10000 == 0:
        f.flushFile()
        echo &"  rotular seed{arg.seed} w{arg.worker}: {done}"
    f.close()
    echo &"  rotular seed{arg.seed} w{arg.worker}: fim {done}"

proc runRotularAuto(seed, workers: int): int =
  let t0 = epochTime()
  var threads: seq[Thread[LabArg]] = newSeq[Thread[LabArg]](workers)
  for w in 0 ..< workers:
    createThread(threads[w], labWorker, (seed, w, workers))
  joinThreads(threads)
  let positions = loadAutoPositions(seed)
  var labels = newSeq[int](positions.len)
  var have = newSeq[bool](positions.len)
  for w in 0 ..< workers:
    for line in lines(path3(&"rotulos-auto{seed}-w{w}.txt")):
      let p = line.split('\t')
      labels[parseInt(p[0])] = parseInt(p[1])
      have[parseInt(p[0])] = true
  var missing = 0
  var sumAbs = 0.0
  for i in 0 ..< positions.len:
    if not have[i]: inc missing
    sumAbs += abs(labels[i].float)
  echo &"rotular seed{seed}: {positions.len} posicoes, " &
       &"{missing} sem rotulo, nota media absoluta " &
       &"{sumAbs / positions.len.float:.0f} cp, " &
       &"{epochTime() - t0:.0f}s"
  if missing > 0: 1 else: 0

proc appendAuto(d: var Data3, seed: int): int =
  ## Posicoes de auto-jogo entram so no ajuste: split=0 e partida
  ## com mod 10 == 1 (nunca validacao, nunca teste fase 4).
  let positions = loadAutoPositions(seed)
  var labels = newSeq[int](positions.len)
  for w in 0 ..< 8:
    let p = path3(&"rotulos-auto{seed}-w{w}.txt")
    if not fileExists(p): continue
    for line in lines(p):
      let parts = line.split('\t')
      labels[parseInt(parts[0])] = parseInt(parts[1])
  for i, (fen, gid, _) in positions:
    let st = parseFen(fen)
    d.feats.add featuresOf(st)
    d.y.add float32(labels[i])
    d.game.add int32(1000001 + gid * 10)
    d.split.add 0'i8
    inc result

proc runTreinarAuto(seed, epochs, seedTreino: int): int =
  var d = loadFase4()
  let fitBefore = trainIndices(d).len
  let nAuto = appendAuto(d, seed)
  let pctAuto = 100.0 * nAuto.float / (fitBefore + nAuto).float
  echo &"treinar-auto seed{seed}: ajuste real {fitBefore} + " &
       &"auto-jogo {nAuto} ({pctAuto:.1f}% do ajuste), " &
       &"{epochs} epocas, semente de treino +{seedTreino}"
  let trained = trainVotes3(d, 512, cfg5(epochs, seedTreino),
                            &"G512auto-seed{seed}")
  let outPath = path3(&"pesos_G512auto-seed{seed}.bin")
  writeWeights3(outPath, trained.net)
  let tm = metrics3(d, trained.net, 2)
  let line = &"G512auto-seed{seed}: teste fase4 MAE {tm.mae:.2f} cp " &
    &"sinal {tm.signAcc:.1f}% (n={tm.signN}), auto-jogo {nAuto} pos, " &
    &"treino {trained.secs:.0f}s, melhor epoca {trained.bestEpoch} " &
    &"(val {trained.valMae:.1f} cp)"
  echo line
  writeFile(path3(&"resultado-treino-auto{seed}.txt"), line & "\n")
  writeFile(getAppDir() / "resultado-daytona.txt", line & "\n")
  copyFile(outPath, getAppDir() / "pesos-daytona.bin")
  0

proc runTreinarControle(epochs, seedTreino: int): int =
  let d = loadFase4()
  echo &"treinar-controle: so dado real, {epochs} epocas, " &
       &"semente de treino +{seedTreino} (mesma do auto-jogo)"
  let trained = trainVotes3(d, 512, cfg5(epochs, seedTreino),
                            "G512controle")
  writeWeights3(path3("pesos_G512controle.bin"), trained.net)
  let tm = metrics3(d, trained.net, 2)
  let line = &"G512controle: teste fase4 MAE {tm.mae:.2f} cp " &
    &"sinal {tm.signAcc:.1f}% (n={tm.signN}), treino " &
    &"{trained.secs:.0f}s, melhor epoca {trained.bestEpoch} " &
    &"(val {trained.valMae:.1f} cp)"
  echo line
  writeFile(path3("resultado-treino-controle.txt"), line & "\n")
  writeFile(getAppDir() / "resultado-daytona.txt", line & "\n")
  copyFile(path3("pesos_G512controle.bin"),
           getAppDir() / "pesos-daytona.bin")
  0

proc predsTest(d: Data3, files: seq[string]):
    tuple[preds: seq[seq[float32]], testIdx: seq[int]] =
  for i in 0 ..< d.feats.len:
    if d.split[i] == 1: result.testIdx.add i
  for f in files:
    let net = loadNet(path3(f))
    var ps = newSeq[float32](result.testIdx.len)
    for j, i in result.testIdx:
      ps[j] = evalFeats(net, d.feats[i])
    result.preds.add ps

proc ensStats(d: Data3, files: seq[string], tag: string): string =
  let (preds, testIdx) = predsTest(d, files)
  var errSum = 0.0
  var ok, sn = 0
  var spreadSum = 0.0
  for j, i in testIdx:
    var mean = 0.0'f32
    for p in preds: mean += p[j]
    mean /= float32(preds.len)
    errSum += abs(float64(mean - d.y[i]))
    if abs(d.y[i]) >= 20.0'f32:
      inc sn
      if (mean > 0) == (d.y[i] > 0): inc ok
    var varSum = 0.0
    for p in preds: varSum += float64((p[j] - mean) * (p[j] - mean))
    spreadSum += sqrt(varSum / preds.len.float)
  # correlacao media entre erros das redes (diversidade)
  var corrSum = 0.0
  var pairs = 0
  for a in 0 ..< preds.len:
    for b in a + 1 ..< preds.len:
      var ma, mb = 0.0
      for j, i in testIdx:
        ma += float64(preds[a][j] - d.y[i])
        mb += float64(preds[b][j] - d.y[i])
      ma /= testIdx.len.float; mb /= testIdx.len.float
      var cov, va, vb = 0.0
      for j, i in testIdx:
        let ea = float64(preds[a][j] - d.y[i]) - ma
        let eb = float64(preds[b][j] - d.y[i]) - mb
        cov += ea * eb; va += ea * ea; vb += eb * eb
      corrSum += cov / sqrt(va * vb)
      inc pairs
  result = &"{tag}: MAE {errSum / testIdx.len.float:.2f} cp, " &
    &"sinal {100.0 * ok.float / sn.float:.1f}% (n={sn}), " &
    &"desvio entre redes {spreadSum / testIdx.len.float:.1f} cp, " &
    &"correlacao media dos erros {corrSum / pairs.float:.3f}"
  echo result

proc runAvaliar(): int =
  let d = loadFase4()
  var lines: seq[string] = @[]
  var oldFiles, newFiles: seq[string] = @[]
  for s in 0 ..< 4:
    oldFiles.add &"pesos_G512-seed{s}.bin"
    newFiles.add &"pesos_G512auto-seed{s}.bin"
  lines.add ensStats(d, oldFiles, "4xG512 atual")
  lines.add ensStats(d, newFiles, "4xG512auto novo")
  for s in 0 ..< 4:
    lines.add ensStats(d, @[oldFiles[s]], &"G512-seed{s} sozinha")
    lines.add ensStats(d, @[newFiles[s]], &"G512auto-seed{s} sozinha")
  if fileExists(path3("pesos_G512controle.bin")):
    lines.add ensStats(d, @["pesos_G512controle.bin"],
                       "G512controle (semente nova, sem auto-jogo)")
  writeFile(path3("resultado-avaliar.txt"), lines.join("\n") & "\n")
  0

proc runPartidasAuto(elo: int, tag: string): int =
  prepararEmbed()
  if not runPerftChecks():
    echo "FALHA: perft nao bateu"
    return 1
  if not validateOpenings():
    echo "FALHA: abertura invalida"
    return 1
  var files: seq[string] = @[]
  for s in 0 ..< 4:
    files.add (if tag == "novo": &"pesos_G512auto-seed{s}.bin"
               else: &"pesos_G512-seed{s}.bin")
  recordFile = open(path3(&"partidas-auto-{tag}-{elo}.txt"), fmWrite)
  defer: recordFile.close()
  recordFile.writeLine(&"# autojogo {tag}: 5000 nos/lance, " &
    &"teto 200 meios-lances, oponente Stockfish {elo}")
  let m = playMatch(conjuntoSpec("4xG512" & tag, files),
                    sfSpec(elo), 5000, Openings.len)
  printMatchSummary(m)
  let (e, lo, hi) = eloReport(m)
  let summary = &"| nossa-4xG512{tag} x Stockfish{elo} | {m.w}V " &
    &"{m.d}E {m.l}D | {m.points:.1f}/{m.games} ({m.pct:.1f}%) | " &
    &"Elo {fmtElo(e)} (intervalo aprox. {fmtElo(lo)} a " &
    &"{fmtElo(hi)}) |"
  echo summary
  writeFile(path3(&"resultado-partidas-{tag}-{elo}.txt"),
            summary & "\n" &
            (if m.failures.len > 0: "FALHAS: " & m.failures.join("; ")
             else: "lances ilegais: 0; travamentos: 0") & "\n")
  writeFile(getAppDir() / "resultado-daytona.txt", summary & "\n")
  writeFile(getAppDir() / "pesos-daytona.bin", "partidas")
  if m.failures.len > 0: 1 else: 0

when defined(embedAuto):
  const SfEmb = staticRead("/usr/games/stockfish")
  const W0 = staticRead("pesos_G512-seed0.bin")
  const W1 = staticRead("pesos_G512-seed1.bin")
  const W2 = staticRead("pesos_G512-seed2.bin")
  const W3 = staticRead("pesos_G512-seed3.bin")

proc prepararAuto() =
  when defined(embedAuto):
    let sfPath = getAppDir() / "stockfish-emb"
    if not fileExists(sfPath):
      writeFile(sfPath, SfEmb)
      setFilePermissions(sfPath, {fpUserExec, fpUserRead,
                                   fpUserWrite})
    putEnv("STOCKFISH_PATH", sfPath)
    for (name, data) in [("pesos_G512-seed0.bin", W0),
                         ("pesos_G512-seed1.bin", W1),
                         ("pesos_G512-seed2.bin", W2),
                         ("pesos_G512-seed3.bin", W3)]:
      if not fileExists(path3(name)):
        writeFile(path3(name), data)

when isMainModule:
  let argsA = commandLineParams()
  if argsA.len == 0:
    echo "uso: autojogo gerar|rotular-auto|treinar-auto|" &
         "treinar-controle|avaliar|partidas-auto|dia"
    quit(1)
  case argsA[0]
  of "gerar":
    quit(runGerar(parseInt(argsA[1]), parseInt(argsA[2]),
                  parseInt(argsA[3])))
  of "rotular-auto":
    quit(runRotularAuto(parseInt(argsA[1]), parseInt(argsA[2])))
  of "treinar-auto":
    quit(runTreinarAuto(parseInt(argsA[1]), parseInt(argsA[2]),
                        parseInt(argsA[3])))
  of "treinar-controle":
    quit(runTreinarControle(parseInt(argsA[1]), parseInt(argsA[2])))
  of "avaliar":
    quit(runAvaliar())
  of "partidas-auto":
    quit(runPartidasAuto(parseInt(argsA[1]), argsA[2]))
  of "dia":
    # dia <seed> <posicoes> <epocas> <seedTreino>: tudo numa caixa
    prepararAuto()
    let seed = parseInt(argsA[1])
    var code = runGerar(seed, parseInt(argsA[2]), 4)
    if code == 0: code = runRotularAuto(seed, 4)
    if code == 0:
      code = runTreinarAuto(seed, parseInt(argsA[3]),
                            parseInt(argsA[4]))
    quit(code)
  of "dia-controle":
    prepararAuto()
    quit(runTreinarControle(parseInt(argsA[1]), parseInt(argsA[2])))
  of "engine":
    var juiza = "C4"
    var pesos = ""
    var coordPath = ""
    for a in argsA[1 .. ^1]:
      if a.startsWith("--juiza="): juiza = a[8 .. ^1]
      elif a.startsWith("--pesos="): pesos = a[8 .. ^1]
      elif a.startsWith("--coordenadora="): coordPath = a[15 .. ^1]
    if pesos.len == 0:
      pesos = path3("pesos_" & juiza & ".bin")
    runEngine(juiza, pesos, coordPath)
  else:
    echo "modo desconhecido: " & argsA[0]
    quit(1)
