## Experimento pequeno: avaliador de xadrez em ternario (fase 1).
##
## Pergunta: a "juiza da posicao" de uma IA de xadrez (rede avaliadora
## estilo NNUE, entrada esparsa peca-casa 12x64=768, saida 1 nota em
## centipeoes) pode ser ternaria (pesos so -1/0/+1, empacotados 5 por
## byte = 1,58 bit) sem perder muita qualidade, treinando ja ternaria
## desde o comeco em vez de converter uma rede float pronta?
##
## Quatro variantes, mesmo dado, mesmo split por partida:
##   A float32 usual 768->128->1 (referencia, Adam)
##   B = A convertida pra ternario por escala de camada, sem retreinar
##   C ternaria de nascenca 768->128->1, treino direto no ternario sem
##     sombra float: acumulador de votos int8 por peso (metodo de
##     ~/workspace/treino-ternario/experimento.nim), escalas por unidade
##     oculta e vieses float pequenos (contados no tamanho do arquivo)
##   D ternaria larga 768->512->1 (4x mais larga que A)
##
## Professora: avaliador classico material + tabelas peca-casa + par de
## bispos, nota cortada em +-1500 cp. NAO e a NNUE do Stockfish.
## Posicoes: partidas aleatorias com vies de captura a partir da posicao
## inicial. Regras simplificadas declaradas: SEM roque e SEM en passant;
## promocao sempre vira dama. Lances que deixam o proprio rei em xeque
## sao filtrados (gerador legal, conferido por perft).
## Fase 1 mede so qualidade da avaliacao; partidas/Elo sao fase 2.
##
## Reproduzir: ./rodar.sh   (compila e roda tudo, semente fixa)
## Ajuste de hiperparametros: ./experimento --val [--only=C] usa uma
## fatia de validacao separada por partida dentro do treino (54k/6k) e
## nao olha o teste. A rodada final treina nos 60k e mede no teste 10k.

import std/[math, os, strformat, strutils, times]

# ---------------------------------------------------------------- RNG
type Rng = object
  state: uint64

proc next(r: var Rng): uint64 =
  var x = r.state
  x = x xor (x shr 12)
  x = x xor (x shl 25)
  x = x xor (x shr 27)
  r.state = x
  result = x * 0x2545F4914F6CDD1D'u64

proc initRng(seed: uint64): Rng =
  result.state = seed xor 0x9E3779B97F4A7C15'u64
  for _ in 0 ..< 8: discard result.next()

proc randFloat(r: var Rng): float32 =
  float32(float64(r.next() shr 11) * (1.0 / 9007199254740992.0))

proc randInt(r: var Rng, n: int): int =
  int(r.next() mod uint64(n))

proc gauss(r: var Rng): float32 =
  let u1 = max(float64(r.randFloat()), 1e-9)
  let u2 = float64(r.randFloat())
  float32(sqrt(-2.0 * ln(u1)) * cos(2.0 * PI * u2))

proc shuffle(r: var Rng, a: var seq[int]) =
  for i in countdown(a.len - 1, 1):
    let j = r.randInt(i + 1)
    swap(a[i], a[j])

# ---------------------------------------------------------------- xadrez
# Casa: 0=a1 ... 63=h8 (file = sq mod 8, rank = sq div 8, rank 0 = fileira 1)
# Peca: +1..+6 brancas (P N B R Q K), -1..-6 pretas, 0 vazio.
type
  Board = array[64, int8]
  Move = object
    fromSq, toSq: int
    promo: bool

const
  PieceVal: array[7, int] = [0, 100, 320, 330, 500, 900, 0]
  KnightD: array[8, (int, int)] = [(1, 2), (2, 1), (2, -1), (1, -2),
                                    (-1, -2), (-2, -1), (-2, 1), (-1, 2)]
  KingD: array[8, (int, int)] = [(1, 0), (1, 1), (0, 1), (-1, 1),
                                  (-1, 0), (-1, -1), (0, -1), (1, -1)]
  BishopD: array[4, (int, int)] = [(1, 1), (1, -1), (-1, 1), (-1, -1)]
  RookD: array[4, (int, int)] = [(1, 0), (-1, 0), (0, 1), (0, -1)]

proc initialBoard(): Board =
  let back: array[8, int8] = [4, 2, 3, 5, 6, 3, 2, 4]
  for f in 0 ..< 8:
    result[f] = back[f]
    result[8 + f] = 1
    result[48 + f] = -1
    result[56 + f] = -back[f]

proc isAttacked(b: Board, sq: int, byWhite: bool): bool =
  let f = sq mod 8
  let r = sq div 8
  # peoes: quem ataca sq esta uma fileira atras (do ponto de vista dele)
  let pr = if byWhite: r - 1 else: r + 1
  if pr >= 0 and pr < 8:
    let pawn = if byWhite: 1'i8 else: -1'i8
    for df in [-1, 1]:
      let pf = f + df
      if pf >= 0 and pf < 8 and b[pr * 8 + pf] == pawn: return true
  let knight = if byWhite: 2'i8 else: -2'i8
  for (df, dr) in KnightD:
    let nf = f + df; let nr = r + dr
    if nf >= 0 and nf < 8 and nr >= 0 and nr < 8 and
       b[nr * 8 + nf] == knight: return true
  let king = if byWhite: 6'i8 else: -6'i8
  for (df, dr) in KingD:
    let nf = f + df; let nr = r + dr
    if nf >= 0 and nf < 8 and nr >= 0 and nr < 8 and
       b[nr * 8 + nf] == king: return true
  # deslizantes
  for (df, dr) in BishopD:
    var nf = f + df; var nr = r + dr
    while nf >= 0 and nf < 8 and nr >= 0 and nr < 8:
      let p = b[nr * 8 + nf]
      if p != 0:
        if (p > 0) == byWhite and (abs(p) == 3 or abs(p) == 5):
          return true
        break
      nf += df; nr += dr
  for (df, dr) in RookD:
    var nf = f + df; var nr = r + dr
    while nf >= 0 and nf < 8 and nr >= 0 and nr < 8:
      let p = b[nr * 8 + nf]
      if p != 0:
        if (p > 0) == byWhite and (abs(p) == 4 or abs(p) == 5):
          return true
        break
      nf += df; nr += dr
  false

