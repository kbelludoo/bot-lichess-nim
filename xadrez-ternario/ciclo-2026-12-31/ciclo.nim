## Rodada diaria 2026-12-31 do ciclo continuo do xadrez ternario.
## Reaproveita base.nim (conjunto: motor, treino por votos, rotulagem
## NNUE, partidas) e adiciona os modos desta rodada. Nim puro.
## Modos:
##   baixar-novos <max>          Lichess publico, so partidas novas
##   escada                      40 partidas conjunto atual x SF2000
##                               (5000 nos, aberturas pareadas) +
##                               posicoes rotuladas NNUE
##   autojogo <seed> <posicoes>  auto-jogo 70% + cruzado 30% da rede
##                               <seed> contra si/outras, rotulado NNUE
##   rotular-lichess             rotula posicoes enviadas (dataset do
##                               conector) NNUE + amostra profunda
##   montar <cand>               dataset candidato = fase4 + novos
##   treinar <cand> <seedOffset> G512 votos 25 epocas do zero
##   avaliar                     erro atual x candidato no teste
##   sparring <inicio> <nAber>   candidato x atual, aberturas pareadas
##   engine ...                  motor UCI (subprocesso das partidas)
## No Daytona, Stockfish e pesos atuais/candidatos vao embutidos
## (-d:embedCiclo, e -d:embedCand apos o treino) e o resultado sai em
## resultado-daytona.txt / pesos-daytona.bin, como nas fases anteriores.

include base

const AtualFiles = ["pesos-atual-seed0.bin", "pesos-atual-seed1.bin",
                    "pesos-atual-seed2.bin", "pesos-atual-seed3.bin"]
const CandFiles = ["pesos-candidato-seed0.bin",
                   "pesos-candidato-seed1.bin",
                   "pesos-candidato-seed2.bin",
                   "pesos-candidato-seed3.bin"]

when defined(embedCiclo):
  const SfCiclo = staticRead("/usr/games/stockfish")
  const WA0 = staticRead("pesos-atual-seed0.bin")
  const WA1 = staticRead("pesos-atual-seed1.bin")
  const WA2 = staticRead("pesos-atual-seed2.bin")
  const WA3 = staticRead("pesos-atual-seed3.bin")
when defined(embedCand):
  const WC0 = staticRead("pesos-candidato-seed0.bin")
  const WC1 = staticRead("pesos-candidato-seed1.bin")
  const WC2 = staticRead("pesos-candidato-seed2.bin")
  const WC3 = staticRead("pesos-candidato-seed3.bin")

proc prepararCiclo() =
  when defined(embedCiclo):
    let sfPath = getAppDir() / "stockfish-emb"
    if not fileExists(sfPath):
      writeFile(sfPath, SfCiclo)
      setFilePermissions(sfPath, {fpUserExec, fpUserRead, fpUserWrite})
    putEnv("STOCKFISH_PATH", sfPath)
    for (name, data) in [("pesos-atual-seed0.bin", WA0),
                         ("pesos-atual-seed1.bin", WA1),
                         ("pesos-atual-seed2.bin", WA2),
                         ("pesos-atual-seed3.bin", WA3)]:
      if not fileExists(path3(name)):
        writeFile(path3(name), data)
  when defined(embedCand):
    for (name, data) in [("pesos-candidato-seed0.bin", WC0),
                         ("pesos-candidato-seed1.bin", WC1),
                         ("pesos-candidato-seed2.bin", WC2),
                         ("pesos-candidato-seed3.bin", WC3)]:
      if not fileExists(path3(name)):
        writeFile(path3(name), data)

proc gravarResultadoDaytona(texto: string) =
  writeFile(getAppDir() / "resultado-daytona.txt", texto)
  if not fileExists(getAppDir() / "pesos-daytona.bin"):
    writeFile(getAppDir() / "pesos-daytona.bin", "ciclo")

