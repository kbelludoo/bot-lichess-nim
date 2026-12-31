## Fase 3 do experimento de xadrez ternario: destilacao do Stockfish.
##
## O Stockfish 16 e professor externo via UCI (/usr/games/stockfish):
## ele devolve so a nota numerica (info score cp) de cada posicao;
## nenhum codigo nem peso da NNUE dele entra na nossa rede. As
## variantes ternarias nascem ternarias (-1/0/+1 desde o inicio):
##   A2 float 768->128->1 (referencia, mesmo treino da fase 1)
##   C2 ternaria 128 por votos int8 (igual a C da fase 1)
##   C3 ternaria 128 gradiente direto frio (STE): forward sempre
##      quantizado em -1/0/+1 com escala por neuronio, gradiente
##      atravessa a quantizacao para um latente float que nasce
##      pequeno e frio (sem warm-start de rede float treinada)
##   D2 ternaria larga 768->512->1 por votos
## Reaproveita motor.nim inteiro (regras, busca, corredor UCI,
## aberturas da fase 2) via include; o treino segue o desenho de
## experimento.nim (fase 1), adaptado ao dataset rotulado.
##
## Modos:
##   ./fase3 coletar <workers> <posicoesPorWorker>
##   ./fase3 coletar-sf <jogos>
##   ./fase3 juntar            shards -> posicoes.txt (fen, partida)
##   ./fase3 piloto            rotulagem 1000 pos, profundidades 8/10/12
##   ./fase3 rotular <prof> <workers>
##   ./fase3 treinar
##   ./fase3 partidas <nos>
## Reproduzir a fase 3 inteira: ./rodar-fase3.sh

include motor

import std/[os, strutils, strformat, math, times, algorithm, tables,
            httpclient, json, uri]

# ------------------------------------------------------------------ rng
type Rng3 = object
  s: uint64
proc next(r: var Rng3): uint64 =
  r.s = r.s xor (r.s shl 13); r.s = r.s xor (r.s shr 7)
  r.s = r.s xor (r.s shl 17); r.s
