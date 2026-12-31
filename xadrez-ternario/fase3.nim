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

import std/[os, strutils, strformat, math, times, algorithm, tables]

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

const Seed3 = 20261230'u64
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
  var searchers = [Searcher(net: whiteNet, history: history),
                   Searcher(net: blackNet, history: history)]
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
                      cmd: "/usr/games/stockfish",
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

proc loadDataset3(): Data3 =
  # professor NNUE pura por ordem do usuario; o dataset de busca
  # profundidade 8 (dataset-fase3.bin) fica guardado para comparacao
  let data = readFile(path3("dataset-fase3-nnue.bin"))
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
    var h: array[512, float32]
    for k in 0 ..< H: h[k] = net.b1[k]
    for fi in feats:
      let base = int(fi) * H
      for k in 0 ..< H: h[k] += net.w1[base + k]
    var s = net.b2
    for k in 0 ..< H: s += net.w2[k] * fastTanh(h[k])
    s * YScale
  else:
    var acc: array[512, int16]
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
  var acc: array[512, int16]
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
  base * (0.1'f32 + 0.9'f32 * 0.5'f32 * (1.0'f32 + cos(PI.float32 * frac)))

proc trainIndices(d: Data3): seq[int] =
  for i in 0 ..< d.feats.len:
    if d.isTrainFit(i): result.add i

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
        var h: array[512, float32]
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
        var delta: array[512, float32]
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
        var acc: array[512, int16]
        for k in 0 ..< H: acc[k] = 0
        for fi in d.feats[i]:
          let base = int(fi) * H
          for k in 0 ..< H: acc[k] += int16(net.t1[base + k])
          if not touched[int(fi)]:
            touched[int(fi)] = true
            touchedList.add int(fi)
        var h: array[512, float32]
        var pred = net.b2
        for k in 0 ..< H:
          h[k] = fastTanh(net.s1[k] * float32(acc[k]) + net.b1[k])
          pred += float32(net.t2[k]) * net.s2[k] * h[k]
        let err = pred - d.y[i] / YScale
        let dOut = clamp(err, -cfg.huber, cfg.huber)
        gb2 += dOut
        errAbs += abs(err)
        var delta: array[512, float32]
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
        var acc: array[512, int16]
        for k in 0 ..< H: acc[k] = 0
        for fi in d.feats[i]:
          let base = int(fi) * H
          for k in 0 ..< H: acc[k] += int16(q.t1[base + k])
        var h: array[512, float32]
        var pred = b2
        for k in 0 ..< H:
          h[k] = fastTanh(q.s1[k] * float32(acc[k]) + b1[k])
          pred += float32(q.t2[k]) * q.s2[k] * h[k]
        let err = pred - d.y[i] / YScale
        let dOut = clamp(err, -cfg.huber, cfg.huber)
        gb2 += dOut
        var delta: array[512, float32]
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

proc runTreinar(): int =
  if not runPerftChecks():
    echo "FALHA: perft nao bateu"
    return 1
  let d = loadDataset3()
  echo &"dataset: {d.feats.len} posicoes, professor NNUE pura (eval)"
  var nFit, nVal, nTest = 0
  for i in 0 ..< d.feats.len:
    if d.isTrainFit(i): inc nFit
    elif d.isVal(i): inc nVal
    elif d.split[i] == 1: inc nTest
  echo &"ajuste {nFit}, validacao {nVal} (dentro do treino, por " &
       &"partida), teste {nTest}"
  let cfg = Cfg3(epochs: 40, batch: 128, lrA: 0.004'f32,
                 lrScale: 0.002'f32, voteK: 4.5'f32, voteThr: 35,
                 s1Init: 0.08'f32, s2Init: 0.20'f32, huber: 0.4'f32,
                 seed: Seed3)
  echo &"config: epocas={cfg.epochs} lote={cfg.batch} lrA={cfg.lrA} " &
       &"lrEscalas={cfg.lrScale} votoK={cfg.voteK} " &
       &"limiarVotos={cfg.voteThr} huber={cfg.huber} (fase 1; " &
       "epocas 40 com 5x dados, checkpoint pela validacao)"
  var lines: seq[string] = @[]
  lines.add "== fase 3: treino ternario (professor NNUE pura, eval; " &
            "float cortada por ordem do usuario) =="
  type VarResult = tuple[name: string, net: Net, mae, signAcc: float,
                         signN, bytes: int, perSec, secs: float,
                         bestEpoch: int, valMae: float]
  var results: seq[VarResult] = @[]
  proc finish(name: string, trained: tuple[net: Net, secs: float,
              bestEpoch: int, valMae: float]) =
    let path = path3("pesos_" & name & ".bin")
    writeWeights3(path, trained.net)
    let tm = metrics3(d, trained.net, 2)
    let bytes = int(getFileSize(path))
    let perSec = bench3(d, trained.net)
    echo &"{name}: teste MAE {tm.mae:.1f} cp, sinal {tm.signAcc:.1f}% " &
         &"(n={tm.signN}), arquivo {bytes} bytes, {perSec:.0f} aval/s, " &
         &"treino {trained.secs:.0f}s, melhor epoca " &
         &"{trained.bestEpoch} (val {trained.valMae:.1f} cp)"
    results.add (name, trained.net, tm.mae, tm.signAcc, tm.signN,
                 bytes, perSec, trained.secs, trained.bestEpoch,
                 trained.valMae)
  echo "== C3 ternaria 128 BitLinear/QAT absmean por neuronio + STE =="
  finish("C3", trainBitLinear3(d, 128, cfg, "C3"))
  echo "== C2 ternaria 128 por votos int8 =="
  finish("C2", trainVotes3(d, 128, cfg, "C2"))
  echo "== D2 ternaria larga 512 por votos int8 =="
  finish("D2", trainVotes3(d, 512, cfg, "D2"))
  # medicao extra: inferencia com ativacoes int8 estilo BitNet
  for r in results:
    if r.net.kind != 0:
      let tm8 = metrics3(d, r.net, 2, int8Act = true)
      let ps8 = bench3(d, r.net, int8Act = true)
      echo &"{r.name} com ativacao int8 (extra BitNet): teste MAE " &
           &"{tm8.mae:.1f} cp, sinal {tm8.signAcc:.1f}%, {ps8:.0f} aval/s"
      lines.add &"{r.name} ativacao int8: MAE {tm8.mae:.1f} cp, " &
                &"sinal {tm8.signAcc:.1f}%, {ps8:.0f} aval/s"
  lines.add ""
  lines.add "| variante | MAE teste (cp) | sinal | arquivo (bytes) | aval/s | treino (s) | melhor epoca (val) |"
  lines.add "|---|---|---|---|---|---|---|"
  for r in results:
    lines.add &"| {r.name} | {r.mae:.1f} | {r.signAcc:.1f}% (n={r.signN}) | {r.bytes} | {r.perSec:.0f} | {r.secs:.0f} | {r.bestEpoch} ({r.valMae:.1f} cp) |"
  let c3 = results[0]; let c2 = results[1]; let d2 = results[2]
  lines.add ""
  lines.add "float A2 cortada por ordem do usuario; criterio de erro " &
            "contra float nao se aplica mais"
  lines.add &"criterio previo (metodo): C3 pelo menos 10% abaixo de " &
    &"C2 ({c2.mae * 0.9:.1f} cp): C3={c3.mae:.1f} -> " &
    (if c3.mae <= c2.mae * 0.9: "PASSA (gargalo era o metodo)"
     else: "NAO PASSA")
  lines.add &"D2 larga contra C2: D2={d2.mae:.1f} cp, C2={c2.mae:.1f} cp"
  lines.add "C3 e C2 entram nas partidas contra Stockfish 1320 " &
            "(regua fase 2: C fez 62.5%)"
  writeFile(path3("resultado-treino-fase3.txt"), lines.join("\n") & "\n")
  echo lines.join("\n")
  0