# ---------------------------------------------------------- baixar
proc runBaixarNovos(maxGames: int): int =
  ## Baixa partidas terminadas recentes do bot (sem token) e separa
  ## as novas: id que nao esta em ../jogos-fase4-bot.ndjson.
  let code = runBaixar("kbelludoo", maxGames, "jogos-baixados.ndjson")
  if code != 0: return code
  var antigos = initTable[string, bool]()
  for line in lines(getAppDir() / ".." / "jogos-fase4-bot.ndjson"):
    if line.len < 10: continue
    try:
      antigos[parseJson(line)["id"].getStr()] = true
    except CatchableError:
      discard
  var novos, repetidos, semLances = 0
  var outNovos = open(path3("jogos-novos.ndjson"), fmWrite)
  var outPos = open(path3("posicoes-lichess.txt"), fmWrite)
  var stats = ExtractStats()
  var gid = 0
  for line in lines(path3("jogos-baixados.ndjson")):
    if line.len < 10: continue
    let j = parseJson(line)
    let id = j["id"].getStr()
    if id in antigos:
      inc repetidos
      continue
    let movesStr = j{"moves"}.getStr()
    if movesStr.len == 0:
      inc semLances
      continue
    outNovos.writeLine(line)
    inc novos
    inc gid
    let startFen = j{"initialFen"}.getStr(StartFen)
    extractGame(movesStr.splitWhitespace(), startFen, gid,
                "lichess-novo", outPos, stats)
  outNovos.close()
  outPos.close()
  let resumo = &"baixar-novos: {novos} partidas novas, " &
    &"{repetidos} ja conhecidas, {semLances} sem lances, " &
    &"{stats.positions} posicoes extraidas de {stats.games} " &
    &"partidas ({stats.badSan} SAN nao resolvidos)"
  echo resumo
  writeFile(path3("resultado-baixar.txt"), resumo & "\n")
  0

# ------------------------------------------- rotulagem em lote NNUE
type PosRot = tuple[fen: string, gid: int, fonte: string, rotulo: int]

proc rotularLote(posicoes: seq[(string, int, string)],
                 workers: int): seq[PosRot] =
  ## Rotula com a NNUE pura em paralelo (um Stockfish por worker).
  var rotulos = newSeq[int](posicoes.len)
  type LabArgC = tuple[w, workers: int]
  # posicoes/rotulos compartilhados via globais de modulo nao servem
  # com thread; usa arquivos por worker, como no autojogo anterior.
  writeFile(path3("posicoes-lote.txt"),
            posicoes.mapIt(it[0] & "\t" & $it[1] & "\t" & it[2])
                    .join("\n") & "\n")
  proc labWorker(arg: LabArgC) {.thread.} =
    {.cast(gcsafe).}:
      var sf = startTeacher()
      defer: sf.closeEngine()
      var f = open(path3(&"rotulos-lote-w{arg.w}.txt"), fmWrite)
      var i = 0
      for line in lines(path3("posicoes-lote.txt")):
        if line.len == 0: continue
        if i mod arg.workers == arg.w:
          let fen = line.split('\t')[0]
          f.writeLine($i & "\t" & $labelFenNnue(sf, fen))
        inc i
      f.close()
  var threads = newSeq[Thread[LabArgC]](workers)
  for w in 0 ..< workers:
    createThread(threads[w], labWorker, (w, workers))
  joinThreads(threads)
  var have = newSeq[bool](posicoes.len)
  for w in 0 ..< workers:
    for line in lines(path3(&"rotulos-lote-w{w}.txt")):
      let p = line.split('\t')
      rotulos[parseInt(p[0])] = parseInt(p[1])
      have[parseInt(p[0])] = true
  for i, pos in posicoes:
    doAssert have[i], "posicao sem rotulo: " & $i
    result.add (pos[0], pos[1], pos[2], rotulos[i])

proc textoPosicoesRotuladas(resumo: string,
                            pos: seq[PosRot]): string =
  result = resumo & "\n"
  for p in pos:
    result &= p.fen & "\t" & $p.gid & "\t" & p.fonte & "\t" &
              $p.rotulo & "\n"