proc genPseudo(b: Board, white: bool, moves: var seq[Move]) =
  moves.setLen(0)
  for sq in 0 ..< 64:
    let p = b[sq]
    if p == 0 or (p > 0) != white: continue
    let f = sq mod 8; let r = sq div 8
    let t = abs(p)
    template tryAdd(nf, nr: int) =
      if nf >= 0 and nf < 8 and nr >= 0 and nr < 8:
        let q = b[nr * 8 + nf]
        if q == 0 or ((q > 0) != white and abs(q) != 6):
          moves.add Move(fromSq: sq, toSq: nr * 8 + nf, promo: false)
    case t
    of 1: # peao (sem en passant; promocao sempre dama)
      let dir = if white: 1 else: -1
      let startRank = if white: 1 else: 6
      let promoRank = if white: 7 else: 0
      let r1 = r + dir
      if r1 >= 0 and r1 < 8 and b[r1 * 8 + f] == 0:
        moves.add Move(fromSq: sq, toSq: r1 * 8 + f, promo: r1 == promoRank)
        let r2 = r + 2 * dir
        if r == startRank and b[r2 * 8 + f] == 0:
          moves.add Move(fromSq: sq, toSq: r2 * 8 + f, promo: false)
      for df in [-1, 1]:
        let nf = f + df
        if nf >= 0 and nf < 8 and r1 >= 0 and r1 < 8:
          let q = b[r1 * 8 + nf]
          if q != 0 and (q > 0) != white and abs(q) != 6:
            moves.add Move(fromSq: sq, toSq: r1 * 8 + nf,
                           promo: r1 == promoRank)
    of 2:
      for (df, dr) in KnightD: tryAdd(f + df, r + dr)
    of 6: # rei (sem roque)
      for (df, dr) in KingD: tryAdd(f + df, r + dr)
    of 3, 4, 5:
      let dirs = if t == 3: @BishopD elif t == 4: @RookD
                 else: @BishopD & @RookD
      for (df, dr) in dirs:
        var nf = f + df; var nr = r + dr
        while nf >= 0 and nf < 8 and nr >= 0 and nr < 8:
          let q = b[nr * 8 + nf]
          if q == 0:
            moves.add Move(fromSq: sq, toSq: nr * 8 + nf, promo: false)
          else:
            if (q > 0) != white and abs(q) != 6:
              moves.add Move(fromSq: sq, toSq: nr * 8 + nf, promo: false)
            break
          nf += df; nr += dr
    else: discard

proc applyMove(b: Board, m: Move): Board =
  result = b
  var p = result[m.fromSq]
  result[m.fromSq] = 0
  if m.promo: p = if p > 0: 5'i8 else: -5'i8
  result[m.toSq] = p

proc legalMoves(b: Board, white: bool): seq[Move] =
  var pseudo: seq[Move] = @[]
  genPseudo(b, white, pseudo)
  result = @[]
  let king = if white: 6'i8 else: -6'i8
  for m in pseudo:
    let nb = applyMove(b, m)
    var ksq = -1
    for sq in 0 ..< 64:
      if nb[sq] == king: ksq = sq; break
    if ksq >= 0 and not isAttacked(nb, ksq, not white):
      result.add m

proc perft(b: Board, white: bool, depth: int): int =
  if depth == 0: return 1
  for m in legalMoves(b, white):
    result += perft(applyMove(b, m), not white, depth - 1)