# -------------------------------------------------------------- partidas
proc fase3Spec(name: string): EngSpec =
  EngSpec(name: "nossa-" & name,
          cmd: absolutePath(getAppFilename()),
          args: @["engine", "--juiza=" & name,
                  "--pesos=" & path3("pesos_" & name & ".bin")])

proc runPartidas3(nodes: int): int =
  if not runPerftChecks():
    echo "FALHA: perft nao bateu"
    return 1
  if not validateOpenings():
    echo "FALHA: abertura invalida"
    return 1
  recordFile = open(path3("partidas-fase3.txt"), fmWrite)
  defer: recordFile.close()
  recordFile.writeLine("# fase 3 xadrez ternario: " & $nodes &
    " nos/lance para todos (inclusive Stockfish), teto 200 meios-lances")
  var matches: seq[MatchResult] = @[]
  var failures: seq[string] = @[]
  for name in ["C3", "C2", "D2"]:
    let m = playMatch(fase3Spec(name), sfSpec(1320), nodes, Openings.len)
    matches.add m
    failures.add m.failures
    if failures.len > 0: break
  echo ""
  echo "== tabela partidas fase 3 (placar da nossa) =="
  echo "| confronto | V/E/D | pontos | Elo estimado |"
  echo "|---|---|---|---|"
  var outLines: seq[string] = @[]
  for m in matches:
    printMatchSummary(m)
    outLines.add &"| {m.first} x {m.second} | {m.w}V {m.d}E {m.l}D | " &
      &"{m.points:.1f}/{m.games} ({m.pct:.1f}%) | Elo " &
      &"{fmtElo(eloReport(m).elo)} (intervalo aprox. " &
      &"{fmtElo(eloReport(m).lo)} a {fmtElo(eloReport(m).hi)}) |"
  writeFile(path3("resultado-partidas-fase3.txt"),
            outLines.join("\n") & "\n")
  if failures.len > 0:
    echo "FALHAS (lance ilegal/travamento):"
    for f in failures: echo "  " & f
    return 1
  echo "lances ilegais: 0; travamentos: 0"
  0

when isMainModule:
  let args3 = commandLineParams()
  if args3.len == 0:
    echo "uso: fase3 coletar|coletar-sf|juntar|piloto|rotular|treinar|partidas|engine"
    quit(1)
  case args3[0]
  of "coletar":
    quit(runColetar(parseInt(args3[1]), parseInt(args3[2])))
  of "coletar-sf":
    quit(runColetarSf(parseInt(args3[1])))
  of "juntar":
    quit(runJuntar())
  of "piloto":
    quit(runPiloto())
  of "rotular":
    quit(runRotular(parseInt(args3[1]), parseInt(args3[2])))
  of "rotular-nnue":
    quit(runRotular(0, parseInt(args3[1]), nnue = true))
  of "treinar":
    quit(runTreinar())
  of "partidas":
    quit(runPartidas3(parseInt(args3[1])))
  of "engine":
    var juiza = "C2"
    var pesos = ""
    for a in args3[1 .. ^1]:
      if a.startsWith("--juiza="): juiza = a[8 .. ^1].toUpperAscii
      elif a.startsWith("--pesos="): pesos = a[8 .. ^1]
    if pesos.len == 0:
      pesos = path3("pesos_" & juiza & ".bin")
    runEngine(juiza, pesos)
  else:
    echo "modo desconhecido: " & args3[0]
    quit(1)