# ---------------------------------------------------------- escada
proc runEscada(): int =
  prepararCiclo()
  if not runPerftChecks():
    echo "FALHA: perft nao bateu"
    return 1
  if not validateOpenings():
    echo "FALHA: abertura invalida"
    return 1
  recordFile = open(path3("partidas-escada.txt"), fmWrite)
  recordFile.writeLine("# escada ciclo 2026-12-31: conjunto atual " &
    "4xG512 x Stockfish2000, 5000 nos/lance, 20 aberturas pareadas")
  let m = playMatch(conjuntoSpec("4xG512atual", @AtualFiles),
                    sfSpec(2000), 5000, Openings.len)
  recordFile.close()
  printMatchSummary(m)
  let (e, lo, hi) = eloReport(m)
  # extrai posicoes das partidas jogadas (replay dos lances UCI)
  var posicoes: seq[(string, int, string)] = @[]
  var gid = 0
  for line in lines(path3("partidas-escada.txt")):
    if not line.contains(" | lances: "): continue
    inc gid
    let abertura = parseInt(line.split("abertura ")[1].split(' ')[0])
    var st = parseFen(Openings[abertura - 1][1])
    let lances = line.split(" | lances: ")[1].splitWhitespace()
    var tomadas = 0
    for ply, uci in lances:
      if ply >= 12 and ply mod 2 == 0 and tomadas < 40 and
         not inCheck(st, st.white):
        posicoes.add (toFen(st), gid, "stockfish2000")
        inc tomadas
      st = makeMove(st, findLegal(st, uci))
  let rotuladas = rotularLote(posicoes, 4)
  let resumo = &"escada Stockfish2000: {m.w}V {m.d}E {m.l}D " &
    &"{m.points:.1f}/{m.games} ({m.pct:.1f}%) Elo {fmtElo(e)} " &
    &"({fmtElo(lo)} a {fmtElo(hi)}), {posicoes.len} posicoes " &
    &"rotuladas NNUE, ilegais {m.failures.len}"
  echo resumo
  writeFile(path3("resultado-escada.txt"), resumo & "\n")
  writeFile(path3("posicoes-escada-rotuladas.txt"),
            textoPosicoesRotuladas(resumo, rotuladas))
  gravarResultadoDaytona(textoPosicoesRotuladas(resumo, rotuladas))
  if m.failures.len > 0: 1 else: 0

# -------------------------------------------------------- auto-jogo
proc playAutoGameC(rng: var Rng3, nets: array[4, Net], seed: int,
                   cross: bool): seq[string] =
  ## Igual ao autojogo anterior: rede `seed` contra ela mesma (70%)
  ## ou contra outra do conjunto (30%), 500 nos/lance, 10% aleatorio.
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
      mv = searchRoot(searchers[si], st, 500).move
    st = makeMove(st, mv)
    history.add st.hash
    inc ply

type GenArgC = tuple[seed, worker, target: int]
proc genWorkerC(arg: GenArgC) {.thread.} =
  {.cast(gcsafe).}:
    var nets: array[4, Net]
    for s in 0 ..< 4:
      nets[s] = loadNet(path3(AtualFiles[s]))
    var rng = initRng3(20261231'u64 + uint64(arg.seed) * 1000003'u64 +
                       uint64(arg.worker) * 7919'u64 + 555000111'u64)
    var f = open(path3(&"posicoes-auto{arg.seed}-w{arg.worker}.txt"),
                 fmWrite)
    var got, game = 0
    while got < arg.target:
      let cross = (game mod 10) >= 7
      let fens = playAutoGameC(rng, nets, arg.seed, cross)
      let gid = arg.worker * 1000000 + game
      for fen in fens:
        f.writeLine(fen & "\t" & $gid & "\t" &
                    (if cross: "cruzado" else: "auto"))
        inc got
      inc game
    f.close()
    echo &"  autojogo seed{arg.seed} w{arg.worker}: {got} pos, " &
         &"{game} partidas"