# ------------------------------------------------- professora classica
# Tabelas peca-casa classicas (estilo avaliacao simplificada), escritas
# da fileira 8 para a 1, ponto de vista das brancas.
const PST: array[6, array[64, int]] = [
  [ # peao
    0, 0, 0, 0, 0, 0, 0, 0,
    50, 50, 50, 50, 50, 50, 50, 50,
    10, 10, 20, 30, 30, 20, 10, 10,
    5, 5, 10, 25, 25, 10, 5, 5,
    0, 0, 0, 20, 20, 0, 0, 0,
    5, -5, -10, 0, 0, -10, -5, 5,
    5, 10, 10, -20, -20, 10, 10, 5,
    0, 0, 0, 0, 0, 0, 0, 0],
  [ # cavalo
    -50, -40, -30, -30, -30, -30, -40, -50,
    -40, -20, 0, 0, 0, 0, -20, -40,
    -30, 0, 10, 15, 15, 10, 0, -30,
    -30, 5, 15, 20, 20, 15, 5, -30,
    -30, 0, 15, 20, 20, 15, 0, -30,
    -30, 5, 10, 15, 15, 10, 5, -30,
    -40, -20, 0, 5, 5, 0, -20, -40,
    -50, -40, -30, -30, -30, -30, -40, -50],
  [ # bispo
    -20, -10, -10, -10, -10, -10, -10, -20,
    -10, 0, 0, 0, 0, 0, 0, -10,
    -10, 0, 5, 10, 10, 5, 0, -10,
    -10, 5, 5, 10, 10, 5, 5, -10,
    -10, 0, 10, 10, 10, 10, 0, -10,
    -10, 10, 10, 10, 10, 10, 10, -10,
    -10, 5, 0, 0, 0, 0, 5, -10,
    -20, -10, -10, -10, -10, -10, -10, -20],
  [ # torre
    0, 0, 0, 5, 5, 0, 0, 0,
    -5, 0, 0, 0, 0, 0, 0, -5,
    -5, 0, 0, 0, 0, 0, 0, -5,
    -5, 0, 0, 0, 0, 0, 0, -5,
    -5, 0, 0, 0, 0, 0, 0, -5,
    -5, 0, 0, 0, 0, 0, 0, -5,
    -5, 0, 0, 0, 0, 0, 0, -5,
    0, 0, 0, 5, 5, 0, 0, 0],
  [ # dama
    -20, -10, -10, -5, -5, -10, -10, -20,
    -10, 0, 0, 0, 0, 0, 0, -10,
    -10, 0, 5, 5, 5, 5, 0, -10,
    -5, 0, 5, 5, 5, 5, 0, -5,
    0, 0, 5, 5, 5, 5, 0, -5,
    -10, 5, 5, 5, 5, 5, 0, -10,
    -10, 0, 5, 0, 0, 0, 0, -10,
    -20, -10, -10, -5, -5, -10, -10, -20],
  [ # rei (meio-jogo)
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -20, -30, -30, -40, -40, -30, -30, -20,
    -10, -20, -20, -20, -20, -20, -20, -10,
    20, 20, 0, 0, 0, 0, 20, 20,
    20, 30, 10, 0, 0, 10, 30, 20]]

proc teacherEval(b: Board): float32 =
  ## Nota em centipeoes, positivo = brancas melhor, cortada em +-1500.
  var score = 0
  var bishopsW, bishopsB = 0
  for sq in 0 ..< 64:
    let p = b[sq]
    if p == 0: continue
    let t = int(abs(p))
    let f = sq mod 8; let r = sq div 8
    if p > 0:
      score += PieceVal[t] + PST[t - 1][(7 - r) * 8 + f]
      if t == 3: inc bishopsW
    else:
      score -= PieceVal[t] + PST[t - 1][r * 8 + f]
      if t == 3: inc bishopsB
  if bishopsW >= 2: score += 30
  if bishopsB >= 2: score -= 30
  float32(clamp(score, -1500, 1500))

proc features(b: Board): seq[int16] =
  ## Indices ativos em 768 = 12 pecas x 64 casas.
  result = @[]
  for sq in 0 ..< 64:
    let p = b[sq]
    if p == 0: continue
    let colorOff = if p > 0: 0 else: 384
    result.add int16(colorOff + (int(abs(p)) - 1) * 64 + sq)

# ---------------------------------------------------------------- dados
type Dataset = object
  feats: seq[seq[int16]]
  y: seq[float32]        # centipeoes da professora
  gameStarts: seq[int]   # inicio de cada partida dentro do conjunto
  games: int

proc genDataset(rng: var Rng, nTarget: int): Dataset =
  ## Partidas aleatorias com vies de captura; amostra 1 posicao a cada
  ## 2 meios-lances a partir do meio-lance 8, no maximo 30 posicoes por
  ## partida (sem isso a cauda longa de finais ralos domina o conjunto).
  while result.feats.len < nTarget:
    var b = initialBoard()
    var white = true
    let start = result.feats.len
    var sampled = 0
    for ply in 0 ..< 240:
      if ply >= 8 and ply mod 2 == 0:
        result.feats.add features(b)
        result.y.add teacherEval(b)
        inc sampled
        if sampled >= 30: break
      let moves = legalMoves(b, white)
      if moves.len == 0: break
      var onlyKings = true
      for p in b:
        if p != 0 and abs(p) != 6: onlyKings = false; break
      if onlyKings: break
      # sorteio com vies: captura vale mais, promocao tambem
      var totalW = 0.0'f32
      var weights = newSeq[float32](moves.len)
      for i, m in moves:
        var w = 1.0'f32
        let victim = b[m.toSq]
        if victim != 0:
          w += 2.0'f32 + float32(PieceVal[int(abs(victim))]) / 150.0'f32
        if m.promo: w += 3.0'f32
        weights[i] = w
        totalW += w
      var pick = rng.randFloat() * totalW
      var chosen = moves[^1]
      for i, m in moves:
        pick -= weights[i]
        if pick <= 0: chosen = m; break
      b = applyMove(b, chosen)
      white = not white
    if sampled > 0:
      result.gameStarts.add start
      inc result.games
  result.feats.setLen(nTarget)
  result.y.setLen(nTarget)

# ---------------------------------------------------------------- redes
const
  Nin = 768
  YScale = 500.0'f32   # rede preve nota/500; erro reportado em cp