proc initRng3(seed: uint64): Rng3 =
  Rng3(s: seed xor 0x9E3779B97F4A7C15'u64)
proc randFloat(r: var Rng3): float32 =
  float32(r.next() shr 40) / float32(1 shl 24)
proc randInt(r: var Rng3, n: int): int = int(r.next() mod uint64(n))
proc gauss(r: var Rng3): float32 =
  let u1 = max(r.randFloat(), 1e-9'f32)
  let u2 = r.randFloat()
  sqrt(-2.0'f32 * ln(u1)) * cos(2.0'f32 * PI.float32 * u2)
proc shuffle3(r: var Rng3, a: var seq[int]) =
  for i in countdown(a.len - 1, 1):
    let j = r.randInt(i + 1)
    swap(a[i], a[j])

const Seed3 = 20261231'u64
const Dir3 = "."
proc path3(name: string): string = getAppDir() / name

# --------------------------------------------------------------- coleta
## Partidas nossas contra nos mesmos (juizas A/C/D da fase 1, busca de
## 400 nos, 10% de lance aleatorio para diversificar) a partir das 20
## aberturas da fase 2 com variacao inicial aleatoria. Coleta posicao
## a cada meio-lance a partir do 6o, teto de 44 por partida.
proc playCollectGame(rng: var Rng3, nets: array[3, Net],
                     nodes: int): seq[string] =
  let op = Openings[rng.randInt(Openings.len)]
  var st = parseFen(op[1])
  var history = @[st.hash]
  # variacao inicial: 0..6 meios-lances aleatorios
  let varPlies = rng.randInt(7)
  for _ in 0 ..< varPlies:
    let legal = legalMoves(st)
    if legal.len == 0: break
    st = makeMove(st, legal[rng.randInt(legal.len)])
    history.add st.hash
  let whiteNet = nets[rng.randInt(3)]
  let blackNet = nets[rng.randInt(3)]
  var searchers = [Searcher(nets: @[whiteNet], history: history),
                   Searcher(nets: @[blackNet], history: history)]
  var ply = 0
  while ply < 170 and result.len < 44:
    let legal = legalMoves(st)
    if legal.len == 0: break
    if st.halfmove >= 100 or insufficientMaterial(st): break
    if ply >= 6:
      result.add toFen(st)
    var mv: Move
    if rng.randFloat() < 0.10'f32:
      mv = legal[rng.randInt(legal.len)]
    else:
      let si = if st.white: 0 else: 1
      searchers[si].history = history
      mv = searchRoot(searchers[si], st, nodes).move
    st = makeMove(st, mv)
    history.add st.hash
    inc ply

type CollectArg = tuple[worker, target: int]
proc collectWorker(arg: CollectArg) {.thread.} =
  {.cast(gcsafe).}:
    let dir = getAppDir()
    let nets = [loadNet(dir / "pesos_A.bin"), loadNet(dir / "pesos_C.bin"),
                loadNet(dir / "pesos_D.bin")]
    var rng = initRng3(Seed3 + uint64(arg.worker) * 1000003'u64)
    var f = open(dir / &"posicoes-shard{arg.worker}.txt", fmWrite)
    var got = 0
    var game = 0
    while got < arg.target:
      let fens = playCollectGame(rng, nets, 400)
      let gid = arg.worker * 1000000 + game
      for fen in fens:
        f.writeLine(fen & "\t" & $gid)
        inc got
      inc game
      if game mod 200 == 0:
        f.flushFile()
        echo &"  coletar worker {arg.worker}: {got} posicoes, {game} partidas"
    f.close()
    echo &"  coletar worker {arg.worker}: fim {got} posicoes, {game} partidas"

proc runColetar(workers, perWorker: int): int =
  echo &"== coleta auto-jogo: {workers} workers x {perWorker} posicoes =="
  var threads: seq[Thread[CollectArg]] = newSeq[Thread[CollectArg]](workers)
  for w in 0 ..< workers:
    createThread(threads[w], collectWorker, (w, perWorker))
  joinThreads(threads)
  0

proc runColetarSf(games: int): int =
  ## Partidas nossas (C e A alternando) contra Stockfish Elo 1320,
  ## 1000 nos/lance, coletando posicoes do mesmo jeito. Processo
  ## externo via UCI, como no corredor da fase 2.
  echo &"== coleta contra Stockfish 1320: {games} partidas =="
  var f = open(path3("posicoes-sf.txt"), fmWrite)
  defer: f.close()
  var rng = initRng3(Seed3 + 777)
  var sf = startEngine(sfSpec(1320))
  defer: sf.closeEngine()
  var got = 0
  for g in 0 ..< games:
    let letter = if g mod 2 == 0: "C" else: "A"
    var ours = startEngine(EngSpec(
      name: "nossa-" & letter, cmd: path3("motor"),
      args: @["engine", "--juiza=" & letter,
              "--pesos=" & path3("pesos_" & letter & ".bin")]))
    let op = Openings[rng.randInt(Openings.len)]
    var st = parseFen(op[1])
    var moves: seq[string] = @[]
    let ourWhite = (g div 2) mod 2 == 0
    sf.newGame(); ours.newGame()
    var ply = 0
    var collected = 0
    while ply < 170 and collected < 44:
      let legal = legalMoves(st)
      if legal.len == 0: break
      if st.halfmove >= 100 or insufficientMaterial(st): break
      if ply >= 6:
        f.writeLine(toFen(st) & "\t" & $(9000000 + g))
        inc got; inc collected
      let ourTurn = st.white == ourWhite
      var eng = if ourTurn: addr ours else: addr sf
      eng[].sendLine("position fen " & op[1] &
        (if moves.len > 0: " moves " & moves.join(" ") else: ""))
      eng[].sendLine("go nodes 1000")
      let line = eng[].waitFor("bestmove", 60000)
      let parts = line.splitWhitespace()
      if parts.len < 2:
        echo "FALHA coleta-sf: bestmove vazio"; return 1
      var mv: Move
      try: mv = findLegal(st, parts[1])
      except ValueError:
        echo "FALHA coleta-sf: lance ilegal " & parts[1]; return 1
      moves.add parts[1]
      st = makeMove(st, mv)
      inc ply
    ours.closeEngine()
    if (g + 1) mod 20 == 0:
      f.flushFile()
      echo &"  coleta-sf: {g + 1}/{games} partidas, {got} posicoes"
  echo &"  coleta-sf fim: {got} posicoes de {games} partidas"
  0

proc runJuntar(): int =
  var outF = open(path3("posicoes.txt"), fmWrite)
  defer: outF.close()
  var total = 0
  var games = initTable[int, bool]()
  for name in ["posicoes-shard0.txt", "posicoes-shard1.txt",
               "posicoes-shard2.txt", "posicoes-shard3.txt",
               "posicoes-sf.txt"]:
    let p = path3(name)
    if not fileExists(p): continue
    for line in lines(p):
      if line.len == 0: continue
      outF.writeLine(line)
      inc total
      games[parseInt(line.split('\t')[1])] = true
  echo &"posicoes.txt: {total} posicoes de {games.len} partidas"
  if total < 330000:
    echo &"FALHA: {total} < 330000 posicoes coletadas"
    return 1
  0

# ------------------------------------------------------------- rotulador
## Leitura real de info score cp (o bot-lichess-nim do usuario sobe o
## Stockfish por UCI do mesmo jeito, mas a nota exibida la e texto
## fixo; aqui a nota e o numero que o professor devolve). Score mate
## vira +-1500 (teto do corte). Nota convertida para a perspectiva
## das brancas.
proc labelFen(sf: var UciEngine, fen: string, depth: int): int =
  sf.sendLine("position fen " & fen)
  sf.sendLine("go depth " & $depth)
  var score = 0
  var haveScore = false
  while true:
    let line = sf.readLineTimeout(120000)
    if line.startsWith("info") and " score " in line:
      let parts = line.splitWhitespace()
      for i in 0 ..< parts.len - 2:
        if parts[i] == "score":
          if parts[i + 1] == "cp":
            score = parseInt(parts[i + 2]); haveScore = true
          elif parts[i + 1] == "mate":
            let m = parseInt(parts[i + 2])
            score = if m > 0: 1500 elif m < 0: -1500 else: 0
            haveScore = true
    elif line.startsWith("bestmove"):
      break
  if not haveScore:
    raise newException(IOError, "Stockfish sem score para " & fen)
  let whiteToMove = fen.splitWhitespace()[1] == "w"
  if not whiteToMove: score = -score
  clamp(score, -1500, 1500)

proc startTeacher(): UciEngine =
  startEngine(EngSpec(name: "Stockfish-professor",
                      cmd: getEnv("STOCKFISH_PATH", "/usr/games/stockfish"),
                      options: @[("Threads", "1"), ("Hash", "64")]))

proc labelFenNnue(sf: var UciEngine, fen: string): int =
  ## Professor NNUE pura (ordem do usuario em 2026-12-30): comando
  ## eval do Stockfish, linha "NNUE evaluation" em peoes na
  ## perspectiva das brancas, sem busca nenhuma. E a juiza que
  ## estamos copiando, nao o placar da busca.
  sf.sendLine("position fen " & fen)
  sf.sendLine("eval")
  var score = 0
  var have = false
  while true:
    let line = sf.readLineTimeout(60000)
    if line.startsWith("NNUE evaluation"):
      let parts = line.splitWhitespace()
      # NNUE evaluation +0.26 (white side)
      score = clamp(int(round(parseFloat(parts[2]) * 100.0)),
                    -1500, 1500)
      have = true
    if line.startsWith("Final evaluation"):
      if not have:
        # em xeque o eval nao devolve nota NNUE ("none (in check)");
        # excecao declarada: busca curtissima profundidade 2 so
        # nessas posicoes
        return labelFen(sf, fen, 2)
      return score

proc loadPositions(): seq[(string, int)] =
  for line in lines(path3("posicoes.txt")):
    if line.len == 0: continue
    let parts = line.split('\t')
    result.add (parts[0], parseInt(parts[1]))

proc runPiloto(): int =
  ## Regra previa, so velocidade: maior profundidade entre 8/10/12
  ## cuja estimativa de rotular 330000 posicoes com 4 professores em
  ## paralelo fica em ate 45 minutos. Se nenhuma, profundidade 8.
  echo "== piloto de rotulagem (1000 posicoes, so velocidade) =="
  let positions = loadPositions()
  if positions.len < 1000:
    echo "FALHA piloto: posicoes.txt com menos de 1000"
    return 1
  var sf = startTeacher()
  defer: sf.closeEngine()
  # checagem de sinal/ordem de grandeza em 3 posicoes conhecidas
  let checks = [
    (StartFen, -60, 120, "inicial perto de zero"),
    ("rnbqkbnr/pppp1ppp/8/4p3/4P3/8/PPPP1PPP/RNBQKBNR w KQkq - 0 2",
     -80, 120, "e4 e5 equilibrada"),
    ("4k3/8/8/8/8/8/8/4K2Q w - - 0 1", 600, 1500,
     "dama a mais das brancas, muito positiva")]
  for (fen, lo, hi, name) in checks:
    let s = labelFen(sf, fen, 10)
    echo &"  checagem '{name}': {s} cp (esperado {lo}..{hi})"
    if s < lo or s > hi:
      echo "FALHA piloto: sinal/ordem de grandeza fora do esperado"
      return 1
  var chosen = 8
  for depth in [8, 10, 12]:
    let t0 = epochTime()
    var sum = 0
    for i in 0 ..< 1000:
      sum += labelFen(sf, positions[i][0], depth)
    let secs = epochTime() - t0
    let perSec = 1000.0 / secs
    let estMin = 330000.0 / (perSec * 4.0) / 60.0
    echo &"  profundidade {depth}: {perSec:.1f} pos/s (1 professor), " &
         &"estimativa 330k com 4: {estMin:.1f} min (soma notas {sum})"
    if estMin <= 45.0:
      chosen = depth
  echo &"profundidade escolhida pelo piloto: {chosen} " &
       "(regra: maior com estimativa ate 45 min com 4 professores)"
  writeFile(path3("profundidade-professor.txt"), $chosen & "\n")
  0

type LabelArg = tuple[worker, workers, depth: int, nnue: bool]
proc labelWorker(arg: LabelArg) {.thread.} =
  {.cast(gcsafe).}:
    let positions = loadPositions()
    var sf = startTeacher()
    defer: sf.closeEngine()
    let shardName = if arg.nnue: &"rotulos-nnue-shard{arg.worker}.txt"
                    else: &"rotulos-shard{arg.worker}.txt"
    var f = open(path3(shardName), fmWrite)
    var done = 0
    for i in 0 ..< positions.len:
      if i mod arg.workers != arg.worker: continue
      let s = if arg.nnue: labelFenNnue(sf, positions[i][0])
              else: labelFen(sf, positions[i][0], arg.depth)
      f.writeLine($i & "\t" & $s)
      inc done
      if done mod 5000 == 0:
        f.flushFile()
        echo &"  rotular worker {arg.worker}: {done} posicoes"
    f.close()
    echo &"  rotular worker {arg.worker}: fim {done} posicoes"

proc featuresOf(st: State): seq[int16] =
  for sq in 0 ..< 64:
    let p = st.board[sq]
    if p == 0: continue
    result.add int16((if p > 0: 0 else: 384) + (int(abs(p)) - 1) * 64 + sq)

proc runRotular(depth, workers: int, nnue = false): int =
  if nnue:
    echo &"== rotulagem NNUE pura (eval, sem busca), {workers} professores =="
  else:
    echo &"== rotulagem oficial: profundidade {depth}, {workers} professores =="
  var threads: seq[Thread[LabelArg]] = newSeq[Thread[LabelArg]](workers)
  for w in 0 ..< workers:
    createThread(threads[w], labelWorker, (w, workers, depth, nnue))
  joinThreads(threads)
  let positions = loadPositions()
  var labels = newSeq[int](positions.len)
  var have = newSeq[bool](positions.len)
  for w in 0 ..< workers:
    let shardName = if nnue: &"rotulos-nnue-shard{w}.txt"
                    else: &"rotulos-shard{w}.txt"
    for line in lines(path3(shardName)):
      let parts = line.split('\t')
      labels[parseInt(parts[0])] = parseInt(parts[1])
      have[parseInt(parts[0])] = true
  for i in 0 ..< positions.len:
    if not have[i]:
      echo &"FALHA rotulagem: posicao {i} sem rotulo"
      return 1
  # split por partida: embaralha partidas com semente fixa, teste
  # acumula partidas inteiras ate >=30000, treino ate 300000 exatas
  var gameIds: seq[int] = @[]
  var seen = initTable[int, bool]()
  for (_, gid) in positions:
    if gid notin seen:
      seen[gid] = true
      gameIds.add gid
  var rng = initRng3(Seed3 + 4242)
  rng.shuffle3(gameIds)
  var byGame = initTable[int, seq[int]]()
  for i, (_, gid) in positions:
    byGame.mgetOrPut(gid, @[]).add i
  var split = newSeq[int8](positions.len)  # 0 treino 1 teste 2 fora
  for i in 0 ..< split.len: split[i] = 2
  var testCount, trainCount = 0
  var testGames, trainGames = 0
  for gid in gameIds:
    if testCount < 30000:
      for i in byGame[gid]: split[i] = 1
      testCount += byGame[gid].len
      inc testGames
    elif trainCount < 300000:
      for i in byGame[gid]:
        if trainCount < 300000:
          split[i] = 0
          inc trainCount
      inc trainGames
  # teste pode passar de 30000 por fechar partida inteira: corta o
  # excedente do fim (posicoes da ultima partida de teste viram fora,
  # nunca treino, para nao vazar partida)
  if testCount > 30000:
    var excess = testCount - 30000
    for i in countdown(positions.len - 1, 0):
      if excess == 0: break
      if split[i] == 1:
        split[i] = 2
        dec excess
        dec testCount
  echo &"split por partida: treino {trainCount} pos de {trainGames} " &
       &"partidas; teste {testCount} pos de {testGames} partidas"
  if trainCount != 300000 or testCount != 30000:
    echo "FALHA split: contagens fora de 300000/30000"
    return 1
  # conferencia de vazamento: nenhuma partida nos dois lados
  var gameSplit = initTable[int, int8]()
  for i, (_, gid) in positions:
    if split[i] == 2: continue
    if gid in gameSplit and gameSplit[gid] != split[i]:
      echo &"FALHA vazamento: partida {gid} em treino e teste"
      return 1
    gameSplit[gid] = split[i]
  echo "conferencia de vazamento por partida: OK (100% das posicoes)"
  let datasetName = if nnue: "dataset-fase3-nnue.bin"
                    else: "dataset-fase3.bin"
  var f = open(path3(datasetName), fmWrite)
  var magic = "XDT3"
  discard f.writeBuffer(addr magic[0], 4)
  var hdr = [int32(if nnue: -1 else: depth), int32(trainCount),
             int32(testCount)]
  discard f.writeBuffer(addr hdr[0], 12)
  var meanAbs = 0.0
  var written = 0
  for i, (fen, gid) in positions:
    if split[i] == 2: continue
    let feats = featuresOf(parseFen(fen))
    var g32 = int32(gid)
    var sp = split[i]
    var lab = int16(labels[i])
    var nf = uint8(feats.len)
    discard f.writeBuffer(addr g32, 4)
    discard f.writeBuffer(addr sp, 1)
    discard f.writeBuffer(addr lab, 2)
    discard f.writeBuffer(addr nf, 1)
    discard f.writeBuffer(addr feats[0], feats.len * 2)
    meanAbs += abs(labels[i].float)
    inc written
  f.close()
  meanAbs /= written.float
  let professorTxt = if nnue: "NNUE pura (eval, sem busca; ordem do usuario)"
                     else: &"busca profundidade {depth}"
  let manifesto = &"""dataset fase 3 (destilacao Stockfish 16, UCI)
professor: {professorTxt}
semente: {Seed3}
origem: auto-jogo nosso (juizas A/C/D, 400 nos, 10% aleatorio) das 20
  aberturas da fase 2 com variacao inicial + partidas contra
  Stockfish Elo 1320 (1000 nos); teto 44 posicoes/partida
treino: {trainCount} posicoes de {trainGames} partidas
teste: {testCount} posicoes de {testGames} partidas (outras)
nota media absoluta do professor: {meanAbs:.0f} cp (corte +-1500)
formato {datasetName}: magic XDT3, professor(-1=NNUE)/treino/teste
  int32, depois por posicao: partida int32, split int8 (0/1),
  rotulo int16 cp brancas, nfeat uint8, feats int16[n]
"""
  writeFile(path3(if nnue: "dataset-fase3-nnue.manifesto.txt"
                  else: "dataset-fase3.manifesto.txt"), manifesto)
  echo manifesto
  0

# ---------------------------------------------------------------- treino
## Mesmo desenho da fase 1 (experimento.nim): entrada esparsa 768,
## tanh, Huber 0.4, lote 128, Adam nas partes float, votos int8 nas
## ternarias por voto. C3 segue a receita BitNet/BitLinear que o
## usuario trouxe: QAT desde o inicio (forward sempre ternario),
## pesos latentes float so no treino, reescala absmean (media dos
## valores absolutos) por neuronio/coluna -- mais fino que o
## per-tensor do BitNet original -- arredondamento com clamp em
## [-1,1] e gradiente direto (STE) no backward. Nada de converter
## rede float pronta: nasce quantizada, como o texto dele diz.
type
  Data3 = object
    feats: seq[seq[int16]]
    y: seq[float32]
    game: seq[int32]
    split: seq[int8]       # 0 treino 1 teste; val = treino com
                           # partida mod 10 == 0 (dentro do treino)
    depth: int
  Cfg3 = object
    epochs, batch: int
    lrA, lrScale, voteK, s1Init, s2Init, huber: float32
    voteThr: int
    seed: uint64

proc loadDataset3(name = "dataset-fase4.bin"): Data3 =
  let data = readFile(path3(name))
  doAssert data[0 .. 3] == "XDT3"
  var off = 4
  proc rdI32(): int32 =
    copyMem(addr result, unsafeAddr data[off], 4); off += 4
  result.depth = int(rdI32())
  let nTrain = int(rdI32()); let nTest = int(rdI32())
  for _ in 0 ..< nTrain + nTest:
    var gid: int32; var sp: int8; var lab: int16; var nf: uint8
    copyMem(addr gid, unsafeAddr data[off], 4); off += 4
    copyMem(addr sp, unsafeAddr data[off], 1); off += 1
    copyMem(addr lab, unsafeAddr data[off], 2); off += 2
    copyMem(addr nf, unsafeAddr data[off], 1); off += 1
    var feats = newSeq[int16](int(nf))
    copyMem(addr feats[0], unsafeAddr data[off], int(nf) * 2)
    off += int(nf) * 2
    result.feats.add feats
    result.y.add float32(lab)
    result.game.add gid
    result.split.add sp
  doAssert off == data.len

proc isVal(d: Data3, i: int): bool =
  d.split[i] == 0 and (d.game[i] mod 10) == 0
proc isTrainFit(d: Data3, i: int): bool =
  d.split[i] == 0 and (d.game[i] mod 10) != 0

proc evalFeats(net: Net, feats: openArray[int16]): float32 =
  let H = net.H
  if net.kind == 0:
    var h: array[4096, float32]
    for k in 0 ..< H: h[k] = net.b1[k]
    for fi in feats:
      let base = int(fi) * H
      for k in 0 ..< H: h[k] += net.w1[base + k]
    var s = net.b2
    for k in 0 ..< H: s += net.w2[k] * fastTanh(h[k])
    s * YScale
  else:
    var acc: array[4096, int16]
    for k in 0 ..< H: acc[k] = 0
    for fi in feats:
      let base = int(fi) * H
      for k in 0 ..< H: acc[k] += int16(net.t1[base + k])
    var s = net.b2
    for k in 0 ..< H:
      let h = fastTanh(net.s1[k] * float32(acc[k]) + net.b1[k])
      s += float32(net.t2[k]) * net.s2[k] * h
    s * YScale

proc evalFeatsInt8(net: Net, feats: openArray[int16]): float32 =
  ## Inferencia extra estilo BitNet: ativacao oculta quantizada int8
  ## (escala 1/127, tanh em [-1,1]) antes da camada de saida. So
  ## medicao; o arquivo de pesos e o mesmo da variante ternaria.
  let H = net.H
  var acc: array[4096, int16]
  for k in 0 ..< H: acc[k] = 0
  for fi in feats:
    let base = int(fi) * H
    for k in 0 ..< H: acc[k] += int16(net.t1[base + k])
  var s = net.b2
  for k in 0 ..< H:
    let h = fastTanh(net.s1[k] * float32(acc[k]) + net.b1[k])
    let q = clamp(round(h * 127.0'f32), -127.0'f32, 127.0'f32) / 127.0'f32
    s += float32(net.t2[k]) * net.s2[k] * q
  s * YScale

type Metrics3 = object
  mae, signAcc: float
  signN, n: int

proc metrics3(d: Data3, net: Net, which: int,
              int8Act = false): Metrics3 =
  ## which: 0 = ajuste, 1 = validacao, 2 = teste
  var errSum = 0.0
  var ok, sn = 0
  for i in 0 ..< d.feats.len:
    let take = case which
      of 0: d.isTrainFit(i)
      of 1: d.isVal(i)
      else: d.split[i] == 1
    if not take: continue
    let pred = if int8Act: evalFeatsInt8(net, d.feats[i])
               else: evalFeats(net, d.feats[i])
    errSum += abs(float64(pred - d.y[i]))
    inc result.n
    if abs(d.y[i]) >= 20.0'f32:
      inc sn
      if (pred > 0) == (d.y[i] > 0): inc ok
  result.mae = errSum / float64(max(result.n, 1))
  result.signAcc = if sn > 0: 100.0 * ok.float / sn.float else: 0.0
  result.signN = sn

proc packTernary3(t: openArray[int8]): seq[uint8] =
  result = newSeq[uint8]((t.len + 4) div 5)
  for i in 0 ..< t.len:
    result[i div 5] += uint8(int(t[i]) + 1) *
      uint8([1, 3, 9, 27, 81][i mod 5])

proc writeWeights3(path: string, net: Net) =
  var f = open(path, fmWrite)
  defer: f.close()
  var magic = "XDT1"
  discard f.writeBuffer(addr magic[0], 4)
  var H = int32(net.H)
  var kind = int32(net.kind)
  discard f.writeBuffer(addr H, 4)
  discard f.writeBuffer(addr kind, 4)
  if net.kind == 0:
    discard f.writeBuffer(addr net.w1[0], net.w1.len * 4)
    discard f.writeBuffer(addr net.w2[0], net.w2.len * 4)
    discard f.writeBuffer(addr net.b1[0], net.b1.len * 4)
    discard f.writeBuffer(addr net.b2, 4)
  else:
    discard f.writeBuffer(addr net.s1[0], net.s1.len * 4)
    discard f.writeBuffer(addr net.s2[0], net.s2.len * 4)
    discard f.writeBuffer(addr net.b1[0], net.b1.len * 4)
    discard f.writeBuffer(addr net.b2, 4)
    let p1 = packTernary3(net.t1)
    let p2 = packTernary3(net.t2)
    discard f.writeBuffer(addr p1[0], p1.len)
    discard f.writeBuffer(addr p2[0], p2.len)

proc adamStep3(param, grad, m, v: var seq[float32], lr, bc1, bc2: float32) =
  {.push checks: off, overflowChecks: off.}
  for i in 0 ..< param.len:
    let g = grad[i]
    m[i] = 0.9'f32 * m[i] + 0.1'f32 * g
    v[i] = 0.999'f32 * v[i] + 0.001'f32 * g * g
    param[i] -= lr * (m[i] / bc1) / (sqrt(v[i] / bc2) + 1e-8'f32)
  {.pop.}

proc cosineLr(base, frac: float32): float32 =
  base * (0.01'f32 + 0.99'f32 * 0.5'f32 * (1.0'f32 + cos(PI.float32 * frac)))

var TrainLimit4 = 0
proc trainIndices(d: Data3): seq[int] =
  for i in 0 ..< d.feats.len:
    if d.isTrainFit(i): result.add i
  if TrainLimit4 > 0 and TrainLimit4 < result.len:
    var rng = initRng3(Seed3 + 31337)
    rng.shuffle3(result)
    result.setLen(TrainLimit4)

## A2 float: identico ao trainFloat da fase 1, com checkpoint pela
## validacao (melhor MAE de validacao, avaliado a cada 2 epocas).
proc trainFloat3(d: Data3, H: int, cfg: Cfg3, name: string):
    tuple[net: Net, secs: float, bestEpoch: int, valMae: float] =
  let t0 = epochTime()
  var rngInit = initRng3(cfg.seed)
  var rngShuf = initRng3(cfg.seed + 999)
  var net = Net(kind: 0, H: H, w1: newSeq[float32](Nin * H),
                w2: newSeq[float32](H), b1: newSeq[float32](H))
  for i in 0 ..< net.w1.len: net.w1[i] = rngInit.gauss() * 0.15'f32
  for k in 0 ..< H: net.w2[k] = rngInit.gauss() * 0.125'f32
  var g1 = newSeq[float32](Nin * H)
  var g2 = newSeq[float32](H); var gb1 = newSeq[float32](H)
  var gb2 = 0.0'f32
  var m1 = newSeq[float32](Nin * H); var v1 = newSeq[float32](Nin * H)
  var m2 = newSeq[float32](H); var v2 = newSeq[float32](H)
  var mb1 = newSeq[float32](H); var vb1 = newSeq[float32](H)
  var mb2, vb2 = 0.0'f32
  var idx = trainIndices(d)
  var bestVal = 1e18
  var bestNet = net
  var step = 0
  let totalSteps = cfg.epochs * ((idx.len + cfg.batch - 1) div cfg.batch)
  for epoch in 0 ..< cfg.epochs:
    rngShuf.shuffle3(idx)
    var b = 0
    while b < idx.len:
      let bhi = min(b + cfg.batch, idx.len)
      for i in 0 ..< g1.len: g1[i] = 0
      for k in 0 ..< H: g2[k] = 0; gb1[k] = 0
      gb2 = 0
      {.push checks: off, overflowChecks: off.}
      for ii in b ..< bhi:
        let i = idx[ii]
        var h: array[4096, float32]
        for k in 0 ..< H: h[k] = net.b1[k]
        for fi in d.feats[i]:
          let base = int(fi) * H
          for k in 0 ..< H: h[k] += net.w1[base + k]
        var pred = net.b2
        for k in 0 ..< H:
          h[k] = fastTanh(h[k])
          pred += net.w2[k] * h[k]
        let err = pred - d.y[i] / YScale
        let dOut = clamp(err, -cfg.huber, cfg.huber)
        gb2 += dOut
        var delta: array[4096, float32]
        for k in 0 ..< H:
          g2[k] += dOut * h[k]
          delta[k] = dOut * net.w2[k] * (1.0'f32 - h[k] * h[k])
          gb1[k] += delta[k]
        for fi in d.feats[i]:
          let base = int(fi) * H
          for k in 0 ..< H: g1[base + k] += delta[k]
      {.pop.}
      inc step
      let lr = cosineLr(cfg.lrA, step.float32 / totalSteps.float32)
      let bc1 = 1.0'f32 - pow(0.9'f32, step.float32)
      let bc2 = 1.0'f32 - pow(0.999'f32, step.float32)
      adamStep3(net.w1, g1, m1, v1, lr, bc1, bc2)
      adamStep3(net.w2, g2, m2, v2, lr, bc1, bc2)
      adamStep3(net.b1, gb1, mb1, vb1, lr, bc1, bc2)
      mb2 = 0.9'f32 * mb2 + 0.1'f32 * gb2
      vb2 = 0.999'f32 * vb2 + 0.001'f32 * gb2 * gb2
      net.b2 -= lr * (mb2 / bc1) / (sqrt(vb2 / bc2) + 1e-8'f32)
      b = bhi
    if epoch mod 2 == 1 or epoch == cfg.epochs - 1:
      let vm = metrics3(d, net, 1)
      echo &"  {name} epoca {epoch + 1}: MAE validacao {vm.mae:.1f} cp"
      if vm.mae < bestVal:
        bestVal = vm.mae
        bestNet = net
        result.bestEpoch = epoch + 1
  (bestNet, epochTime() - t0, result.bestEpoch, bestVal)

## C2/D2 ternaria por votos int8: identico ao trainTernary da fase 1.
proc trainVotes3(d: Data3, H: int, cfg: Cfg3, name: string):
    tuple[net: Net, secs: float, bestEpoch: int, valMae: float] =
  let t0 = epochTime()
  var rngInit = initRng3(cfg.seed)
  var rngShuf = initRng3(cfg.seed + 999)
  var net = Net(kind: 2, H: H, t1: newSeq[int8](Nin * H),
                t2: newSeq[int8](H), s1: newSeq[float32](H),
                s2: newSeq[float32](H), b1: newSeq[float32](H))
  for i in 0 ..< net.t1.len:
    let r = rngInit.randFloat()
    net.t1[i] = if r < 0.4: -1'i8 elif r < 0.6: 0'i8 else: 1'i8
  for k in 0 ..< H:
    net.t2[k] = if rngInit.randFloat() < 0.5: -1'i8 else: 1'i8
    net.s1[k] = clamp(cfg.s1Init * exp(rngInit.gauss() * 0.7'f32),
                      0.01'f32, 0.5'f32)
    net.s2[k] = clamp(cfg.s2Init * exp(rngInit.gauss() * 0.7'f32),
                      0.02'f32, 1.0'f32)
  var votes1 = newSeq[int8](Nin * H)
  var votes2 = newSeq[int8](H)
  var g1 = newSeq[float32](Nin * H)
  var g2 = newSeq[float32](H)
  var gs1 = newSeq[float32](H); var gs2 = newSeq[float32](H)
  var gb1 = newSeq[float32](H)
  var gb2 = 0.0'f32
  var ms1 = newSeq[float32](H); var vs1 = newSeq[float32](H)
  var ms2 = newSeq[float32](H); var vs2 = newSeq[float32](H)
  var mb1 = newSeq[float32](H); var vb1 = newSeq[float32](H)
  var mb2, vb2 = 0.0'f32
  var touched = newSeq[bool](Nin)
  var touchedList: seq[int] = @[]
  var idx = trainIndices(d)
  var bestVal = 1e18
  var bestNet = net
  var step = 0
  let totalSteps = cfg.epochs * ((idx.len + cfg.batch - 1) div cfg.batch)
  for epoch in 0 ..< cfg.epochs:
    rngShuf.shuffle3(idx)
    var b = 0
    while b < idx.len:
      let bhi = min(b + cfg.batch, idx.len)
      for k in 0 ..< H: g2[k] = 0; gs1[k] = 0; gs2[k] = 0; gb1[k] = 0
      gb2 = 0
      var errAbs = 0.0'f32
      touchedList.setLen(0)
      {.push checks: off, overflowChecks: off.}
      for ii in b ..< bhi:
        let i = idx[ii]
        var acc: array[4096, int16]
        for k in 0 ..< H: acc[k] = 0
        for fi in d.feats[i]:
          let base = int(fi) * H
          for k in 0 ..< H: acc[k] += int16(net.t1[base + k])
          if not touched[int(fi)]:
            touched[int(fi)] = true
            touchedList.add int(fi)
        var h: array[4096, float32]
        var pred = net.b2
        for k in 0 ..< H:
          h[k] = fastTanh(net.s1[k] * float32(acc[k]) + net.b1[k])
          pred += float32(net.t2[k]) * net.s2[k] * h[k]
        let err = pred - d.y[i] / YScale
        let dOut = clamp(err, -cfg.huber, cfg.huber)
        gb2 += dOut
        errAbs += abs(err)
        var delta: array[4096, float32]
        for k in 0 ..< H:
          g2[k] += dOut * h[k] * net.s2[k]
          gs2[k] += dOut * float32(net.t2[k]) * h[k]
          delta[k] = dOut * float32(net.t2[k]) * net.s2[k] *
                     (1.0'f32 - h[k] * h[k])
          gb1[k] += delta[k]
          gs1[k] += delta[k] * float32(acc[k])
        for fi in d.feats[i]:
          let base = int(fi) * H
          for k in 0 ..< H: g1[base + k] += delta[k]
      {.pop.}
      inc step
      let frac = step.float32 / totalSteps.float32
      let meanErr = errAbs / float32(bhi - b)
      let voteScale = cfg.voteK * clamp(meanErr, 0.05'f32, 1.0'f32) *
                      (0.4'f32 + 0.6'f32 * 0.5'f32 *
                       (1.0'f32 + cos(PI.float32 * frac)))
      {.push checks: off, overflowChecks: off.}
      var ss = 0.0'f64
      for fi in touchedList:
        let base = fi * H
        for k in 0 ..< H:
          let g = float64(g1[base + k] * net.s1[k])
          ss += g * g
      let rms1 = float32(sqrt(ss / float64(max(touchedList.len * H, 1))) +
                         1e-12)
      for fi in touchedList:
        let base = fi * H
        for k in 0 ..< H:
          let g = g1[base + k] * net.s1[k]
          g1[base + k] = 0
          var v = int(voteScale * abs(g) / rms1 + 0.5'f32)
          if v > 3: v = 3
          if v == 0: continue
          let dir = if g > 0: -v else: v
          var a = int(votes1[base + k]) + dir
          if a >= cfg.voteThr:
            if net.t1[base + k] < 1: net.t1[base + k] += 1
            a = 0
          elif a <= -cfg.voteThr:
            if net.t1[base + k] > -1: net.t1[base + k] -= 1
            a = 0
          votes1[base + k] = int8(clamp(a, -120, 120))
        touched[fi] = false
      var ss2 = 0.0'f64
      for k in 0 ..< H: ss2 += float64(g2[k]) * float64(g2[k])
      let rms2 = float32(sqrt(ss2 / float64(H)) + 1e-12)
      for k in 0 ..< H:
        var v = int(voteScale * abs(g2[k]) / rms2 + 0.5'f32)
        if v > 3: v = 3
        if v == 0: continue
        let dir = if g2[k] > 0: -v else: v
        var a = int(votes2[k]) + dir
        if a >= cfg.voteThr:
          if net.t2[k] < 1: net.t2[k] += 1
          a = 0
        elif a <= -cfg.voteThr:
          if net.t2[k] > -1: net.t2[k] -= 1
          a = 0
        votes2[k] = int8(clamp(a, -120, 120))
      {.pop.}
      let lrS = cosineLr(cfg.lrScale, frac)
      let bc1 = 1.0'f32 - pow(0.9'f32, step.float32)
      let bc2 = 1.0'f32 - pow(0.999'f32, step.float32)
      adamStep3(net.s1, gs1, ms1, vs1, lrS, bc1, bc2)
      adamStep3(net.s2, gs2, ms2, vs2, lrS, bc1, bc2)
      adamStep3(net.b1, gb1, mb1, vb1, lrS, bc1, bc2)
      mb2 = 0.9'f32 * mb2 + 0.1'f32 * gb2
      vb2 = 0.999'f32 * vb2 + 0.001'f32 * gb2 * gb2
      net.b2 -= lrS * (mb2 / bc1) / (sqrt(vb2 / bc2) + 1e-8'f32)
      for k in 0 ..< H:
        net.s1[k] = clamp(net.s1[k], 0.003'f32, 1.0'f32)
        net.s2[k] = clamp(net.s2[k], 0.003'f32, 2.0'f32)
      b = bhi
    if epoch mod 2 == 1 or epoch == cfg.epochs - 1:
      let vm = metrics3(d, net, 1)
      echo &"  {name} epoca {epoch + 1}: MAE validacao {vm.mae:.1f} cp"
      if vm.mae < bestVal:
        bestVal = vm.mae
        bestNet = net
        result.bestEpoch = epoch + 1
  (bestNet, epochTime() - t0, result.bestEpoch, bestVal)

## C3 BitLinear/QAT: latente float frio, forward ternario com absmean
## por neuronio (coluna da camada 1; camada 2 com absmean global,
## porque absmean por neuronio nela degenera: s2[k]=|w2[k]| faria o
## peso efetivo igual ao latente). STE: gradiente do peso efetivo
## passa direto ao latente dentro da faixa de clamp.
proc quantizeBitLinear(w1, w2: seq[float32], H: int):
    tuple[t1, t2: seq[int8], s1, s2: seq[float32]] =
  result.t1 = newSeq[int8](w1.len)
  result.t2 = newSeq[int8](H)
  result.s1 = newSeq[float32](H)
  result.s2 = newSeq[float32](H)
  for k in 0 ..< H:
    var meanAbs = 0.0'f32
    for fi in 0 ..< Nin:
      meanAbs += abs(w1[fi * H + k])
    meanAbs = max(meanAbs / Nin.float32, 1e-6'f32)
    result.s1[k] = meanAbs
    for fi in 0 ..< Nin:
      result.t1[fi * H + k] = int8(clamp(
        round(w1[fi * H + k] / meanAbs), -1.0'f32, 1.0'f32))
  var meanAbs2 = 0.0'f32
  for k in 0 ..< H: meanAbs2 += abs(w2[k])
  meanAbs2 = max(meanAbs2 / H.float32, 1e-6'f32)
  for k in 0 ..< H:
    result.s2[k] = meanAbs2
    result.t2[k] = int8(clamp(round(w2[k] / meanAbs2),
                              -1.0'f32, 1.0'f32))

proc trainBitLinear3(d: Data3, H: int, cfg: Cfg3, name: string):
    tuple[net: Net, secs: float, bestEpoch: int, valMae: float] =
  let t0 = epochTime()
  var rngInit = initRng3(cfg.seed)
  var rngShuf = initRng3(cfg.seed + 999)
  var w1 = newSeq[float32](Nin * H)
  var w2 = newSeq[float32](H)
  var b1 = newSeq[float32](H)
  var b2 = 0.0'f32
  for i in 0 ..< w1.len: w1[i] = rngInit.gauss() * 0.15'f32
  for k in 0 ..< H: w2[k] = rngInit.gauss() * 0.125'f32
  var g1 = newSeq[float32](Nin * H)
  var g2 = newSeq[float32](H); var gb1 = newSeq[float32](H)
  var gb2 = 0.0'f32
  var m1 = newSeq[float32](Nin * H); var v1 = newSeq[float32](Nin * H)
  var m2 = newSeq[float32](H); var v2 = newSeq[float32](H)
  var mb1 = newSeq[float32](H); var vb1 = newSeq[float32](H)
  var mb2, vb2 = 0.0'f32
  var idx = trainIndices(d)
  var bestVal = 1e18
  var bestNet: Net
  var step = 0
  let totalSteps = cfg.epochs * ((idx.len + cfg.batch - 1) div cfg.batch)
  for epoch in 0 ..< cfg.epochs:
    rngShuf.shuffle3(idx)
    var b = 0
    while b < idx.len:
      let bhi = min(b + cfg.batch, idx.len)
      # quantiza uma vez por lote (absmean por neuronio)
      let q = quantizeBitLinear(w1, w2, H)
      for i in 0 ..< g1.len: g1[i] = 0
      for k in 0 ..< H: g2[k] = 0; gb1[k] = 0
      gb2 = 0
      {.push checks: off, overflowChecks: off.}
      for ii in b ..< bhi:
        let i = idx[ii]
        var acc: array[4096, int16]
        for k in 0 ..< H: acc[k] = 0
        for fi in d.feats[i]:
          let base = int(fi) * H
          for k in 0 ..< H: acc[k] += int16(q.t1[base + k])
        var h: array[4096, float32]
        var pred = b2
        for k in 0 ..< H:
          h[k] = fastTanh(q.s1[k] * float32(acc[k]) + b1[k])
          pred += float32(q.t2[k]) * q.s2[k] * h[k]
        let err = pred - d.y[i] / YScale
        let dOut = clamp(err, -cfg.huber, cfg.huber)
        gb2 += dOut
        var delta: array[4096, float32]
        for k in 0 ..< H:
          g2[k] += dOut * h[k]   # STE: gradiente do efetivo t2*s2
          delta[k] = dOut * float32(q.t2[k]) * q.s2[k] *
                     (1.0'f32 - h[k] * h[k])
          gb1[k] += delta[k]
        for fi in d.feats[i]:
          let base = int(fi) * H
          for k in 0 ..< H:
            # STE com faixa: fora de 1.5*absmean o latente nao recebe
            if abs(w1[base + k]) <= 1.5'f32 * q.s1[k]:
              g1[base + k] += delta[k] * q.s1[k]
      {.pop.}
      inc step
      let lr = cosineLr(cfg.lrA, step.float32 / totalSteps.float32)
      let bc1 = 1.0'f32 - pow(0.9'f32, step.float32)
      let bc2 = 1.0'f32 - pow(0.999'f32, step.float32)
      adamStep3(w1, g1, m1, v1, lr, bc1, bc2)
      adamStep3(w2, g2, m2, v2, lr, bc1, bc2)
      adamStep3(b1, gb1, mb1, vb1, lr, bc1, bc2)
      mb2 = 0.9'f32 * mb2 + 0.1'f32 * gb2
      vb2 = 0.999'f32 * vb2 + 0.001'f32 * gb2 * gb2
      b2 -= lr * (mb2 / bc1) / (sqrt(vb2 / bc2) + 1e-8'f32)
      b = bhi
    if epoch mod 2 == 1 or epoch == cfg.epochs - 1:
      let q = quantizeBitLinear(w1, w2, H)
      let net = Net(kind: 2, H: H, t1: q.t1, t2: q.t2, s1: q.s1,
                    s2: q.s2, b1: b1, b2: b2)
      let vm = metrics3(d, net, 1)
      echo &"  {name} epoca {epoch + 1}: MAE validacao {vm.mae:.1f} cp"
      if vm.mae < bestVal:
        bestVal = vm.mae
        bestNet = net
        result.bestEpoch = epoch + 1
  (bestNet, epochTime() - t0, result.bestEpoch, bestVal)

proc bench3(d: Data3, net: Net, int8Act = false): float =
  var testIdx: seq[int] = @[]
  for i in 0 ..< d.feats.len:
    if d.split[i] == 1: testIdx.add i
  var sum = 0.0'f64
  for i in testIdx:
    sum += float64(if int8Act: evalFeatsInt8(net, d.feats[i])
                   else: evalFeats(net, d.feats[i]))
  let passes = 3
  let t0 = epochTime()
  for _ in 0 ..< passes:
    for i in testIdx:
      sum += float64(if int8Act: evalFeatsInt8(net, d.feats[i])
                     else: evalFeats(net, d.feats[i]))
  let secs = epochTime() - t0
  if sum == 123456789.0: echo "checksum improvavel"
  float(passes * testIdx.len) / secs


# ------------------------------------------------------------- fase 4
## Jogos reais terminados do Lichess (API publica, sem token, so
## estudo pos-jogo) + sparring local ternaria x ternaria. Posicoes
## extraidas vao para posicoes-fase4.txt (fen, partida, fonte) e sao
## rotuladas depois pela NNUE pura do Stockfish local.

proc proxyClient(): HttpClient =
  let p = getEnv("https_proxy", getEnv("HTTPS_PROXY"))
  if p.len > 0:
    let u = parseUri(p)
    var auth = ""
    if u.username.len > 0:
      auth = u.username
      if u.password.len > 0: auth &= ":" & u.password
      auth &= "@"
    result = newHttpClient(timeout = 300_000,
      proxy = newProxy("http://" & auth & u.hostname & ":" & u.port))
  else:
    result = newHttpClient(timeout = 300_000)
  result.headers = newHttpHeaders({
    "Accept": "application/x-ndjson",
    "User-Agent": "xadrez-ternario-fase4 (estudo pos-jogo, kbelludoo)"})

proc runBaixar(user: string, maxGames: int, outName: string): int =
  ## Baixa partidas publicas terminadas de um usuario, sem token.
  let url = "https://lichess.org/api/games/user/" & user &
    "?max=" & $maxGames & "&moves=true&tags=false&clocks=false" &
    "&evals=false&opening=false&ongoing=false&finished=true" &
    "&perfType=bullet,blitz,rapid,classical,correspondence"
  var client = proxyClient()
  defer: client.close()
  for attempt in 1 .. 3:
    let resp = client.get(url)
    echo &"baixar {user}: HTTP {resp.code} (tentativa {attempt})"
    if resp.code == Http429:
      echo "  rate limit do Lichess; esperando 65s"
      sleep(65_000)
      continue
    if resp.code != Http200:
      echo "FALHA baixar: " & resp.status
      return 1
    let body = resp.body
    writeFile(path3(outName), body)
    var n = 0
    for line in body.splitLines():
      if line.len > 10: inc n
    echo &"baixar {user}: {n} partidas, {body.len} bytes -> {outName}"
    return 0
  echo "FALHA baixar: rate limit persistente"
  1

proc sanOf(st: State, m: Move): string =
  ## SAN sem +/#, para casar com a lista de lances do Lichess.
  let piece = st.board[m.fromSq]
  let kind = abs(piece)
  if kind == 6 and abs(m.toSq - m.fromSq) == 2:
    return if m.toSq > m.fromSq: "O-O" else: "O-O-O"
  let isCap = st.board[m.toSq] != 0 or
    (kind == 1 and m.toSq == st.epSq and st.epSq >= 0)
  if kind == 1:
    if isCap:
      result = $chr(ord('a') + m.fromSq mod 8) & "x"
    result &= sqName(m.toSq)
    if m.promo != 0:
      result &= "=" & "NBRQ"[int(m.promo) - 2]
  else:
    result = $" PNBRQK"[int(kind)]
    # desambiguacao: outra peca igual alcanca a mesma casa?
    var others: seq[Move] = @[]
    for om in legalMoves(st):
      if om.toSq == m.toSq and om.fromSq != m.fromSq and
         abs(st.board[om.fromSq]) == kind:
        others.add om
    if others.len > 0:
      var sameFile, sameRank = false
      for om in others:
        if om.fromSq mod 8 == m.fromSq mod 8: sameFile = true
        if om.fromSq div 8 == m.fromSq div 8: sameRank = true
      if not sameFile:
        result &= $chr(ord('a') + m.fromSq mod 8)
      elif not sameRank:
        result &= $chr(ord('1') + m.fromSq div 8)
      else:
        result &= sqName(m.fromSq)
    if isCap: result &= "x"
    result &= sqName(m.toSq)

proc findSan(st: State, san: string): Move =
  let clean = san.strip(chars = {'+', '#', '!', '?'})
  for m in legalMoves(st):
    if sanOf(st, m) == clean:
      return m
  raise newException(ValueError, "SAN nao resolvido: " & san)

type ExtractStats = ref object
  games, positions, skippedGames, badSan: int

proc extractGame(movesSan: seq[string], startFen: string,
                 gid: int, source: string, outF: File,
                 stats: ExtractStats, capPerGame = 40) =
  ## Posicoes reais a partir do meio-lance 12, a cada 2 meios-lances,
  ## fora de xeque (NNUE pura nao avalia em xeque), teto por partida.
  var st = parseFen(startFen)
  var taken = 0
  for ply, san in movesSan:
    if ply >= 12 and ply mod 2 == 0 and taken < capPerGame and
       not inCheck(st, st.white):
      outF.writeLine(toFen(st) & "\t" & $gid & "\t" & source)
      inc taken
      inc stats.positions
    var mv: Move
    try:
      mv = findSan(st, san)
    except ValueError:
      inc stats.badSan
      return
    st = makeMove(st, mv)
  inc stats.games

proc runBaixarBanco(mb: int): int =
  ## Amostra contida do banco publico mensal do Lichess (CC0):
  ## download parcial por Range do arquivo de novembro de 2026,
  ## que o proprio Lichess diz poder ser descomprimido em parte.
  let url = "https://database.lichess.org/standard/" &
    "lichess_db_standard_rated_2026-11.pgn.zst"
  var client = proxyClient()
  defer: client.close()
  client.headers = newHttpHeaders({
    "Range": "bytes=0-" & $(mb * 1024 * 1024 - 1),
    "User-Agent": "xadrez-ternario-fase4 (amostra banco publico)"})
  let resp = client.get(url)
  echo &"baixar-banco: HTTP {resp.code}, {resp.body.len} bytes"
  if resp.code != Http206 and resp.code != Http200:
    echo "FALHA baixar-banco: " & resp.status
    return 1
  writeFile(path3("banco-fase4.pgn.zst.part"), resp.body)
  0

proc extractPgnBanco(outF: File, gid: ref int,
                     seenIds: ref Table[string, bool],
                     stats: ExtractStats, maxGames: int) =
  ## Le banco-fase4.pgn (amostra descomprimida do banco publico),
  ## filtra rating medio >= 1500 e ritmo >= 180s quando as tags
  ## existem, e extrai posicoes como nas outras fontes.
  let path = path3("banco-fase4.pgn")
  if not fileExists(path):
    echo "extrair banco: banco-fase4.pgn ausente, pulando"
    return
  var tags = initTable[string, string]()
  var moveText = ""
  var inMoves = false
  proc flushGame() =
    if stats.games >= maxGames: return
    if moveText.len == 0: return
    let site = tags.getOrDefault("Site")
    let gameId = site.split('/')[^1]
    if gameId.len > 0 and gameId in seenIds:
      inc stats.skippedGames
      return
    let we = try: parseInt(tags.getOrDefault("WhiteElo", "0"))
             except ValueError: 0
    let be = try: parseInt(tags.getOrDefault("BlackElo", "0"))
             except ValueError: 0
    if we > 0 and be > 0 and (we + be) div 2 < 1500:
      inc stats.skippedGames
      return
    let tc = tags.getOrDefault("TimeControl", "")
    if tc.len > 0 and tc != "-":
      let base = try: parseInt(tc.split('+')[0]) except ValueError: 0
      if base > 0 and base < 180:
        inc stats.skippedGames
        return
    if gameId.len > 0: seenIds[gameId] = true
    # limpa comentarios {..}, numeros de lance e resultado
    var clean = ""
    var depth = 0
    for ch in moveText:
      if ch == '{': inc depth
      elif ch == '}': depth = max(depth - 1, 0)
      elif depth == 0: clean.add ch
    var sans: seq[string] = @[]
    for tok in clean.splitWhitespace():
      if tok in ["1-0", "0-1", "1/2-1/2", "*"]: continue
      var t = tok
      let dot = t.rfind('.')
      if dot >= 0: t = t[dot + 1 .. ^1]
      if t.len > 0: sans.add t
    if sans.len < 20:
      inc stats.skippedGames
      return
    inc gid[]
    extractGame(sans, StartFen, gid[], "banco", outF, stats)
  for line in lines(path):
    if line.startsWith("[Event "):
      flushGame()
      if stats.games >= maxGames: break
      tags = initTable[string, string]()
      moveText = ""
      inMoves = false
    if line.startsWith("["):
      let q1 = line.find('"')
      let q2 = line.rfind('"')
      if q1 > 0 and q2 > q1:
        tags[line[1 ..< line.find(' ')]] = line[q1 + 1 ..< q2]
    elif line.len == 0:
      inMoves = true
    elif inMoves:
      moveText &= line & " "
  flushGame()
  echo &"extrair banco: {stats.games} partidas, " &
       &"{stats.positions} posicoes, puladas {stats.skippedGames}, " &
       &"SAN ruim {stats.badSan}"

proc runExtrair(): int =
  ## Le os ndjson baixados (jogos-fase4-*.ndjson) e o sparring local
  ## (partidas-sparring-fase4.txt, se existir) e gera posicoes-fase4.txt.
  var outF = open(path3("posicoes-fase4.txt"), fmWrite)
  defer: outF.close()
  var gid = 0
  var total = ExtractStats()
  var seenIds = initTable[string, bool]()
  for (file, source) in [("jogos-fase4-bot.ndjson", "bot"),
                         ("jogos-fase4-maia1.ndjson", "publico"),
                         ("jogos-fase4-publico.ndjson", "publico")]:
    if not fileExists(path3(file)):
      echo &"extrair: {file} ausente, pulando fonte {source}"
      continue
    var stats = ExtractStats()
    for line in lines(path3(file)):
      if line.len < 10: continue
      let j = parseJson(line)
      if j{"variant"}.getStr("standard") != "standard":
        inc stats.skippedGames
        continue
      let movesStr = j{"moves"}.getStr("")
      if movesStr.len == 0:
        inc stats.skippedGames
        continue
      let gameId = j{"id"}.getStr("")
      if gameId.len > 0 and gameId in seenIds:
        inc stats.skippedGames
        continue
      if gameId.len > 0: seenIds[gameId] = true
      inc gid
      extractGame(movesStr.splitWhitespace(), StartFen, gid, source,
                  outF, stats)
    echo &"extrair {source}: {stats.games} partidas, " &
         &"{stats.positions} posicoes, puladas {stats.skippedGames}, " &
         &"SAN ruim {stats.badSan}"
    total.games += stats.games
    total.positions += stats.positions
    total.skippedGames += stats.skippedGames
    total.badSan += stats.badSan
  block:
    var stats = ExtractStats()
    var gidRef = new int
    gidRef[] = gid
    var seenRef = new Table[string, bool]
    seenRef[] = seenIds
    extractPgnBanco(outF, gidRef, seenRef, stats, 30_000)
    gid = gidRef[]
    seenIds = seenRef[]
    total.games += stats.games
    total.positions += stats.positions
    total.skippedGames += stats.skippedGames
    total.badSan += stats.badSan
  # sparring local ternaria x ternaria: lances UCI + abertura conhecida
  let sparFile = path3("partidas-sparring-fase4.txt")
  if fileExists(sparFile):
    var stats = ExtractStats()
    for line in lines(sparFile):
      if "lances: " notin line: continue
      let opPart = line.split("abertura ")[1].split(" |")[0]
      let opIdx = parseInt(opPart.splitWhitespace()[0]) - 1
      let fen = Openings[opIdx][1]
      let uciMoves = line.split("lances: ")[1].splitWhitespace()
      var st = parseFen(fen)
      inc gid
      var taken = 0
      for ply, uci in uciMoves:
        if ply >= 6 and ply mod 2 == 0 and taken < 40 and
           not inCheck(st, st.white):
          outF.writeLine(toFen(st) & "\t" & $gid & "\tsparring")
          inc taken
          inc stats.positions
        st = makeMove(st, findLegal(st, uci))
      inc stats.games
    echo &"extrair sparring: {stats.games} partidas, " &
         &"{stats.positions} posicoes"
    total.games += stats.games
    total.positions += stats.positions
  echo &"extrair total: {total.games} partidas, {total.positions} posicoes"
  if total.positions == 0:
    echo "FALHA extrair: nenhuma posicao"
    return 1
  0

proc fase4Spec(name: string): EngSpec =
  EngSpec(name: "nossa-" & name,
          cmd: absolutePath(getAppFilename()),
          args: @["engine", "--juiza=" & name,
                  "--pesos=" & path3("pesos_" & name & ".bin")])

proc runSparring(nodes: int): int =
  ## Sparring local escolhido pelo usuario: ternaria contra ternaria
  ## (C2 x C3), partidas pareadas nas 20 aberturas, sem Lichess.
  ## As posicoes entram no estudo via runExtrair; Stockfish so rotula.
  if not runPerftChecks():
    echo "FALHA: perft nao bateu"
    return 1
  if not validateOpenings():
    echo "FALHA: abertura invalida"
    return 1
  recordFile = open(path3("partidas-sparring-fase4.txt"), fmWrite)
  defer: recordFile.close()
  recordFile.writeLine("# sparring fase 4: ternaria x ternaria local, " &
    $nodes & " nos/lance, teto 200 meios-lances")
  let m = playMatch(fase4Spec("C2"), fase4Spec("C3"), nodes, Openings.len)
  printMatchSummary(m)
  writeFile(path3("resultado-sparring-fase4.txt"),
    &"| {m.first} x {m.second} | {m.w}V {m.d}E {m.l}D | " &
    &"{m.points:.1f}/{m.games} ({m.pct:.1f}%) |\n")
  if m.failures.len > 0:
    echo "FALHAS sparring: " & m.failures.join("; ")
    return 1
  echo "sparring: lances ilegais 0; travamentos 0"
  0

proc loadPositions4(): seq[(string, int, string)] =
  for line in lines(path3("posicoes-fase4.txt")):
    if line.len == 0: continue
    let parts = line.split('\t')
    result.add (parts[0], parseInt(parts[1]), parts[2])

type LabelArg4 = tuple[worker, workers: int]
proc labelWorker4(arg: LabelArg4) {.thread.} =
  {.cast(gcsafe).}:
    let positions = loadPositions4()
    var sf = startTeacher()
    defer: sf.closeEngine()
    var f = open(path3(&"rotulos-fase4-shard{arg.worker}.txt"), fmWrite)
    var done = 0
    for i in 0 ..< positions.len:
      if i mod arg.workers != arg.worker: continue
      let s = labelFenNnue(sf, positions[i][0])
      f.writeLine($i & "\t" & $s)
      inc done
      if done mod 10000 == 0:
        f.flushFile()
        echo &"  rotular4 worker {arg.worker}: {done} posicoes"
    f.close()
    echo &"  rotular4 worker {arg.worker}: fim {done} posicoes"

proc runRotular4(workers: int): int =
  ## Piloto de velocidade primeiro; tamanho escolhido por tempo alvo
  ## de ate 25 min com os workers, mirando 640 mil posicoes no total
  ## (600k treino + 40k teste), sempre acima das 330k da fase 3 se o
  ## material extraido permitir. Escolha declarada antes de rotular.
  let positions = loadPositions4()
  echo &"rotular4: {positions.len} posicoes extraidas"
  if positions.len < 10000:
    echo "FALHA rotular4: posicoes de menos"
    return 1
  var sf = startTeacher()
  let pilotN = min(2000, positions.len)
  let t0 = epochTime()
  var sum = 0
  for i in 0 ..< pilotN:
    sum += labelFenNnue(sf, positions[i][0])
  let secs = epochTime() - t0
  sf.closeEngine()
  let perSec = pilotN.float / secs
  echo &"piloto NNUE pura: {perSec:.0f} pos/s (1 professor, soma {sum})"
  var targetTotal = min(positions.len, 880_000)
  let effWorkers = if workers == 0: 4 else: workers
  let estMin = targetTotal.float / (perSec * effWorkers.float) / 60.0
  echo &"alvo {targetTotal} posicoes, estimativa {estMin:.1f} min " &
       &"com {effWorkers} professores"
  if estMin > 25.0:
    targetTotal = int(perSec * effWorkers.float * 25.0 * 60.0)
    echo &"alvo reduzido por tempo para {targetTotal} posicoes"
  let testTarget = min(40_000, targetTotal div 16)
  let trainTarget = targetTotal - testTarget
  echo &"split alvo: treino {trainTarget}, teste {testTarget} (por partida)"
  # rotula so o necessario? rotula tudo extraido ate o alvo na ordem
  # embaralhada por partida seria complexo; rotula as primeiras
  # targetTotal posicoes do arquivo (fontes ja misturadas por partida
  # na extracao nao; por isso embaralha partidas antes e grava ordem)
  var gameIds: seq[int] = @[]
  var seen = initTable[int, bool]()
  var byGame = initTable[int, seq[int]]()
  for i, (_, gid, _) in positions:
    if gid notin seen:
      seen[gid] = true
      gameIds.add gid
    byGame.mgetOrPut(gid, @[]).add i
  var rng = initRng3(Seed3 + 777)
  rng.shuffle3(gameIds)
  var split = newSeq[int8](positions.len)
  for i in 0 ..< split.len: split[i] = 2
  var testCount, trainCount, testGames, trainGames = 0
  for gid in gameIds:
    if testCount < testTarget:
      for i in byGame[gid]: split[i] = 1
      testCount += byGame[gid].len
      inc testGames
    elif trainCount < trainTarget:
      for i in byGame[gid]:
        if trainCount < trainTarget:
          split[i] = 0
          inc trainCount
      inc trainGames
  if testCount > testTarget:
    var excess = testCount - testTarget
    for i in countdown(positions.len - 1, 0):
      if excess == 0: break
      if split[i] == 1:
        split[i] = 2
        dec excess
        dec testCount
  echo &"split por partida: treino {trainCount} de {trainGames} " &
       &"partidas; teste {testCount} de {testGames} partidas"
  # grava posicoes selecionadas para os workers rotularem so elas
  var selF = open(path3("posicoes-fase4-sel.txt"), fmWrite)
  var selIdx: seq[int] = @[]
  for i, (fen, gid, source) in positions:
    if split[i] != 2:
      selF.writeLine(fen & "\t" & $gid & "\t" & source & "\t" & $split[i])
      selIdx.add i
  selF.close()
  if workers == 0:
    # modo selecionar: shards para rotulagem em paralelo no Daytona
    var shardFiles: seq[File] = @[]
    for w in 0 ..< 4:
      shardFiles.add open(path3(&"posicoes-fase4-shard{w}.txt"), fmWrite)
    var selLines: seq[string] = @[]
    for line in lines(path3("posicoes-fase4-sel.txt")):
      selLines.add line
    for i, line in selLines:
      let p = line.split('\t')
      shardFiles[i mod 4].writeLine(p[0] & "\t" & $i)
    for f in shardFiles: f.close()
    echo &"selecionar: {selLines.len} posicoes em 4 shards Daytona"
    return 0
  # rotulagem paralela sobre o arquivo selecionado via posicoes-fase4
  # temporario nao: workers leem posicoes-fase4.txt inteiro; para nao
  # rotular excedente, troca o arquivo por copia selecionada e volta
  copyFile(path3("posicoes-fase4.txt"), path3("posicoes-fase4-todas.txt"))
  copyFile(path3("posicoes-fase4-sel.txt"), path3("posicoes-fase4.txt"))
  var threads: seq[Thread[LabelArg4]] = newSeq[Thread[LabelArg4]](workers)
  for w in 0 ..< workers:
    createThread(threads[w], labelWorker4, (w, workers))
  joinThreads(threads)
  copyFile(path3("posicoes-fase4-todas.txt"), path3("posicoes-fase4.txt"))
  let sel = block:
    var r: seq[(string, int, string, int8)] = @[]
    for line in lines(path3("posicoes-fase4-sel.txt")):
      let p = line.split('\t')
      r.add (p[0], parseInt(p[1]), p[2], int8(parseInt(p[3])))
    r
  var labels = newSeq[int](sel.len)
  var have = newSeq[bool](sel.len)
  for w in 0 ..< workers:
    for line in lines(path3(&"rotulos-fase4-shard{w}.txt")):
      let p = line.split('\t')
      labels[parseInt(p[0])] = parseInt(p[1])
      have[parseInt(p[0])] = true
  for i in 0 ..< sel.len:
    if not have[i]:
      echo &"FALHA rotular4: posicao selecionada {i} sem rotulo"
      return 1
  var gameSplit = initTable[int, int8]()
  for (_, gid, _, sp) in sel:
    if gid in gameSplit and gameSplit[gid] != sp:
      echo &"FALHA vazamento fase4: partida {gid} nos dois lados"
      return 1
    gameSplit[gid] = sp
  echo "conferencia de vazamento por partida fase4: OK (100%)"
  var sourceCount = initTable[string, int]()
  var f = open(path3("dataset-fase4.bin"), fmWrite)
  var magic = "XDT3"
  discard f.writeBuffer(addr magic[0], 4)
  var hdr = [int32(-1), int32(trainCount), int32(testCount)]
  discard f.writeBuffer(addr hdr[0], 12)
  var meanAbs = 0.0
  for i, (fen, gid, source, sp) in sel:
    sourceCount[source] = sourceCount.getOrDefault(source) + 1
    let feats = featuresOf(parseFen(fen))
    var g32 = int32(gid)
    var spv = sp
    var lab = int16(labels[i])
    var nf = uint8(feats.len)
    discard f.writeBuffer(addr g32, 4)
    discard f.writeBuffer(addr spv, 1)
    discard f.writeBuffer(addr lab, 2)
    discard f.writeBuffer(addr nf, 1)
    discard f.writeBuffer(addr feats[0], feats.len * 2)
    meanAbs += abs(labels[i].float)
  f.close()
  meanAbs /= sel.len.float
  var srcLines = ""
  for k, v in sourceCount:
    srcLines &= &"  {k}: {v} posicoes\n"
  let manifesto = &"""dataset fase 4 (jogos reais do Lichess + sparring local)
professor: NNUE pura do Stockfish 16 (eval, sem busca; xeque fora)
semente: {Seed3}
piloto de rotulagem: {perSec:.0f} pos/s com 1 professor; alvo escolhido
  por tempo (ate 25 min com {workers} professores), nao pelo resultado
posicoes extraidas: {positions.len}; selecionadas: {sel.len}
treino: {trainCount} posicoes de {trainGames} partidas
teste: {testCount} posicoes de {testGames} partidas (outras)
fontes no dataset:
{srcLines}nota media absoluta do professor: {meanAbs:.0f} cp (corte +-1500)
extracao: a partir do meio-lance 12 (sparring: 6), a cada 2, teto
  40 posicoes/partida, fora de xeque
formato dataset-fase4.bin: magic XDT3, professor(-1=NNUE)/treino/teste
  int32, depois por posicao: partida int32, split int8 (0/1),
  rotulo int16 cp brancas, nfeat uint8, feats int16[n]
"""
  writeFile(path3("dataset-fase4.manifesto.txt"), manifesto)
  echo manifesto
  0

proc runMontar(): int =
  ## Monta dataset-fase4.bin a partir dos rotulos das caixinhas
  ## Daytona (rotulos-daytona-shardN.txt) + selecao por partida.
  var sel: seq[(string, int, string, int8)] = @[]
  for line in lines(path3("posicoes-fase4-sel.txt")):
    let p = line.split('\t')
    sel.add (p[0], parseInt(p[1]), p[2], int8(parseInt(p[3])))
  var labels = newSeq[int](sel.len)
  var have = newSeq[bool](sel.len)
  for w in 0 ..< 4:
    var shardIdx: seq[int] = @[]
    for line in lines(path3(&"posicoes-fase4-shard{w}.txt")):
      shardIdx.add parseInt(line.split('\t')[1])
    for line in lines(path3(&"rotulos-daytona-shard{w}.txt")):
      let p = line.split('\t')
      let localIdx = parseInt(p[0])
      labels[shardIdx[localIdx]] = parseInt(p[1])
      have[shardIdx[localIdx]] = true
  for i in 0 ..< sel.len:
    if not have[i]:
      echo &"FALHA montar: posicao {i} sem rotulo Daytona"
      return 1
  var gameSplit = initTable[int, int8]()
  var trainCount, testCount = 0
  var trainGamesSet = initTable[int, bool]()
  var testGamesSet = initTable[int, bool]()
  for (_, gid, _, sp) in sel:
    if gid in gameSplit and gameSplit[gid] != sp:
      echo &"FALHA vazamento montar: partida {gid}"
      return 1
    gameSplit[gid] = sp
    if sp == 0:
      inc trainCount
      trainGamesSet[gid] = true
    else:
      inc testCount
      testGamesSet[gid] = true
  echo "conferencia de vazamento por partida fase4: OK (100%)"
  var sourceCount = initTable[string, int]()
  var f = open(path3("dataset-fase4.bin"), fmWrite)
  var magic = "XDT3"
  discard f.writeBuffer(addr magic[0], 4)
  var hdr = [int32(-1), int32(trainCount), int32(testCount)]
  discard f.writeBuffer(addr hdr[0], 12)
  var meanAbs = 0.0
  for i, (fen, gid, source, sp) in sel:
    sourceCount[source] = sourceCount.getOrDefault(source) + 1
    let feats = featuresOf(parseFen(fen))
    var g32 = int32(gid)
    var spv = sp
    var lab = int16(labels[i])
    var nf = uint8(feats.len)
    discard f.writeBuffer(addr g32, 4)
    discard f.writeBuffer(addr spv, 1)
    discard f.writeBuffer(addr lab, 2)
    discard f.writeBuffer(addr nf, 1)
    discard f.writeBuffer(addr feats[0], feats.len * 2)
    meanAbs += abs(labels[i].float)
  f.close()
  meanAbs /= sel.len.float
  var srcLines = ""
  for k, v in sourceCount:
    srcLines &= &"  {k}: {v} posicoes\n"
  let manifesto = &"""dataset fase 4 (jogos reais do Lichess + sparring local)
professor: NNUE pura do Stockfish 16 (eval, sem busca; xeque fora)
rotulagem em massa: 4 caixinhas Daytona em paralelo, Stockfish
  embutido no binario nosso, prazo de auto-apagar em todas
semente: {Seed3}
treino: {trainCount} posicoes de {trainGamesSet.len} partidas
teste: {testCount} posicoes de {testGamesSet.len} partidas (outras)
fontes no dataset:
{srcLines}nota media absoluta do professor: {meanAbs:.0f} cp (corte +-1500)
origem: bot kbelludoo 3970 partidas publicas terminadas via API,
  amostra publica maia1 6000 partidas, banco publico mensal
  2026-11 amostra parcial de 96 MB com filtro rating medio >= 1500
  e ritmo >= 180s, sparring local ternaria x ternaria 40 partidas
extracao: a partir do meio-lance 12 (sparring: 6), a cada 2, teto
  40 posicoes/partida, fora de xeque, deduplicado por id da partida
formato dataset-fase4.bin: magic XDT3, professor(-1=NNUE)/treino/teste
  int32, depois por posicao: partida int32, split int8 (0/1),
  rotulo int16 cp brancas, nfeat uint8, feats int16[n]
"""
  writeFile(path3("dataset-fase4.manifesto.txt"), manifesto)
  echo manifesto
  0

proc runTreinar4(epochs: int): int =
  if not runPerftChecks():
    echo "FALHA: perft nao bateu"
    return 1
  let d = loadDataset3("dataset-fase4.bin")
  let d3 = loadDataset3("dataset-fase3-nnue.bin")
  echo &"dataset fase4: {d.feats.len} posicoes; fase3: {d3.feats.len}"
  var nFit, nVal, nTest = 0
  for i in 0 ..< d.feats.len:
    if d.isTrainFit(i): inc nFit
    elif d.isVal(i): inc nVal
    elif d.split[i] == 1: inc nTest
  echo &"ajuste {nFit}, validacao {nVal}, teste {nTest}"
  let cfg = Cfg3(epochs: epochs, batch: 128, lrA: 0.003'f32,
                 lrScale: 0.002'f32, voteK: 4.5'f32, voteThr: 35,
                 s1Init: 0.08'f32, s2Init: 0.20'f32, huber: 0.4'f32,
                 seed: Seed3)
  echo &"config C4: epocas={epochs} lote=128 lrA=0.003 cosseno ate " &
       "1% (freio forte no fim), checkpoint pelo melhor val"
  var lines: seq[string] = @[]
  lines.add "== fase 4: ternaria com jogos reais do Lichess + sparring =="
  type R4 = tuple[name: string, net: Net, mae4, sign4, mae3, sign3: float,
                  bytes: int, perSec, secs: float, bestEpoch: int,
                  valMae: float]
  var results: seq[R4] = @[]
  proc finish4(name: string, trained: tuple[net: Net, secs: float,
               bestEpoch: int, valMae: float]) =
    let path = path3("pesos_" & name & ".bin")
    writeWeights3(path, trained.net)
    let tm4 = metrics3(d, trained.net, 2)
    let tm3 = metrics3(d3, trained.net, 2)
    let bytes = int(getFileSize(path))
    let perSec = bench3(d, trained.net)
    echo &"{name}: teste fase4 MAE {tm4.mae:.1f} cp sinal " &
         &"{tm4.signAcc:.1f}%; teste fase3 MAE {tm3.mae:.1f} cp sinal " &
         &"{tm3.signAcc:.1f}%; {bytes} bytes; {perSec:.0f} aval/s; " &
         &"treino {trained.secs:.0f}s; melhor epoca " &
         &"{trained.bestEpoch} (val {trained.valMae:.1f} cp)"
    results.add (name, trained.net, tm4.mae, tm4.signAcc, tm3.mae,
                 tm3.signAcc, bytes, perSec, trained.secs,
                 trained.bestEpoch, trained.valMae)
  echo "== C4 ternaria 128 BitLinear/QAT, freio forte =="
  finish4("C4", trainBitLinear3(d, 128, cfg, "C4"))
  echo "== C4v ternaria 128 por votos int8 (comparacao declarada) =="
  finish4("C4v", trainVotes3(d, 128, cfg, "C4v"))
  # regua cruzada: C3 e C2 da fase 3 no teste da fase 4
  for old in ["C3", "C2"]:
    let p = path3("pesos_" & old & ".bin")
    if fileExists(p):
      let net = loadNet(p)
      let tm4 = metrics3(d, net, 2)
      let tm3 = metrics3(d3, net, 2)
      echo &"{old} (fase3) no teste fase4: MAE {tm4.mae:.1f} cp sinal " &
           &"{tm4.signAcc:.1f}%; no teste fase3: MAE {tm3.mae:.1f} cp"
      lines.add &"{old} fase3: teste fase4 MAE {tm4.mae:.1f} cp, " &
                &"sinal {tm4.signAcc:.1f}%; teste fase3 MAE {tm3.mae:.1f} cp"
  lines.add ""
  lines.add "| variante | MAE teste fase4 | sinal fase4 | MAE teste fase3 | sinal fase3 | bytes | aval/s | treino s | melhor epoca |"
  lines.add "|---|---|---|---|---|---|---|---|---|"
  for r in results:
    lines.add &"| {r.name} | {r.mae4:.1f} | {r.sign4:.1f}% | {r.mae3:.1f} | {r.sign3:.1f}% | {r.bytes} | {r.perSec:.0f} | {r.secs:.0f} | {r.bestEpoch} ({r.valMae:.1f} cp) |"
  let c4 = results[0]
  lines.add ""
  lines.add &"criterio previo: C4 bater 159.4 cp (C3) no teste da " &
    &"fase3: C4={c4.mae3:.1f} -> " &
    (if c4.mae3 < 159.4: "PASSA" else: "NAO PASSA")
  writeFile(path3("resultado-treino-fase4.txt"), lines.join("\n") & "\n")
  echo lines.join("\n")
  0

proc runPartidas4(nodes: int): int =
  if not runPerftChecks():
    echo "FALHA: perft nao bateu"
    return 1
  if not validateOpenings():
    echo "FALHA: abertura invalida"
    return 1
  recordFile = open(path3("partidas-fase4.txt"), fmWrite)
  defer: recordFile.close()
  recordFile.writeLine("# fase 4: " & $nodes &
    " nos/lance para todos, teto 200 meios-lances")
  var outLines: seq[string] = @[]
  var failures: seq[string] = @[]
  for name in ["C4", "C4v"]:
    if not fileExists(path3("pesos_" & name & ".bin")): continue
    let m = playMatch(fase4Spec(name), sfSpec(1320), nodes, Openings.len)
    printMatchSummary(m)
    outLines.add &"| {m.first} x {m.second} | {m.w}V {m.d}E {m.l}D | " &
      &"{m.points:.1f}/{m.games} ({m.pct:.1f}%) | Elo " &
      &"{fmtElo(eloReport(m).elo)} (intervalo aprox. " &
      &"{fmtElo(eloReport(m).lo)} a {fmtElo(eloReport(m).hi)}) |"
    failures.add m.failures
    if failures.len > 0: break
  # escada de oponentes: melhor variante sobe para 1600 e 2000
  # enquanto pontuar pelo menos 40%; sem promessa de alcancar o maximo
  if failures.len == 0:
    var bestName = "C4v"
    # C4v foi a melhor no teste; escada com ela para regua limpa
    for elo in [1600, 2000]:
      let m = playMatch(fase4Spec(bestName), sfSpec(elo), nodes,
                        Openings.len)
      printMatchSummary(m)
      outLines.add &"| {m.first} x {m.second} (escada) | {m.w}V {m.d}E {m.l}D | " &
        &"{m.points:.1f}/{m.games} ({m.pct:.1f}%) | Elo " &
        &"{fmtElo(eloReport(m).elo)} (intervalo aprox. " &
        &"{fmtElo(eloReport(m).lo)} a {fmtElo(eloReport(m).hi)}) |"
      failures.add m.failures
      if failures.len > 0 or m.pct < 40.0:
        echo &"escada para em {elo}: {m.pct:.1f}% (regra: sobe com >=40%)"
        break
  # sparring pos-treino: C4 contra C2 (ternaria x ternaria)
  if failures.len == 0 and fileExists(path3("pesos_C4v.bin")):
    let m = playMatch(fase4Spec("C4v"), fase4Spec("C2"), nodes,
                      Openings.len)
    printMatchSummary(m)
    outLines.add &"| {m.first} x {m.second} (sparring) | {m.w}V {m.d}E {m.l}D | " &
      &"{m.points:.1f}/{m.games} ({m.pct:.1f}%) |"
    failures.add m.failures
  writeFile(path3("resultado-partidas-fase4.txt"),
            outLines.join("\n") & "\n")
  echo outLines.join("\n")
  if failures.len > 0:
    echo "FALHAS: " & failures.join("; ")
    return 1
  echo "lances ilegais: 0; travamentos: 0"
  0

proc runTreinarUm(variant: string, epochs, seedOffset: int): int =
  ## Treino de uma variante na caixinha Daytona: dataset enviado
  ## como dataset-fase3-nnue.bin, resultado e pesos baixados depois.
  let d = loadDataset3("dataset-fase3-nnue.bin")
  let cfg = Cfg3(epochs: epochs, batch: 128, lrA: 0.003'f32,
                 lrScale: 0.002'f32, voteK: 4.5'f32, voteThr: 35,
                 s1Init: 0.08'f32, s2Init: 0.20'f32, huber: 0.4'f32,
                 seed: Seed3 + uint64(seedOffset))
  echo &"treinar-um {variant}: {d.feats.len} posicoes, {epochs} epocas"
  let trained = if variant == "C4v": trainVotes3(d, 128, cfg, variant)
                else: trainBitLinear3(d, 128, cfg, variant)
  writeWeights3(getAppDir() / "pesos-daytona.bin", trained.net)
  let tm = metrics3(d, trained.net, 2)
  let perSec = bench3(d, trained.net)
  let line = &"{variant} seed+{seedOffset}: teste fase4 MAE {tm.mae:.1f} cp, " &
    &"sinal {tm.signAcc:.1f}% (n={tm.signN}), {perSec:.0f} aval/s, " &
    &"treino {trained.secs:.0f}s, melhor epoca {trained.bestEpoch} " &
    &"(val {trained.valMae:.1f} cp)"
  echo line
  writeFile(getAppDir() / "resultado-daytona.txt", line & "\n")
  0

proc runAvaliar(weightsName: string): int =
  let net = loadNet(path3(weightsName))
  let d4 = loadDataset3("dataset-fase4.bin")
  let d3 = loadDataset3("dataset-fase3-nnue.bin")
  let tm4 = metrics3(d4, net, 2)
  let tm3 = metrics3(d3, net, 2)
  echo &"{weightsName}: teste fase4 MAE {tm4.mae:.1f} cp sinal " &
       &"{tm4.signAcc:.1f}%; teste fase3 MAE {tm3.mae:.1f} cp sinal " &
       &"{tm3.signAcc:.1f}%"
  0

# ------------------------------------------------------------- fase 5
## Grande no Daytona, pequena destilada para a Oracle. Mesma receita
## por votos da C4v (25 epocas, lote 128, lr cosseno, checkpoint pelo
## melhor val), so muda H. Destilacao: a pequena 128 nasce ternaria
## imitando mistura declarada da nota da grande com o rotulo NNUE
## nas posicoes de ajuste; validacao e teste seguem com rotulo NNUE
## original, intocados. Nada de converter peso.
proc cfg5(epochs, seedOffset: int): Cfg3 =
  Cfg3(epochs: epochs, batch: 128, lrA: 0.003'f32,
       lrScale: 0.002'f32, voteK: 4.5'f32, voteThr: 35,
       s1Init: 0.08'f32, s2Init: 0.20'f32, huber: 0.4'f32,
       seed: Seed3 + uint64(seedOffset))

proc report5(tag: string, d: Data3,
             trained: tuple[net: Net, secs: float, bestEpoch: int,
                            valMae: float]): string =
  writeWeights3(getAppDir() / "pesos-daytona.bin", trained.net)
  let tm = metrics3(d, trained.net, 2)
  let perSec = bench3(d, trained.net)
  let bytes = int(getFileSize(getAppDir() / "pesos-daytona.bin"))
  result = &"{tag}: H={trained.net.H} teste fase4 MAE {tm.mae:.1f} cp " &
    &"sinal {tm.signAcc:.1f}% (n={tm.signN}), {bytes} bytes, " &
    &"{perSec:.0f} aval/s, treino {trained.secs:.0f}s, melhor epoca " &
    &"{trained.bestEpoch} (val {trained.valMae:.1f} cp)"
  echo result
  writeFile(getAppDir() / "resultado-daytona.txt", result & "\n")

proc loadFase4(): Data3 =
  # no Daytona o conector sobe o dataset com o nome da fase 3
  if fileExists(path3("dataset-fase4.bin")):
    loadDataset3("dataset-fase4.bin")
  else:
    loadDataset3("dataset-fase3-nnue.bin")

proc runTreinarH(h, epochs, seedOffset: int): int =
  let d = loadFase4()
  echo &"treinar-h H={h}: {d.feats.len} posicoes, {epochs} epocas"
  discard report5(&"G{h} seed+{seedOffset}", d,
                  trainVotes3(d, h, cfg5(epochs, seedOffset), &"G{h}"))
  0

when defined(embedTeacher):
  const TeacherEmbedded = staticRead("pesos-professora.bin")

proc runDestilar(teacherFile: string, alpha: float32, epochs,
                 seedOffset: int): int =
  var d = loadFase4()
  when defined(embedTeacher):
    if teacherFile == "emb":
      writeFile(path3("pesos-professora.bin"), TeacherEmbedded)
  let teacher = loadNet(path3(
    if teacherFile == "emb": "pesos-professora.bin" else: teacherFile))
  echo &"destilar: professora {teacherFile} H={teacher.H}, " &
       &"alpha={alpha} (alpha*grande + (1-alpha)*NNUE no ajuste)"
  var nMix = 0
  for i in 0 ..< d.feats.len:
    if d.isTrainFit(i):
      let t = evalFeats(teacher, d.feats[i])
      d.y[i] = alpha * t + (1.0'f32 - alpha) * d.y[i]
      inc nMix
  echo &"posicoes de ajuste com rotulo misturado: {nMix}"
  discard report5(&"P128d alpha={alpha} seed+{seedOffset}", d,
                  trainVotes3(d, 128, cfg5(epochs, seedOffset), "P128d"))
  0

proc runPartidas5(nodes, elo: int, names: seq[string]): int =
  if not runPerftChecks():
    echo "FALHA: perft nao bateu"
    return 1
  if not validateOpenings():
    echo "FALHA: abertura invalida"
    return 1
  recordFile = open(path3("partidas-fase5.txt"), fmWrite)
  defer: recordFile.close()
  recordFile.writeLine(&"# fase 5: {nodes} nos/lance para todos, " &
    &"teto 200 meios-lances, oponente Stockfish {elo}")
  var failures: seq[string] = @[]
  for name in names:
    let m = playMatch(fase4Spec(name), sfSpec(elo), nodes, Openings.len)
    printMatchSummary(m)
    failures.add m.failures
    if failures.len > 0: break
  if failures.len > 0:
    echo "FALHAS: " & failures.join("; ")
    return 1
  echo "lances ilegais: 0; travamentos: 0"
  0

when defined(embedStockfish):
  const StockfishEmbedded = staticRead("/usr/games/stockfish")
  const WeightsEmbedded = staticRead("pesos-emb.bin")

proc runPartidasDaytona(name: string): int =
  ## Partidas contra Stockfish dentro da caixinha: Stockfish e
  ## pesos embutidos no binario; resumo em resultado-daytona.txt.
  when defined(embedStockfish):
    let sfPath = getAppDir() / "stockfish-emb"
    writeFile(sfPath, StockfishEmbedded)
    setFilePermissions(sfPath, {fpUserExec, fpUserRead, fpUserWrite})
    putEnv("STOCKFISH_PATH", sfPath)
    writeFile(path3("pesos_" & name & ".bin"), WeightsEmbedded)
  let code = runPartidas5(5000, 1600, @[name])
  copyFile(path3("partidas-fase5.txt"),
           getAppDir() / "resultado-daytona.txt")
  writeFile(getAppDir() / "pesos-daytona.bin", "partidas")
  code

proc runRotularDaytona(depth: int): int =
  ## Roda dentro da caixinha do Daytona: Stockfish embutido no
  ## binario (a caixinha nao tem Stockfish), posicoes no arquivo
  ## enviado como dataset, rotulos em resultado-daytona.txt.
  when defined(embedStockfish):
    let sfPath = getAppDir() / "stockfish-emb"
    writeFile(sfPath, StockfishEmbedded)
    setFilePermissions(sfPath, {fpUserExec, fpUserRead, fpUserWrite})
    putEnv("STOCKFISH_PATH", sfPath)
  let inPath = getAppDir() / "dataset-fase3-nnue.bin"
  var sf = startTeacher()
  defer: sf.closeEngine()
  var outF = open(getAppDir() / "resultado-daytona.txt", fmWrite)
  var idx = 0
  let t0 = epochTime()
  for line in lines(inPath):
    if line.len == 0: continue
    let fen = line.split('\t')[0]
    let s = if depth > 0: labelFen(sf, fen, depth)
            else: labelFenNnue(sf, fen)
    outF.writeLine($idx & "\t" & $s)
    inc idx
    if idx mod 10000 == 0:
      outF.flushFile()
      echo &"rotular-daytona: {idx} posicoes, " &
           &"{idx.float / (epochTime() - t0):.0f} pos/s"
  outF.close()
  writeFile(getAppDir() / "pesos-daytona.bin", "rotulagem")
  echo &"rotular-daytona fim: {idx} posicoes em " &
       &"{epochTime() - t0:.0f}s profundidade {depth}"
  0

proc runProfundo(n: int, depth: int): int =
  ## Amostra de qualidade: rotula n posicoes do teste da fase 4 com
  ## busca profunda e compara com a nota NNUE pura guardada.
  let d = loadDataset3("dataset-fase4.bin")
  var testIdx: seq[int] = @[]
  for i in 0 ..< d.feats.len:
    if d.split[i] == 1: testIdx.add i
  # precisa dos FENs do teste: le o arquivo selecionado na ordem
  var fens: seq[string] = @[]
  var nnueLabels: seq[int] = @[]
  for line in lines(path3("posicoes-fase4-sel.txt")):
    let p = line.split('\t')
    if p[3] == "1": fens.add p[0]
  for i in testIdx: nnueLabels.add int(d.y[i])
  let take = min(n, fens.len)
  echo &"profundo: {take} posicoes do teste, profundidade {depth}"
  var sf = startTeacher()
  defer: sf.closeEngine()
  var outF = open(path3("rotulos-profundos-fase4.txt"), fmWrite)
  var errSum = 0.0
  let t0 = epochTime()
  for i in 0 ..< take:
    let s = labelFen(sf, fens[i], depth)
    outF.writeLine($i & "\t" & $s & "\t" & $nnueLabels[i])
    errSum += abs(float(s - nnueLabels[i]))
    if (i + 1) mod 1000 == 0:
      outF.flushFile()
      echo &"  profundo {i + 1}/{take}, " &
           &"{(i + 1).float / (epochTime() - t0):.1f} pos/s"
  outF.close()
  echo &"profundo fim: diferenca media NNUE pura x busca prof {depth} " &
       &"= {errSum / take.float:.1f} cp em {take} posicoes, " &
       &"{epochTime() - t0:.0f}s"
  writeFile(path3("resultado-profundo-fase4.txt"),
    &"amostra profunda: {take} posicoes do teste fase4, Stockfish " &
    &"busca profundidade {depth}\ndiferenca media contra NNUE pura: " &
    &"{errSum / take.float:.1f} cp\ntempo: {epochTime() - t0:.0f}s\n")
  0

# ------------------------------------------------- conjunto de redes
## Duas redes ternarias juntas (media das notas) contra uma so.
## Criterio previo: conjunto so vale se erro cair >= 2 cp OU
## placar contra Stockfish 1600 (5000 nos/lance, 40 partidas)
## subir >= 5 pontos sobre a G2048 sozinha, declarando custo.
proc metricsEns(d: Data3, nets: seq[Net]): Metrics3 =
  var errSum = 0.0
  var ok, sn = 0
  for i in 0 ..< d.feats.len:
    if d.split[i] != 1: continue
    var pred = 0.0'f32
    for net in nets: pred += evalFeats(net, d.feats[i])
    pred /= float32(nets.len)
    errSum += abs(float64(pred - d.y[i]))
    inc result.n
    if abs(d.y[i]) >= 20.0'f32:
      inc sn
      if (pred > 0) == (d.y[i] > 0): inc ok
  result.mae = errSum / float64(max(result.n, 1))
  result.signAcc = if sn > 0: 100.0 * ok.float / sn.float else: 0.0
  result.signN = sn

proc benchEns(d: Data3, nets: seq[Net]): float =
  var testIdx: seq[int] = @[]
  for i in 0 ..< d.feats.len:
    if d.split[i] == 1: testIdx.add i
  var sum = 0.0'f64
  let passes = 3
  let t0 = epochTime()
  for _ in 0 ..< passes:
    for i in testIdx:
      for net in nets:
        sum += float64(evalFeats(net, d.feats[i]))
  let secs = epochTime() - t0
  if sum == 123456789.0: echo "checksum improvavel"
  float(passes * testIdx.len) / secs

proc seedFiles(h, n: int): seq[string] =
  for s in 0 ..< n:
    result.add &"pesos_G{h}-seed{s}.bin"

proc combosConjunto(): seq[(string, seq[string])] =
  @[("G512-seed0 sozinha", @["pesos_G512-seed0.bin"]),
    ("G512-seed1 sozinha", @["pesos_G512-seed1.bin"]),
    ("2xG512", seedFiles(512, 2)),
    ("4xG512", seedFiles(512, 4)),
    ("8xG512", seedFiles(512, 8)),
    ("G1024-seed1 sozinha", @["pesos_G1024-seed1.bin"]),
    ("2xG1024", seedFiles(1024, 2)),
    ("4xG1024", seedFiles(1024, 4)),
    ("G2048-seed0 sozinha", @["pesos_G2048-seed0.bin"]),
    ("G2048-seed1 sozinha", @["pesos_G2048-seed1.bin"]),
    ("2xG2048", seedFiles(2048, 2)),
    ("4xG2048", seedFiles(2048, 4)),
    ("8xG2048", seedFiles(2048, 8)),
    ("G512+G2048", @["pesos_G512-seed0.bin",
                      "pesos_G2048-seed0.bin"]),
    ("G512+G1024+G2048", @["pesos_G512-seed0.bin",
                            "pesos_G1024-seed1.bin",
                            "pesos_G2048-seed0.bin"]),
    ("2xG512+2xG2048", seedFiles(512, 2) & seedFiles(2048, 2)),
    ("4xG512+4xG2048", seedFiles(512, 4) & seedFiles(2048, 4)),
    ("G4096 sozinha (mesmo total de neuronios que 2xG2048/" &
     "4xG1024/8xG512)", @["pesos_G4096.bin"]),
    ("G2048", @["pesos_G2048-seed0.bin"]),
    ("G512", @["pesos_G512-seed0.bin"])]

proc runConjunto(): int =
  ## Erro/sinal de cada conjunto no teste fase 4 intocado.
  ## Notas de cada rede calculadas uma vez e reaproveitadas.
  let d = loadFase4()
  var testIdx: seq[int] = @[]
  for i in 0 ..< d.feats.len:
    if d.split[i] == 1: testIdx.add i
  var preds = initTable[string, seq[float32]]()
  var benchSec = initTable[string, float]()
  for (_, files) in combosConjunto():
    for f in files:
      if f in preds: continue
      let net = loadNet(path3(f))
      var ps = newSeq[float32](testIdx.len)
      let t0 = epochTime()
      for j, i in testIdx:
        ps[j] = evalFeats(net, d.feats[i])
      benchSec[f] = epochTime() - t0
      preds[f] = ps
  var lines: seq[string] = @[]
  for (tag, files) in combosConjunto():
    var errSum = 0.0
    var ok, sn = 0
    var bytes = 0
    var secs = 0.0
    for f in files:
      bytes += int(getFileSize(path3(f)))
      secs += benchSec[f]
    for j, i in testIdx:
      var pred = 0.0'f32
      for f in files: pred += preds[f][j]
      pred /= float32(files.len)
      errSum += abs(float64(pred - d.y[i]))
      if abs(d.y[i]) >= 20.0'f32:
        inc sn
        if (pred > 0) == (d.y[i] > 0): inc ok
    let mae = errSum / float64(testIdx.len)
    let signAcc = 100.0 * ok.float / sn.float
    let perSec = float(testIdx.len) / secs
    let line = &"{tag}: MAE {mae:.2f} cp, sinal {signAcc:.1f}% " &
      &"(n={sn}), {bytes} bytes, {perSec:.0f} aval/s"
    echo line
    lines.add line
  writeFile(getAppDir() / "resultado-daytona.txt",
            lines.join("\n") & "\n")
  0

proc conjuntoSpec(name: string, files: seq[string],
                  coordFile = ""): EngSpec =
  var paths: seq[string] = @[]
  for f in files: paths.add path3(f)
  var args = @["engine", "--juiza=" & name,
               "--pesos=" & paths.join(",")]
  if coordFile.len > 0:
    args.add "--coordenadora=" & path3(coordFile)
  EngSpec(name: "nossa-" & name,
          cmd: absolutePath(getAppFilename()),
          args: args)

when defined(embedConjunto):
  const SfEmbedded = staticRead("/usr/games/stockfish")
  const W512s0 = staticRead("pesos_G512-seed0.bin")
  const W512s1 = staticRead("pesos_G512-seed1.bin")
  const W512s2 = staticRead("pesos_G512-seed2.bin")
  const W512s3 = staticRead("pesos_G512-seed3.bin")
  const W512s4 = staticRead("pesos_G512-seed4.bin")
  const W512s5 = staticRead("pesos_G512-seed5.bin")
  const W512s6 = staticRead("pesos_G512-seed6.bin")
  const W512s7 = staticRead("pesos_G512-seed7.bin")
  const W1024s0 = staticRead("pesos_G1024-seed0.bin")
  const W1024s1 = staticRead("pesos_G1024-seed1.bin")
  const W1024s2 = staticRead("pesos_G1024-seed2.bin")
  const W1024s3 = staticRead("pesos_G1024-seed3.bin")
  const W2048s0 = staticRead("pesos_G2048-seed0.bin")
  const W2048s1 = staticRead("pesos_G2048-seed1.bin")
  const W2048s2 = staticRead("pesos_G2048-seed2.bin")
  const W2048s3 = staticRead("pesos_G2048-seed3.bin")
  const W2048s4 = staticRead("pesos_G2048-seed4.bin")
  const W2048s5 = staticRead("pesos_G2048-seed5.bin")
  const W2048s6 = staticRead("pesos_G2048-seed6.bin")
  const W2048s7 = staticRead("pesos_G2048-seed7.bin")
  const W4096 = staticRead("pesos_G4096.bin")
  const C4x512 = staticRead("coordenadora-4xG512.bin")
  const C8x512 = staticRead("coordenadora-8xG512.bin")
  const C4x2048 = staticRead("coordenadora-4xG2048.bin")
  const Cmix22 = staticRead("coordenadora-2xG512+2xG2048.bin")

proc prepararEmbed() =
  when defined(embedConjunto):
    let sfPath = getAppDir() / "stockfish-emb"
    if not fileExists(sfPath):
      writeFile(sfPath, SfEmbedded)
      setFilePermissions(sfPath, {fpUserExec, fpUserRead,
                                   fpUserWrite})
    putEnv("STOCKFISH_PATH", sfPath)
    let ws = [("pesos_G512-seed0.bin", W512s0),
              ("pesos_G512-seed1.bin", W512s1),
              ("pesos_G512-seed2.bin", W512s2),
              ("pesos_G512-seed3.bin", W512s3),
              ("pesos_G512-seed4.bin", W512s4),
              ("pesos_G512-seed5.bin", W512s5),
              ("pesos_G512-seed6.bin", W512s6),
              ("pesos_G512-seed7.bin", W512s7),
              ("pesos_G1024-seed0.bin", W1024s0),
              ("pesos_G1024-seed1.bin", W1024s1),
              ("pesos_G1024-seed2.bin", W1024s2),
              ("pesos_G1024-seed3.bin", W1024s3),
              ("pesos_G2048-seed0.bin", W2048s0),
              ("pesos_G2048-seed1.bin", W2048s1),
              ("pesos_G2048-seed2.bin", W2048s2),
              ("pesos_G2048-seed3.bin", W2048s3),
              ("pesos_G2048-seed4.bin", W2048s4),
              ("pesos_G2048-seed5.bin", W2048s5),
              ("pesos_G2048-seed6.bin", W2048s6),
              ("pesos_G2048-seed7.bin", W2048s7),
              ("pesos_G4096.bin", W4096),
              ("coordenadora-4xG512.bin", C4x512),
              ("coordenadora-8xG512.bin", C8x512),
              ("coordenadora-4xG2048.bin", C4x2048),
              ("coordenadora-2xG512+2xG2048.bin", Cmix22)]
    for (name, data) in ws:
      if not fileExists(path3(name)):
        writeFile(path3(name), data)

proc runPartidasConjunto(elo: int, tags: seq[string]): int =
  ## tags: nomes de combosConjunto a jogar, 40 partidas cada
  ## contra Stockfish <elo>, 5000 nos/lance para todos.
  prepararEmbed()
  if not runPerftChecks():
    echo "FALHA: perft nao bateu"
    return 1
  if not validateOpenings():
    echo "FALHA: abertura invalida"
    return 1
  recordFile = open(path3("partidas-conjunto.txt"), fmWrite)
  defer: recordFile.close()
  recordFile.writeLine("# conjunto: 5000 nos/lance para todos, " &
    "teto 200 meios-lances, oponente Stockfish " & $elo)
  var summary: seq[string] = @[]
  var failures: seq[string] = @[]
  for tag in tags:
    var base = tag
    var coordFile = ""
    if tag.endsWith("+coord"):
      base = tag[0 ..< tag.len - 6]
      coordFile = "coordenadora-" & base & ".bin"
    var files: seq[string] = @[]
    for (t, fs) in combosConjunto():
      if t == base: files = fs
    if files.len == 0:
      echo "combo desconhecido: " & tag
      return 1
    let m = playMatch(conjuntoSpec(tag, files, coordFile),
                      sfSpec(elo), 5000, Openings.len)
    printMatchSummary(m)
    let (e, lo, hi) = eloReport(m)
    summary.add &"| nossa-{tag} x Stockfish{elo} | {m.w}V {m.d}E " &
      &"{m.l}D | {m.points:.1f}/{m.games} ({m.pct:.1f}%) | " &
      &"Elo {fmtElo(e)} (intervalo aprox. {fmtElo(lo)} a " &
      &"{fmtElo(hi)}) |"
    failures.add m.failures
    if failures.len > 0: break
  if failures.len > 0:
    summary.add "FALHAS: " & failures.join("; ")
  else:
    summary.add "lances ilegais: 0; travamentos: 0"
  writeFile(getAppDir() / "resultado-daytona.txt",
            summary.join("\n") & "\n")
  writeFile(getAppDir() / "pesos-daytona.bin", "partidas")
  if failures.len > 0: 1 else: 0

# ---------------------------------------------------- coordenadora
## Rede ternaria pequena (768 -> 128 -> K) que olha a posicao e
## decide o peso de cada especialista via softmax. Nasce
## ternaria: forward sempre quantizado -1/0/+1 (limiar por
## coluna, escala absmean), gradiente direto (STE) no latente
## float que nasce pequeno. Especialistas congeladas; so a
## coordenadora treina, sobre notas ja calculadas. Comeca
## perto da media simples (logits ~0) e precisa ganhar dela.
proc ternarizeCol(a: openArray[float32], stride, col, n: int):
    tuple[t: seq[int8], scale: float32] =
  var meanAbs = 0.0'f32
  for i in 0 ..< n: meanAbs += abs(a[i * stride + col])
  meanAbs /= float32(n)
  let thr = 0.5'f32 * meanAbs
  result.t = newSeq[int8](n)
  var nzSum = 0.0'f32
  var nz = 0
  for i in 0 ..< n:
    let v = a[i * stride + col]
    if v > thr: result.t[i] = 1
    elif v < -thr: result.t[i] = -1
    if result.t[i] != 0:
      nzSum += abs(v); inc nz
  result.scale = if nz > 0: nzSum / float32(nz) else: meanAbs

proc runTreinarCoordenadora(tag: string, epochs: int): int =
  prepararEmbed()
  var files: seq[string] = @[]
  for (t, fs) in combosConjunto():
    if t == tag: files = fs
  if files.len < 2:
    echo "tag precisa de 2+ especialistas: " & tag
    return 1
  let K = files.len
  let H = 128
  let d = loadFase4()
  var nets: seq[Net] = @[]
  for f in files: nets.add loadNet(path3(f))
  # notas das especialistas: ajuste, validacao e teste
  var fitIdx, valIdx, testIdx: seq[int] = @[]
  for i in 0 ..< d.feats.len:
    if d.isTrainFit(i): fitIdx.add i
    elif d.isVal(i): valIdx.add i
    elif d.split[i] == 1: testIdx.add i
  proc predsFor(idxs: seq[int]): seq[seq[float32]] =
    result = newSeq[seq[float32]](K)
    for k in 0 ..< K:
      result[k] = newSeq[float32](idxs.len)
      for j, i in idxs:
        result[k][j] = evalFeats(nets[k], d.feats[i])
  echo &"coordenadora {tag}: K={K} especialistas, " &
       &"ajuste {fitIdx.len}, val {valIdx.len}, " &
       &"teste {testIdx.len}; calculando notas..."
  let fitPreds = predsFor(fitIdx)
  let valPreds = predsFor(valIdx)
  let testPreds = predsFor(testIdx)
  proc meanMae(idxs: seq[int],
               preds: seq[seq[float32]]): tuple[mae, sign: float] =
    var err = 0.0
    var ok, sn = 0
    for j, i in idxs:
      var p = 0.0'f32
      for k in 0 ..< K: p += preds[k][j]
      p /= float32(K)
      err += abs(float64(p - d.y[i]))
      if abs(d.y[i]) >= 20.0'f32:
        inc sn
        if (p > 0) == (d.y[i] > 0): inc ok
    (err / float64(idxs.len), 100.0 * ok.float / sn.float)
  let meanTest = meanMae(testIdx, testPreds)
  echo &"media simples no teste: MAE {meanTest.mae:.2f} cp, " &
       &"sinal {meanTest.sign:.1f}%"
  # latentes da coordenadora
  var rng = initRng3(Seed3 + 777)
  var a1 = newSeq[float32](Nin * H)
  var a2 = newSeq[float32](H * K)
  for i in 0 ..< a1.len: a1[i] = gauss(rng) * 0.05'f32
  for i in 0 ..< a2.len: a2[i] = gauss(rng) * 0.05'f32
  var b1 = newSeq[float32](H)
  var b2 = newSeq[float32](K)
  # Adam
  var m1 = newSeq[float32](a1.len); var v1 = newSeq[float32](a1.len)
  var m2 = newSeq[float32](a2.len); var v2 = newSeq[float32](a2.len)
  var mb1 = newSeq[float32](H); var vb1 = newSeq[float32](H)
  var mb2 = newSeq[float32](K); var vb2 = newSeq[float32](K)
  var step = 0
  proc quantize(): tuple[t1: seq[int8], s1: seq[float32],
                         t2: seq[int8], s2: seq[float32]] =
    result.t1 = newSeq[int8](Nin * H)
    result.s1 = newSeq[float32](H)
    for k in 0 ..< H:
      # coluna k de a1: elementos a1[fi*H+k]
      var col = newSeq[float32](Nin)
      for fi in 0 ..< Nin: col[fi] = a1[fi * H + k]
      let (t, sc) = ternarizeCol(col, 1, 0, Nin)
      for fi in 0 ..< Nin: result.t1[fi * H + k] = t[fi]
      result.s1[k] = sc
    result.t2 = newSeq[int8](H * K)
    result.s2 = newSeq[float32](K)
    for j in 0 ..< K:
      var col = newSeq[float32](H)
      for k in 0 ..< H: col[k] = a2[k * K + j]
      let (t, sc) = ternarizeCol(col, 1, 0, H)
      for k in 0 ..< H: result.t2[k * K + j] = t[k]
      result.s2[j] = sc
  proc forward(q: tuple[t1: seq[int8], s1: seq[float32],
                        t2: seq[int8], s2: seq[float32]],
               feats: openArray[int16]):
      tuple[h: seq[float32], w: seq[float32]] =
    var acc = newSeq[int16](H)
    for fi in feats:
      let base = int(fi) * H
      for k in 0 ..< H: acc[k] += int16(q.t1[base + k])
    result.h = newSeq[float32](H)
    for k in 0 ..< H:
      result.h[k] = fastTanh(q.s1[k] * float32(acc[k]) + b1[k])
    var logits = b2
    for k in 0 ..< H:
      for j in 0 ..< K:
        logits[j] += float32(q.t2[k * K + j]) * q.s2[j] *
                     result.h[k]
    var mx = logits[0]
    for j in 1 ..< K: mx = max(mx, logits[j])
    result.w = newSeq[float32](K)
    var tot = 0.0'f32
    for j in 0 ..< K:
      result.w[j] = exp(logits[j] - mx)
      tot += result.w[j]
    for j in 0 ..< K: result.w[j] /= tot
  proc evalCoord(idxs: seq[int],
                 preds: seq[seq[float32]]):
      tuple[mae, sign: float] =
    let q = quantize()
    var err = 0.0
    var ok, sn = 0
    for j, i in idxs:
      let (_, w) = forward(q, d.feats[i])
      var p = 0.0'f32
      for k in 0 ..< K: p += w[k] * preds[k][j]
      err += abs(float64(p - d.y[i]))
      if abs(d.y[i]) >= 20.0'f32:
        inc sn
        if (p > 0) == (d.y[i] > 0): inc ok
    (err / float64(idxs.len), 100.0 * ok.float / sn.float)
  var bestVal = 1e18
  var bestA1, bestA2, bestB1, bestB2: seq[float32]
  let batch = 128
  var order = newSeq[int](fitIdx.len)
  for i in 0 ..< order.len: order[i] = i
  for epoch in 0 ..< epochs:
    shuffle3(rng, order)
    let lr = 0.01'f32 * 0.5'f32 *
      (1.0'f32 + cos(PI.float32 * float32(epoch) /
                     float32(max(epochs, 1))))
    var bi = 0
    while bi < order.len:
      let q = quantize()
      var g1 = newSeq[float32](a1.len)
      var g2 = newSeq[float32](a2.len)
      var gb1 = newSeq[float32](H)
      var gb2 = newSeq[float32](K)
      let bend = min(bi + batch, order.len)
      for bj in bi ..< bend:
        let j = order[bj]
        let i = fitIdx[j]
        let (h, w) = forward(q, d.feats[i])
        var p = 0.0'f32
        for k in 0 ..< K: p += w[k] * fitPreds[k][j]
        let errCp = p - d.y[i]
        # Huber delta 40 cp, escala /100
        var dp = errCp / 100.0'f32
        if abs(errCp) > 40.0'f32:
          dp = (if errCp > 0: 0.4'f32 else: -0.4'f32)
        dp /= float32(bend - bi)
        var dw = newSeq[float32](K)
        var wdw = 0.0'f32
        for k in 0 ..< K:
          dw[k] = dp * fitPreds[k][j] / 100.0'f32
          wdw += w[k] * dw[k]
        var dlogit = newSeq[float32](K)
        for k in 0 ..< K:
          dlogit[k] = w[k] * (dw[k] - wdw)
          gb2[k] += dlogit[k]
        var dh = newSeq[float32](H)
        for k in 0 ..< H:
          for jj in 0 ..< K:
            let g = dlogit[jj] * h[k]
            g2[k * K + jj] += g * q.s2[jj]  # STE
            dh[k] += dlogit[jj] *
                     float32(q.t2[k * K + jj]) * q.s2[jj]
        for k in 0 ..< H:
          let dz = dh[k] * (1.0'f32 - h[k] * h[k])
          gb1[k] += dz
          let gAcc = dz * q.s1[k]
          for fi in d.feats[i]:
            g1[int(fi) * H + k] += gAcc  # STE
      inc step
      let bc1 = 1.0'f32 - pow(0.9'f32, float32(step))
      let bc2 = 1.0'f32 - pow(0.999'f32, float32(step))
      adamStep3(a1, g1, m1, v1, lr, bc1, bc2)
      adamStep3(a2, g2, m2, v2, lr, bc1, bc2)
      adamStep3(b1, gb1, mb1, vb1, lr, bc1, bc2)
      adamStep3(b2, gb2, mb2, vb2, lr, bc1, bc2)
      bi = bend
    let vm = evalCoord(valIdx, valPreds)
    echo &"epoca {epoch + 1}/{epochs}: val MAE {vm.mae:.2f} cp"
    if vm.mae < bestVal:
      bestVal = vm.mae
      bestA1 = a1; bestA2 = a2; bestB1 = b1; bestB2 = b2
  a1 = bestA1; a2 = bestA2; b1 = bestB1; b2 = bestB2
  let tm = evalCoord(testIdx, testPreds)
  # grava coordenadora ternaria empacotada
  let q = quantize()
  let outPath = getAppDir() / ("coordenadora-" & tag & ".bin")
  var f = open(outPath, fmWrite)
  var magic = "XDC1"
  discard f.writeBuffer(addr magic[0], 4)
  var h32 = int32(H); var k32 = int32(K)
  discard f.writeBuffer(addr h32, 4)
  discard f.writeBuffer(addr k32, 4)
  discard f.writeBuffer(addr q.s1[0], H * 4)
  discard f.writeBuffer(addr q.s2[0], K * 4)
  discard f.writeBuffer(addr b1[0], H * 4)
  discard f.writeBuffer(addr b2[0], K * 4)
  let p1 = packTernary3(q.t1)
  let p2 = packTernary3(q.t2)
  discard f.writeBuffer(addr p1[0], p1.len)
  discard f.writeBuffer(addr p2[0], p2.len)
  f.close()
  let bytes = int(getFileSize(outPath))
  let line = &"coordenadora {tag}: teste MAE {tm.mae:.2f} cp, " &
    &"sinal {tm.sign:.1f}% (media simples {meanTest.mae:.2f} cp, " &
    &"{meanTest.sign:.1f}%), val {bestVal:.2f} cp, " &
    &"arquivo {bytes} bytes, H={H} K={K}"
  echo line
  writeFile(getAppDir() / "resultado-daytona.txt", line & "\n")
  copyFile(outPath, getAppDir() / "pesos-daytona.bin")
  0

proc runConjuntoDaytona(): int =
  prepararEmbed()
  let code = runConjunto()
  writeFile(getAppDir() / "pesos-daytona.bin", "conjunto")
  code

when isMainModule:
  let args4 = commandLineParams()
  if args4.len == 0:
    echo "uso: fase4 baixar <user> <max> <arquivo>|extrair|sparring <nos>|rotular <workers>|treinar <epocas>|partidas <nos>|engine"
    quit(1)
  case args4[0]
  of "baixar":
    quit(runBaixar(args4[1], parseInt(args4[2]), args4[3]))
  of "baixar-banco":
    quit(runBaixarBanco(parseInt(args4[1])))
  of "extrair":
    quit(runExtrair())
  of "sparring":
    quit(runSparring(parseInt(args4[1])))
  of "sparring2":
    # sparring2 <nos> <nomeA> <nomeB>: ternaria x ternaria generico
    recordFile = open(path3("partidas-sparring2-fase4.txt"), fmWrite)
    let m2 = playMatch(fase4Spec(args4[2]), fase4Spec(args4[3]),
                       parseInt(args4[1]), Openings.len)
    recordFile.close()
    printMatchSummary(m2)
    quit(if m2.failures.len > 0: 1 else: 0)
  of "rotular":
    quit(runRotular4(parseInt(args4[1])))
  of "selecionar":
    quit(runRotular4(0))
  of "montar":
    quit(runMontar())
  of "treinar":
    quit(runTreinar4(parseInt(args4[1])))
  of "partidas":
    quit(runPartidas4(parseInt(args4[1])))
  of "rotular-daytona":
    quit(runRotularDaytona(parseInt(args4[1])))
  of "profundo":
    quit(runProfundo(parseInt(args4[1]), parseInt(args4[2])))
  of "treinar-um":
    quit(runTreinarUm(args4[1], parseInt(args4[2]), parseInt(args4[3])))
  of "treinar-fatia":
    TrainLimit4 = parseInt(args4[4])
    quit(runTreinarUm(args4[1], parseInt(args4[2]), parseInt(args4[3])))
  of "avaliar":
    quit(runAvaliar(args4[1]))
  of "treinar-h":
    quit(runTreinarH(parseInt(args4[1]), parseInt(args4[2]),
                     parseInt(args4[3])))
  of "destilar":
    quit(runDestilar(args4[1], parseFloat(args4[2]).float32,
                     parseInt(args4[3]), parseInt(args4[4])))
  of "partidas5":
    quit(runPartidas5(parseInt(args4[1]), parseInt(args4[2]),
                      args4[3 .. ^1]))
  of "partidas-daytona":
    quit(runPartidasDaytona(args4[1]))
  of "conjunto":
    quit(runConjuntoDaytona())
  of "partidas-conjunto":
    # partidas-conjunto <elo> <tag1> [tag2 ...]
    quit(runPartidasConjunto(parseInt(args4[1]), args4[2 .. ^1]))
  of "treinar-coordenadora":
    # treinar-coordenadora <tag> [epocas]
    quit(runTreinarCoordenadora(args4[1],
      if args4.len > 2: parseInt(args4[2]) else: 12))
  of "engine":
    var juiza = "C4"
    var pesos = ""
    var coordPath = ""
    for a in args4[1 .. ^1]:
      if a.startsWith("--juiza="): juiza = a[8 .. ^1]
      elif a.startsWith("--pesos="): pesos = a[8 .. ^1]
      elif a.startsWith("--coordenadora="): coordPath = a[15 .. ^1]
    if pesos.len == 0:
      pesos = path3("pesos_" & juiza & ".bin")
    runEngine(juiza, pesos, coordPath)
  else:
    echo "modo desconhecido: " & args4[0]
    quit(1)