proc runAutojogo(seed, target: int): int =
  prepararCiclo()
  let t0 = epochTime()
  let workers = 4
  let per = (target + workers - 1) div workers
  var threads = newSeq[Thread[GenArgC]](workers)
  for w in 0 ..< workers:
    createThread(threads[w], genWorkerC, (seed, w, per))
  joinThreads(threads)
  var posicoes: seq[(string, int, string)] = @[]
  var seen = initTable[string, bool]()
  var dup, autoN, crossN = 0
  for w in 0 ..< workers:
    for line in lines(path3(&"posicoes-auto{seed}-w{w}.txt")):
      if line.len == 0: continue
      let p = line.split('\t')
      if p[0] in seen:
        inc dup
        continue
      seen[p[0]] = true
      posicoes.add (p[0], parseInt(p[1]), p[2])
      if p[2] == "cruzado": inc crossN else: inc autoN
  let rotuladas = rotularLote(posicoes, 4)
  let resumo = &"autojogo seed{seed}: {posicoes.len} posicoes " &
    &"unicas ({autoN} auto, {crossN} cruzado, {dup} duplicadas " &
    &"fora), rotuladas NNUE, {epochTime() - t0:.0f}s"
  echo resumo
  writeFile(path3(&"posicoes-auto{seed}-rotuladas.txt"),
            textoPosicoesRotuladas(resumo, rotuladas))
  gravarResultadoDaytona(textoPosicoesRotuladas(resumo, rotuladas))
  0

# ---------------------------------------------- rotular Lichess novo
proc runRotularLichess(): int =
  ## Posicoes chegam no arquivo do conector (dataset-fase3-nnue.bin
  ## em /tmp no Daytona; posicoes-lichess.txt local). Rotula NNUE em
  ## lote e uma amostra profunda (busca profundidade 12) so para
  ## medir a diferenca do professor, sem entrar no treino.
  prepararCiclo()
  var inPath = getAppDir() / "dataset-fase3-nnue.bin"
  if not fileExists(inPath):
    inPath = path3("posicoes-lichess.txt")
  var posicoes: seq[(string, int, string)] = @[]
  for line in lines(inPath):
    if line.len == 0: continue
    let p = line.split('\t')
    if p.len >= 3:
      posicoes.add (p[0], parseInt(p[1]), p[2])
  let rotuladas = rotularLote(posicoes, 4)
  # amostra profunda: ate 300 posicoes, profundidade 12
  let amostra = min(300, posicoes.len)
  var sf = startTeacher()
  var errSum = 0.0
  for i in 0 ..< amostra:
    let profundo = labelFen(sf, posicoes[i][0], 12)
    errSum += abs(float(profundo - rotuladas[i].rotulo))
  sf.closeEngine()
  let difMedia = if amostra > 0: errSum / amostra.float else: 0.0
  let resumo = &"rotular-lichess: {posicoes.len} posicoes NNUE, " &
    &"amostra profunda {amostra} pos profundidade 12, diferenca " &
    &"media NNUE x busca {difMedia:.1f} cp (amostra so de medicao, " &
    &"fora do treino)"
  echo resumo
  writeFile(path3("posicoes-lichess-rotuladas.txt"),
            textoPosicoesRotuladas(resumo, rotuladas))
  gravarResultadoDaytona(textoPosicoesRotuladas(resumo, rotuladas))
  0

# ---------------------------------------------------------- montar
proc lerRotuladas(name: string): seq[PosRot] =
  for line in lines(path3(name)):
    if line.len == 0: continue
    let p = line.split('\t')
    if p.len < 4: continue   # primeira linha e o resumo
    result.add (p[0], parseInt(p[1]), p[2], parseInt(p[3]))