proc fastTanh(x: float32): float32 {.inline.} =
  ## Aproximacao de Pade [7/6] com corte em +-4 (erro conferido nas
  ## checagens). Mesma ativacao nas 4 variantes.
  let c = clamp(x, -4.0'f32, 4.0'f32)
  let x2 = c * c
  let x4 = x2 * x2
  let x6 = x4 * x2
  c * (135135.0'f32 + 17325.0'f32 * x2 + 378.0'f32 * x4 + x6) /
    (135135.0'f32 + 62370.0'f32 * x2 + 3150.0'f32 * x4 + 28.0'f32 * x6)

type
  FloatNet = object
    H: int
    w1: seq[float32]   # [entrada][oculta], esparso na entrada
    w2: seq[float32]   # [oculta]
    b1: seq[float32]
    b2: float32
  TernNet = object
    H: int
    t1: seq[int8]      # [entrada][oculta] em -1/0/+1
    t2: seq[int8]      # [oculta]
    s1: seq[float32]   # escala por unidade oculta (camada 1)
    s2: seq[float32]   # escala por unidade oculta (camada 2)
    b1: seq[float32]
    b2: float32
    layerScaleOnly: bool  # B: s1/s2 iguais p/ todas (1 escala/camada)

{.push checks: off, overflowChecks: off.}
proc evalFloat(net: FloatNet, feats: openArray[int16]): float32 =
  var h: array[512, float32]
  for k in 0 ..< net.H: h[k] = net.b1[k]
  for fi in feats:
    let base = int(fi) * net.H
    for k in 0 ..< net.H:
      h[k] += net.w1[base + k]
  var s = net.b2
  for k in 0 ..< net.H:
    s += net.w2[k] * fastTanh(h[k])
  s * YScale

proc evalTern(net: TernNet, feats: openArray[int16]): float32 =
  ## Soma inteira dos ternarios das pecas presentes (so soma/subtrai),
  ## uma multiplicacao pela escala por unidade oculta no fim.
  var acc: array[512, int16]
  for k in 0 ..< net.H: acc[k] = 0
  for fi in feats:
    let base = int(fi) * net.H
    for k in 0 ..< net.H:
      acc[k] += int16(net.t1[base + k])
  var s = net.b2
  for k in 0 ..< net.H:
    let h = fastTanh(net.s1[k] * float32(acc[k]) + net.b1[k])
    s += float32(net.t2[k]) * net.s2[k] * h
  s * YScale
{.pop.}

type Metrics = object
  mae: float
  signAcc: float
  signN: int

proc metrics(evalFn: proc(f: openArray[int16]): float32 {.closure.},
             data: Dataset, lo, hi: int): Metrics =
  var errSum = 0.0
  var ok, n = 0
  for i in lo ..< hi:
    let pred = evalFn(data.feats[i])
    errSum += abs(float64(pred - data.y[i]))
    if abs(data.y[i]) >= 20.0'f32:
      inc n
      if (pred > 0) == (data.y[i] > 0): inc ok
  Metrics(mae: errSum / float64(hi - lo),
          signAcc: if n > 0: ok.float / n.float else: 0.0, signN: n)

# ------------------------------------------------- empacotar 5 por byte
proc packTernary(t: openArray[int8]): seq[uint8] =
  result = newSeq[uint8]((t.len + 4) div 5)
  for i in 0 ..< t.len:
    result[i div 5] += uint8(int(t[i]) + 1) * uint8([1, 3, 9, 27, 81][i mod 5])

proc unpackTernary(packed: openArray[uint8], n: int): seq[int8] =
  result = newSeq[int8](n)
  for i in 0 ..< n:
    result[i] = int8(int(packed[i div 5]) div [1, 3, 9, 27, 81][i mod 5] mod 3 - 1)

# ------------------------------------------------------- arquivos pesos
proc writeFloatWeights(path: string, net: FloatNet) =
  var f = open(path, fmWrite)
  defer: f.close()
  var magic = "XDT1"
  discard f.writeBuffer(addr magic[0], 4)
  var H = int32(net.H); var kind = 0'i32
  discard f.writeBuffer(addr H, 4)
  discard f.writeBuffer(addr kind, 4)
  discard f.writeBuffer(addr net.w1[0], net.w1.len * 4)
  discard f.writeBuffer(addr net.w2[0], net.w2.len * 4)
  discard f.writeBuffer(addr net.b1[0], net.b1.len * 4)
  discard f.writeBuffer(addr net.b2, 4)

proc writeTernWeights(path: string, net: TernNet) =
  var f = open(path, fmWrite)
  defer: f.close()
  var magic = "XDT1"
  discard f.writeBuffer(addr magic[0], 4)
  var H = int32(net.H)
  var kind = if net.layerScaleOnly: 1'i32 else: 2'i32
  discard f.writeBuffer(addr H, 4)
  discard f.writeBuffer(addr kind, 4)
  if net.layerScaleOnly:
    discard f.writeBuffer(addr net.s1[0], 4)
    discard f.writeBuffer(addr net.s2[0], 4)
  else:
    discard f.writeBuffer(addr net.s1[0], net.s1.len * 4)
    discard f.writeBuffer(addr net.s2[0], net.s2.len * 4)
  discard f.writeBuffer(addr net.b1[0], net.b1.len * 4)
  discard f.writeBuffer(addr net.b2, 4)
  let p1 = packTernary(net.t1)
  let p2 = packTernary(net.t2)
  discard f.writeBuffer(addr p1[0], p1.len)
  discard f.writeBuffer(addr p2[0], p2.len)

# ---------------------------------------------------------------- treino
type Cfg = object
  epochs, batch: int
  lrA, lrScale, voteK, s1Init, s2Init, huber: float32
  voteThr: int
  seed: uint64
  valMode: bool
  only: string

proc adamStep(param, grad, m, v: var seq[float32], lr: float32,
              bc1, bc2: float32) =
  {.push checks: off, overflowChecks: off.}
  for i in 0 ..< param.len:
    let g = grad[i]
    m[i] = 0.9'f32 * m[i] + 0.1'f32 * g
    v[i] = 0.999'f32 * v[i] + 0.001'f32 * g * g
    param[i] -= lr * (m[i] / bc1) / (sqrt(v[i] / bc2) + 1e-8'f32)
  {.pop.}

proc trainFloat(data: Dataset, lo, hi: int, H: int, cfg: Cfg,
                progress: proc(epoch: int, net: FloatNet) {.closure.}):
    tuple[net: FloatNet, secs: float] =
  let t0 = cpuTime()
  var rngInit = initRng(cfg.seed)
  var rngShuf = initRng(cfg.seed + 999)
  var net = FloatNet(H: H, w1: newSeq[float32](Nin * H),
                     w2: newSeq[float32](H), b1: newSeq[float32](H))
  for i in 0 ..< net.w1.len: net.w1[i] = rngInit.gauss() * 0.15'f32
  for k in 0 ..< H: net.w2[k] = rngInit.gauss() * 0.125'f32
  var g1 = newSeq[float32](Nin * H)
  var g2 = newSeq[float32](H)
  var gb1 = newSeq[float32](H)
  var gb2 = 0.0'f32
  var m1 = newSeq[float32](Nin * H); var v1 = newSeq[float32](Nin * H)
  var m2 = newSeq[float32](H); var v2 = newSeq[float32](H)
  var mb1 = newSeq[float32](H); var vb1 = newSeq[float32](H)
  var mb2, vb2 = 0.0'f32
  var idx = newSeq[int](hi - lo)
  for i in 0 ..< idx.len: idx[i] = lo + i
  var step = 0
  let totalSteps = cfg.epochs * ((hi - lo + cfg.batch - 1) div cfg.batch)
  for epoch in 0 ..< cfg.epochs:
    rngShuf.shuffle(idx)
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
        for fi in data.feats[i]:
          let base = int(fi) * H
          for k in 0 ..< H: h[k] += net.w1[base + k]
        var pred = net.b2
        for k in 0 ..< H:
          h[k] = fastTanh(h[k])
          pred += net.w2[k] * h[k]
        let err = pred - data.y[i] / YScale
        let dOut = if cfg.huber > 0: clamp(err, -cfg.huber, cfg.huber)
                   else: err
        gb2 += dOut
        var delta: array[512, float32]
        for k in 0 ..< H:
          g2[k] += dOut * h[k]
          delta[k] = dOut * net.w2[k] * (1.0'f32 - h[k] * h[k])
          gb1[k] += delta[k]
        for fi in data.feats[i]:
          let base = int(fi) * H
          for k in 0 ..< H: g1[base + k] += delta[k]
      {.pop.}
      inc step
      let frac = step.float32 / totalSteps.float32
      let lr = cfg.lrA * (0.1'f32 + 0.9'f32 * 0.5'f32 *
                          (1.0'f32 + cos(PI.float32 * frac)))
      let bc1 = 1.0'f32 - pow(0.9'f32, step.float32)
      let bc2 = 1.0'f32 - pow(0.999'f32, step.float32)
      adamStep(net.w1, g1, m1, v1, lr, bc1, bc2)
      adamStep(net.w2, g2, m2, v2, lr, bc1, bc2)
      adamStep(net.b1, gb1, mb1, vb1, lr, bc1, bc2)
      mb2 = 0.9'f32 * mb2 + 0.1'f32 * gb2
      vb2 = 0.999'f32 * vb2 + 0.001'f32 * gb2 * gb2
      net.b2 -= lr * (mb2 / bc1) / (sqrt(vb2 / bc2) + 1e-8'f32)
      b = bhi
    if progress != nil and (epoch mod 5 == 4 or epoch == cfg.epochs - 1):
      progress(epoch + 1, net)
  (net, cpuTime() - t0)

proc convertToTernary(net: FloatNet): TernNet =
  ## B: escala de camada = media |w|; t = arredonda(clamp(w/escala)).
  result = TernNet(H: net.H, t1: newSeq[int8](net.w1.len),
                   t2: newSeq[int8](net.w2.len),
                   s1: newSeq[float32](net.H), s2: newSeq[float32](net.H),
                   b1: net.b1, b2: net.b2, layerScaleOnly: true)
  var mean1, mean2 = 0.0'f32
  for w in net.w1: mean1 += abs(w)
  mean1 /= net.w1.len.float32
  for w in net.w2: mean2 += abs(w)
  mean2 /= net.w2.len.float32
  for i, w in net.w1:
    result.t1[i] = int8(clamp(round(w / mean1), -1.0'f32, 1.0'f32))
  for k, w in net.w2:
    result.t2[k] = int8(clamp(round(w / mean2), -1.0'f32, 1.0'f32))
  for k in 0 ..< net.H:
    result.s1[k] = mean1
    result.s2[k] = mean2

proc trainTernary(data: Dataset, lo, hi: int, H: int, cfg: Cfg,
                  progress: proc(epoch: int, net: TernNet) {.closure.}):
    tuple[net: TernNet, secs: float] =
  ## Direto no ternario, sem sombra float: cada lote vota com o sinal e
  ## a magnitude normalizada do gradiente; acumulador int8 por peso;
  ## passou do limiar, o peso sobe/desce um degrau e o acumulador zera.
  ## Escalas por unidade e vieses (poucos floats) treinam com Adam.
  let t0 = cpuTime()
  var rngInit = initRng(cfg.seed)
  var rngShuf = initRng(cfg.seed + 999)
  var net = TernNet(H: H, t1: newSeq[int8](Nin * H),
                    t2: newSeq[int8](H), s1: newSeq[float32](H),
                    s2: newSeq[float32](H), b1: newSeq[float32](H))
  for i in 0 ..< net.t1.len:
    let r = rngInit.randFloat()
    net.t1[i] = if r < 0.4: -1'i8 elif r < 0.6: 0'i8 else: 1'i8
  for k in 0 ..< H:
    # camada de saida sem zero inicial: t2=0 mataria o gradiente da
    # unidade oculta inteira
    net.t2[k] = if rngInit.randFloat() < 0.5: -1'i8 else: 1'i8
    # escalas iniciais diversas (log-normal): unidade grande pega
    # material grosso, unidade pequena pega detalhe fino de posicao
    net.s1[k] = clamp(cfg.s1Init * exp(rngInit.gauss() * 0.7'f32),
                      0.01'f32, 0.5'f32)
    net.s2[k] = clamp(cfg.s2Init * exp(rngInit.gauss() * 0.7'f32),
                      0.02'f32, 1.0'f32)
  var votes1 = newSeq[int8](Nin * H)
  var votes2 = newSeq[int8](H)
  var g1 = newSeq[float32](Nin * H)   # buffer temporario do lote
  var g2 = newSeq[float32](H)
  var gs1 = newSeq[float32](H)
  var gs2 = newSeq[float32](H)
  var gb1 = newSeq[float32](H)
  var gb2 = 0.0'f32
  var ms1 = newSeq[float32](H); var vs1 = newSeq[float32](H)
  var ms2 = newSeq[float32](H); var vs2 = newSeq[float32](H)
  var mb1 = newSeq[float32](H); var vb1 = newSeq[float32](H)
  var mb2, vb2 = 0.0'f32
  var touched = newSeq[bool](Nin)
  var touchedList: seq[int] = @[]
  var idx = newSeq[int](hi - lo)
  for i in 0 ..< idx.len: idx[i] = lo + i
  var step = 0
  let totalSteps = cfg.epochs * ((hi - lo + cfg.batch - 1) div cfg.batch)
  for epoch in 0 ..< cfg.epochs:
    rngShuf.shuffle(idx)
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
        for fi in data.feats[i]:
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
        let err = pred - data.y[i] / YScale
        let dOut = if cfg.huber > 0: clamp(err, -cfg.huber, cfg.huber)
                   else: err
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
        for fi in data.feats[i]:
          let base = int(fi) * H
          for k in 0 ..< H: g1[base + k] += delta[k]
      {.pop.}
      inc step
      let frac = step.float32 / totalSteps.float32
      # voto esfria com o tempo e com o erro do lote: sem isso a
      # normalizacao por RMS faz peso virar no ruido mesmo ja acertando
      let meanErr = errAbs / float32(bhi - b)
      let voteScale = cfg.voteK * clamp(meanErr, 0.05'f32, 1.0'f32) *
                      (0.4'f32 + 0.6'f32 * 0.5'f32 *
                       (1.0'f32 + cos(PI.float32 * frac)))
      {.push checks: off, overflowChecks: off.}
      # RMS do gradiente (wrt peso ternario) nas linhas tocadas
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
      let lrS = cfg.lrScale * (0.1'f32 + 0.9'f32 * 0.5'f32 *
                               (1.0'f32 + cos(PI.float32 * frac)))
      let bc1 = 1.0'f32 - pow(0.9'f32, step.float32)
      let bc2 = 1.0'f32 - pow(0.999'f32, step.float32)
      adamStep(net.s1, gs1, ms1, vs1, lrS, bc1, bc2)
      adamStep(net.s2, gs2, ms2, vs2, lrS, bc1, bc2)
      adamStep(net.b1, gb1, mb1, vb1, lrS, bc1, bc2)
      mb2 = 0.9'f32 * mb2 + 0.1'f32 * gb2
      vb2 = 0.999'f32 * vb2 + 0.001'f32 * gb2 * gb2
      net.b2 -= lrS * (mb2 / bc1) / (sqrt(vb2 / bc2) + 1e-8'f32)
      for k in 0 ..< H:
        net.s1[k] = clamp(net.s1[k], 0.003'f32, 1.0'f32)
        net.s2[k] = clamp(net.s2[k], 0.003'f32, 2.0'f32)
      b = bhi
    if progress != nil and (epoch mod 5 == 4 or epoch == cfg.epochs - 1):
      progress(epoch + 1, net)
  (net, cpuTime() - t0)

# ------------------------------------------------------------- velocidade
proc benchFloat(net: FloatNet, data: Dataset, passes: int):
    tuple[perSec: float, checksum: float] =
  var sum = 0.0'f64
  for i in 0 ..< data.feats.len: sum += float64(evalFloat(net, data.feats[i]))
  let t0 = cpuTime()
  for _ in 0 ..< passes:
    for i in 0 ..< data.feats.len:
      sum += float64(evalFloat(net, data.feats[i]))
  let secs = cpuTime() - t0
  (float(passes * data.feats.len) / secs, sum)

proc benchTern(net: TernNet, data: Dataset, passes: int):
    tuple[perSec: float, checksum: float] =
  var sum = 0.0'f64
  for i in 0 ..< data.feats.len: sum += float64(evalTern(net, data.feats[i]))
  let t0 = cpuTime()
  for _ in 0 ..< passes:
    for i in 0 ..< data.feats.len:
      sum += float64(evalTern(net, data.feats[i]))
  let secs = cpuTime() - t0
  (float(passes * data.feats.len) / secs, sum)

# ------------------------------------------------------------------ main
type Row = object
  name: string
  mae, signAcc, perSec, statePerWeight, trainSecs: float
  fileBytes: int
  weights: int

when isMainModule:
  # hiperparametros escolhidos na validacao (--val), nao no teste
  var cfg = Cfg(epochs: 60, batch: 128, lrA: 0.004'f32,
                lrScale: 0.002'f32, voteK: 4.5'f32, voteThr: 35,
                s1Init: 0.08'f32, s2Init: 0.20'f32, huber: 0.4'f32,
                seed: 12345'u64, valMode: false, only: "ABCD")
  for arg in commandLineParams():
    if arg == "--val": cfg.valMode = true
    elif arg.startsWith("--epochs="): cfg.epochs = parseInt(arg[9 ..^ 1])
    elif arg.startsWith("--batch="): cfg.batch = parseInt(arg[8 ..^ 1])
    elif arg.startsWith("--lrA="): cfg.lrA = parseFloat(arg[6 ..^ 1]).float32
    elif arg.startsWith("--lrScale="):
      cfg.lrScale = parseFloat(arg[10 ..^ 1]).float32
    elif arg.startsWith("--vote="): cfg.voteK = parseFloat(arg[7 ..^ 1]).float32
    elif arg.startsWith("--thr="): cfg.voteThr = parseInt(arg[6 ..^ 1])
    elif arg.startsWith("--s1="): cfg.s1Init = parseFloat(arg[5 ..^ 1]).float32
    elif arg.startsWith("--s2="): cfg.s2Init = parseFloat(arg[5 ..^ 1]).float32
    elif arg.startsWith("--huber="):
      cfg.huber = parseFloat(arg[8 ..^ 1]).float32
    elif arg.startsWith("--only="): cfg.only = arg[7 ..^ 1].toUpperAscii
    else:
      echo "argumento desconhecido: ", arg
      quit(1)

  echo "== checagens =="
  let b0 = initialBoard()
  let p1 = perft(b0, true, 1)
  let p2 = perft(b0, true, 2)
  let p3 = perft(b0, true, 3)
  echo &"perft posicao inicial: d1={p1} (20) d2={p2} (400) d3={p3} (8902)"
  doAssert p1 == 20 and p2 == 400 and p3 == 8902
  let t0eval = teacherEval(b0)
  echo &"professora na posicao inicial: {t0eval:.0f} cp (0)"
  doAssert t0eval == 0
  doAssert features(b0).len == 32
  var rngCheck = initRng(42)
  var sample = newSeq[int8](1000)
  for i in 0 ..< sample.len: sample[i] = int8(rngCheck.randInt(3) - 1)
  doAssert unpackTernary(packTernary(sample), sample.len) == sample
  echo "empacotar/desempacotar ternario 5/byte: OK (1000 pesos)"
  var maxTanhErr = 0.0
  for i in -60 .. 60:
    let x = float32(i) / 10.0'f32
    maxTanhErr = max(maxTanhErr,
                     abs(float64(fastTanh(x)) - tanh(float64(x))))
  echo &"fastTanh erro maximo em [-6,6]: {maxTanhErr:.4f}"
  echo ""

  echo "== dados (semente fixa 20261230) =="
  var rngData = initRng(20261230'u64)
  let train = genDataset(rngData, 60000)
  let test = genDataset(rngData, 10000)
  var meanAbs, meanPieces = 0.0
  for i in 0 ..< train.y.len:
    meanAbs += abs(float64(train.y[i]))
    meanPieces += train.feats[i].len.float
  echo &"treino: {train.feats.len} posicoes de {train.games} partidas; " &
       &"teste: {test.feats.len} posicoes de {test.games} partidas (outras)"
  echo &"media |nota professora| no treino: {meanAbs / train.y.len.float:.0f} cp; " &
       &"pecas por posicao: {meanPieces / train.y.len.float:.1f}"
  # validacao: ultimas partidas do treino (~6k posicoes), por partida
  var valLo = 54000
  for s in train.gameStarts:
    if s >= 53000 and s <= 55000: valLo = s
  let (trLo, trHi, evData, evLo, evHi, evName) =
    if cfg.valMode: (0, valLo, train, valLo, 60000, "validacao")
    else: (0, 60000, test, 0, 10000, "teste")
  echo &"modo: {evName}; treina em {trHi - trLo} posicoes, mede em {evHi - evLo}"
  echo &"config: epocas={cfg.epochs} lote={cfg.batch} lrA={cfg.lrA} " &
       &"lrEscalas={cfg.lrScale} votoK={cfg.voteK} limiarVotos={cfg.voteThr} " &
       &"s1Init={cfg.s1Init} s2Init={cfg.s2Init} huber={cfg.huber}"
  echo ""

  let suffix = if cfg.valMode: "_val" else: ""
  var rows: seq[Row] = @[]
  var netA: FloatNet
  var haveA = false

  if 'A' in cfg.only or 'B' in cfg.only:
    echo "== A float32 768->128->1 =="
    let progA = proc(epoch: int, net: FloatNet) =
      let m = metrics(proc(f: openArray[int16]): float32 = evalFloat(net, f),
                      train, 0, 4000)
      echo &"  epoca {epoch}: MAE treino(4k) {m.mae:.1f} cp"
    let (net, secs) = trainFloat(train, trLo, trHi, 128, cfg, progA)
    netA = net; haveA = true
    let m = metrics(proc(f: openArray[int16]): float32 = evalFloat(net, f),
                    evData, evLo, evHi)
    let path = "pesos_A" & suffix & ".bin"
    writeFloatWeights(path, net)
    let nW = Nin * 128 + 128
    var perSec = 0.0
    if not cfg.valMode:
      let bench = benchFloat(net, test, 30)
      perSec = bench.perSec
    rows.add Row(name: "A float 128", mae: m.mae, signAcc: m.signAcc,
                 perSec: perSec, fileBytes: int(getFileSize(path)),
                 weights: nW, trainSecs: secs,
                 statePerWeight: float(nW * 12 + 129 * 12) / nW.float)
    echo &"  {evName}: MAE {m.mae:.1f} cp, sinal {m.signAcc*100:.1f}% " &
         &"(n={m.signN}), treino {secs:.1f}s"

  if 'B' in cfg.only:
    doAssert haveA
    echo "== B = A convertida pra ternario (sem retreinar) =="
    let netB = convertToTernary(netA)
    let m = metrics(proc(f: openArray[int16]): float32 = evalTern(netB, f),
                    evData, evLo, evHi)
    let path = "pesos_B" & suffix & ".bin"
    writeTernWeights(path, netB)
    let nW = Nin * 128 + 128
    var perSec = 0.0
    if not cfg.valMode:
      perSec = benchTern(netB, test, 30).perSec
    rows.add Row(name: "B convertida", mae: m.mae, signAcc: m.signAcc,
                 perSec: perSec, fileBytes: int(getFileSize(path)),
                 weights: nW, trainSecs: 0.0, statePerWeight: 0.0)
    echo &"  {evName}: MAE {m.mae:.1f} cp, sinal {m.signAcc*100:.1f}% (n={m.signN})"

  for (letter, H, label) in [('C', 128, "C ternaria 128"),
                             ('D', 512, "D ternaria 512")]:
    if letter notin cfg.only: continue
    echo &"== {label} (de nascenca, votos int8) =="
    let prog = proc(epoch: int, net: TernNet) =
      let m = metrics(proc(f: openArray[int16]): float32 = evalTern(net, f),
                      train, 0, 4000)
      var ms1, ms2 = 0.0
      var zeros = 0
      for k in 0 ..< net.H: ms1 += net.s1[k].float; ms2 += net.s2[k].float
      for t in net.t1:
        if t == 0: inc zeros
      echo &"  epoca {epoch}: MAE treino(4k) {m.mae:.1f} cp, " &
           &"s1 medio {ms1/net.H.float:.3f}, s2 medio {ms2/net.H.float:.3f}, " &
           &"zeros t1 {zeros.float/net.t1.len.float*100:.0f}%"
    let (net, secs) = trainTernary(train, trLo, trHi, H, cfg, prog)
    let m = metrics(proc(f: openArray[int16]): float32 = evalTern(net, f),
                    evData, evLo, evHi)
    let path = "pesos_" & $letter & suffix & ".bin"
    writeTernWeights(path, net)
    let nW = Nin * H + H
    var perSec = 0.0
    if not cfg.valMode:
      perSec = benchTern(net, test, 30).perSec
    # estado persistente: votos int8 (1 B/peso) + ternario empacotado
    # (0,2 B/peso) + escalas/vieses float com Adam (3 floats cada)
    let stateBytes = nW + (nW + 4) div 5 + (2 * H + H + 1) * 12
    rows.add Row(name: label, mae: m.mae, signAcc: m.signAcc,
                 perSec: perSec, fileBytes: int(getFileSize(path)),
                 weights: nW, trainSecs: secs,
                 statePerWeight: stateBytes.float / nW.float)
    echo &"  {evName}: MAE {m.mae:.1f} cp, sinal {m.signAcc*100:.1f}% " &
         &"(n={m.signN}), treino {secs:.1f}s"

  echo ""
  echo &"== tabela final ({evName}) =="
  echo "| variante | MAE (cp) | acerto de sinal | arquivo pesos (bytes) | avaliacoes/s | estado treino (B/peso) |"
  echo "|---|---|---|---|---|---|"
  for r in rows:
    let speed = if r.perSec > 0: &"{int(r.perSec)}" else: "-"
    let state = if r.statePerWeight > 0: &"{r.statePerWeight:.2f}"
                else: "0 (derivado de A)"
    echo &"| {r.name} | {r.mae:.1f} | {r.signAcc*100:.1f}% | {r.fileBytes} | {speed} | {state} |"
  if rows.len == 4 and not cfg.valMode:
    let a = rows[0]; let c = rows[2]; let d = rows[3]
    echo ""
    echo "criterio previo (PEDIDO.md):"
    echo &"  C interessa se MAE <= {a.mae*1.25:.1f} cp (A+25%): C={c.mae:.1f} -> " &
         (if c.mae <= a.mae * 1.25: "PASSA" else: "NAO PASSA")
    echo &"  C sinal ate 3 pp pior que A ({a.signAcc*100:.1f}%): " &
         &"C={c.signAcc*100:.1f}% -> " &
         (if c.signAcc >= a.signAcc - 0.03: "PASSA" else: "NAO PASSA")
    echo &"  C arquivo >=10x menor que A: {a.fileBytes} -> {c.fileBytes} " &
         &"({a.fileBytes.float/c.fileBytes.float:.1f}x) -> " &
         (if c.fileBytes * 10 <= a.fileBytes: "PASSA" else: "NAO PASSA")
    echo &"  D empatar/ganhar de A em MAE (resultado forte): " &
         &"D={d.mae:.1f} vs A={a.mae:.1f} -> " &
         (if d.mae <= a.mae: "PASSA" else: "NAO PASSA")