proc runMontar(cand: int): int =
  ## Dataset do candidato <cand>: fase 4 original intacto (teste
  ## split=1 nao muda) + posicoes novas rotuladas (Lichess novo +
  ## escada Stockfish2000 + auto-jogo da rede <cand>), tudo split=0
  ## e partida com mod 10 == 1 (ajuste, nunca validacao/teste).
  ## Deduplicacao: FEN repetida entre as novas e assinatura de
  ## features ja presente no dataset original saem fora.
  let original = readFile(path3("dataset-fase4.bin"))
  doAssert original[0 .. 3] == "XDT3"
  var off = 4
  proc rdI32(): int32 =
    copyMem(addr result, unsafeAddr original[off], 4); off += 4
  let depth = rdI32()
  let nTrain = int(rdI32())
  let nTest = int(rdI32())
  let d = loadDataset3("dataset-fase4.bin")
  doAssert d.feats.len == nTrain + nTest
  var assinaturas = initTable[string, bool]()
  for feats in d.feats:
    var sig = newString(feats.len * 2)
    if feats.len > 0:
      copyMem(addr sig[0], unsafeAddr feats[0], feats.len * 2)
    assinaturas[sig] = true
  var fontes: seq[(string, seq[PosRot])] = @[
    ("lichess-novo", lerRotuladas("posicoes-lichess-rotuladas.txt")),
    ("stockfish2000", lerRotuladas("posicoes-escada-rotuladas.txt")),
    ("autojogo" & $cand,
     lerRotuladas(&"posicoes-auto{cand}-rotuladas.txt"))]
  var vistos = initTable[string, bool]()
  var novos: seq[PosRot] = @[]
  var contagem: seq[string] = @[]
  var dupFen, dupFeat = 0
  for (fonte, lista) in fontes:
    var aceitas = 0
    for p in lista:
      if p.fen in vistos:
        inc dupFen
        continue
      vistos[p.fen] = true
      let feats = featuresOf(parseFen(p.fen))
      var sig = newString(feats.len * 2)
      if feats.len > 0:
        copyMem(addr sig[0], unsafeAddr feats[0], feats.len * 2)
      if sig in assinaturas:
        inc dupFeat
        continue
      assinaturas[sig] = true
      novos.add p
      inc aceitas
    contagem.add &"{fonte} {aceitas}/{lista.len}"
  # grava: cabecalho novo + registros originais verbatim + novos
  var outF = open(path3(&"dataset-candidato{cand}.bin"), fmWrite)
  var magic = "XDT3"
  discard outF.writeBuffer(addr magic[0], 4)
  var d32 = depth
  var nt32 = int32(nTrain + novos.len)
  var nte32 = int32(nTest)
  discard outF.writeBuffer(addr d32, 4)
  discard outF.writeBuffer(addr nt32, 4)
  discard outF.writeBuffer(addr nte32, 4)
  discard outF.writeBuffer(unsafeAddr original[16],
                           original.len - 16)
  for i, p in novos:
    # partida unica por posicao nova, mod 10 == 1 (so ajuste)
    var gid = int32(2000001 + cand * 1000000 + i * 10)
    var sp = 0'i8
    var lab = int16(clamp(p.rotulo, -1500, 1500))
    let feats = featuresOf(parseFen(p.fen))
    var nf = uint8(feats.len)
    discard outF.writeBuffer(addr gid, 4)
    discard outF.writeBuffer(addr sp, 1)
    discard outF.writeBuffer(addr lab, 2)
    discard outF.writeBuffer(addr nf, 1)
    if feats.len > 0:
      discard outF.writeBuffer(unsafeAddr feats[0], feats.len * 2)
  outF.close()
  let resumo = &"montar candidato{cand}: original {nTrain} treino/" &
    &"{nTest} teste + {novos.len} novas (" & contagem.join(", ") &
    &"), duplicadas fora: {dupFen} FEN, {dupFeat} features ja no " &
    &"original; teste split=1 intocado"
  echo resumo
  writeFile(path3(&"resultado-montar{cand}.txt"), resumo & "\n")
  0

# ---------------------------------------------------------- treinar
proc runTreinarCandidato(cand, seedOffset: int): int =
  ## Nasce ternaria do zero, metodo por votos, mesma receita
  ## (cfg5, 25 epocas). Dataset chega pelo conector no Daytona
  ## (dataset-fase3-nnue.bin) ou e o dataset-candidato local.
  var d: Data3
  if fileExists(getAppDir() / "dataset-fase3-nnue.bin"):
    d = loadDataset3("dataset-fase3-nnue.bin")
  else:
    d = loadDataset3(&"dataset-candidato{cand}.bin")
  echo &"treinar candidato{cand}: {d.feats.len} posicoes, " &
       &"ajuste {trainIndices(d).len}, 25 epocas, " &
       &"semente +{seedOffset}"
  let trained = trainVotes3(d, 512, cfg5(25, seedOffset),
                            &"G512cand-seed{cand}")
  let outPath = path3(CandFiles[cand])
  writeWeights3(outPath, trained.net)
  let tm = metrics3(d, trained.net, 2)
  let linha = &"G512cand-seed{cand}: teste fase4 MAE {tm.mae:.2f} " &
    &"cp sinal {tm.signAcc:.1f}% (n={tm.signN}), treino " &
    &"{trained.secs:.0f}s, melhor epoca {trained.bestEpoch} " &
    &"(val {trained.valMae:.1f} cp), semente +{seedOffset}"
  echo linha
  writeFile(path3(&"resultado-treino-candidato{cand}.txt"),
            linha & "\n")
  writeFile(getAppDir() / "resultado-daytona.txt", linha & "\n")
  copyFile(outPath, getAppDir() / "pesos-daytona.bin")
  0

# ---------------------------------------------------------- avaliar
proc erroConjunto(d: Data3, files: openArray[string]):
    tuple[mae, sinal: float, n, sn: int] =
  var nets: seq[Net] = @[]
  for f in files: nets.add loadNet(path3(f))
  var errSum = 0.0
  var ok, sn, n = 0
  for i in 0 ..< d.feats.len:
    if d.split[i] != 1: continue
    var pred = 0.0'f32
    for net in nets: pred += evalFeats(net, d.feats[i])
    pred /= float32(nets.len)
    errSum += abs(float64(pred - d.y[i]))
    inc n
    if abs(d.y[i]) >= 20.0'f32:
      inc sn
      if (pred > 0) == (d.y[i] > 0): inc ok
  (errSum / float64(max(n, 1)),
   100.0 * ok.float / float64(max(sn, 1)), n, sn)

proc runAvaliarCiclo(): int =
  prepararCiclo()
  let d = loadDataset3("dataset-fase4.bin")
  var linhas: seq[string] = @[]
  let atual = erroConjunto(d, AtualFiles)
  linhas.add &"4xG512 atual: MAE {atual.mae:.2f} cp, sinal " &
    &"{atual.sinal:.1f}% (n={atual.sn}, teste {atual.n})"
  let cand = erroConjunto(d, CandFiles)
  linhas.add &"4xG512 candidato: MAE {cand.mae:.2f} cp, sinal " &
    &"{cand.sinal:.1f}% (n={cand.sn}, teste {cand.n})"
  for s in 0 ..< 4:
    let um = erroConjunto(d, [CandFiles[s]])
    linhas.add &"G512cand-seed{s} sozinha: MAE {um.mae:.2f} cp, " &
      &"sinal {um.sinal:.1f}%"
  for l in linhas: echo l
  writeFile(path3("resultado-avaliar.txt"), linhas.join("\n") & "\n")
  0

# --------------------------------------------------------- sparring
proc runSparringCiclo(inicio, nAberturas: int): int =
  ## Candidato x atual, aberturas pareadas a partir de <inicio>,
  ## 5000 nos/lance. Fatiado para rodar em caixinhas em paralelo.
  prepararCiclo()
  if not runPerftChecks():
    echo "FALHA: perft nao bateu"
    return 1
  recordFile = open(path3(&"partidas-sparring-{inicio}.txt"), fmWrite)
  recordFile.writeLine("# sparring ciclo: candidato x atual, " &
    "5000 nos/lance, aberturas " & $(inicio + 1) & ".." &
    $(inicio + nAberturas) & " pareadas")
  # playMatch joga as aberturas 0..<n; para fatiar, roda um confronto
  # por abertura usando o mesmo playGame via playMatch de 1 abertura
  # nao serve (sempre comeca da 0), entao o fatiamento e feito aqui
  # com os motores UCI diretamente.
  var eCand = startEngine(conjuntoSpec("4xG512candidato", @CandFiles))
  var eAtual = startEngine(conjuntoSpec("4xG512atual", @AtualFiles))
  var w, dr, l = 0
  var failures: seq[string] = @[]
  var gameNo = 0
  for oi in inicio ..< inicio + nAberturas:
    let (opName, fen) = Openings[oi]
    for swap in [false, true]:
      inc gameNo
      var g: GameResult
      if not swap:
        g = playGame(eCand, eAtual, fen, 5000)
      else:
        g = playGame(eAtual, eCand, fen, 5000)
      let candWhite = not swap
      let pts = if g.score == "1/2-1/2": 0.5
                elif (g.score == "1-0") == candWhite: 1.0
                else: 0.0
      if pts == 1.0: inc w elif pts == 0.5: inc dr else: inc l
      if g.failure.len > 0: failures.add g.failure
      let linha = &"candidato x atual | abertura {oi + 1} {opName} " &
        &"| candidato de " & (if candWhite: "brancas" else: "pretas") &
        &" | resultado {g.score} ({g.reason}) | {g.plies} " &
        &"meios-lances | lances: " & g.moves.join(" ")
      recordFile.writeLine(linha)
      recordFile.flushFile()
      echo &"  [{gameNo}/{nAberturas * 2}] {opName}: {g.score} " &
           &"({g.reason}) | candidato {w}V {dr}E {l}D"
  eCand.closeEngine()
  eAtual.closeEngine()
  recordFile.close()
  let games = w + dr + l
  let pct = 100.0 * (w.float + 0.5 * dr.float) / games.float
  let resumo = &"sparring aberturas {inicio + 1}..{inicio + nAberturas}: " &
    &"candidato {w}V {dr}E {l}D {w.float + 0.5 * dr.float:.1f}/" &
    &"{games} ({pct:.1f}%), ilegais {failures.len}"
  echo resumo
  writeFile(path3(&"resultado-sparring-{inicio}.txt"), resumo & "\n")
  gravarResultadoDaytona(resumo & "\n")
  if failures.len > 0: 1 else: 0

when isMainModule:
  let argsC = commandLineParams()
  if argsC.len == 0:
    echo "uso: ciclo baixar-novos|escada|autojogo|rotular-lichess|" &
         "montar|treinar|avaliar|sparring|engine"
    quit(1)
  case argsC[0]
  of "baixar-novos":
    quit(runBaixarNovos(parseInt(argsC[1])))
  of "escada":
    quit(runEscada())
  of "autojogo":
    quit(runAutojogo(parseInt(argsC[1]), parseInt(argsC[2])))
  of "rotular-lichess":
    quit(runRotularLichess())
  of "montar":
    quit(runMontar(parseInt(argsC[1])))
  of "treinar":
    quit(runTreinarCandidato(parseInt(argsC[1]), parseInt(argsC[2])))
  of "avaliar":
    quit(runAvaliarCiclo())
  of "sparring":
    quit(runSparringCiclo(parseInt(argsC[1]), parseInt(argsC[2])))
  of "engine":
    var juiza = "C4"
    var pesos = ""
    for a in argsC[1 .. ^1]:
      if a.startsWith("--juiza="): juiza = a[8 .. ^1]
      elif a.startsWith("--pesos="): pesos = a[8 .. ^1]
    if pesos.len == 0:
      pesos = path3("pesos_" & juiza & ".bin")
    runEngine(juiza, pesos)
  else:
    echo "modo desconhecido: " & argsC[0]
    quit(1)
