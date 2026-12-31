## Vitrine jogavel da IA ternaria: motor em Nim puro compilado para
## JavaScript (Nim 2.4.4, `nim js`). Roda 100% no navegador da visita:
## sem servidor, sem token, sem coleta de dados.
##
## Carrega os pesos reais da release v0.2.0 (conjunto 4xG512, quatro
## redes ternarias nascidas ternarias votando pela media simples, erro
## 91,95 cp) embutidos em base64 no pesos.js ao lado. Regras completas:
## roque, en passant, promocao, xeque-mate e afogamento. Busca alfa-beta
## com quietude em capturas; a nota e a media das 4 redes.
##
## Interface com a pagina (funcoes exportadas):
##   iniciar(pesosBase64)  -> "ok" ou mensagem de erro
##   novoJogo()            -> FEN inicial
##   lancesLegais()        -> "e2e4 e2e3 ..." (UCI, vez atual)
##   jogar(uci)            -> aplica o lance da visita e responde com o
##                            lance da IA: "resposta|avaliacaoCp|fen|estado"
##                            estado: jogando, mate-visita, mate-ia, empate
##   avaliar()             -> nota em centipeoes, positivo = brancas
##   fenAtual()            -> FEN da posicao

import std/[math, strutils]

# ------------------------------------------------------------ tabuleiro
# Casa: 0=a1 ... 63=h8. Peca: +1..+6 brancas (P N B R Q K), -1..-6 pretas.
type
  Move = object
    fromSq, toSq: int
    promo: int
  State = object
    board: array[64, int]
    white: bool
    castling: int  # bits 1=WK 2=WQ 4=BK 8=BQ
    epSq: int

const
  KnightD = [(1, 2), (2, 1), (2, -1), (1, -2),
             (-1, -2), (-2, -1), (-2, 1), (-1, 2)]
  KingD = [(1, 0), (1, 1), (0, 1), (-1, 1),
           (-1, 0), (-1, -1), (0, -1), (1, -1)]
  BishopD = [(1, 1), (1, -1), (-1, 1), (-1, -1)]
  RookD = [(1, 0), (-1, 0), (0, 1), (0, -1)]
  MateScore = 100000
  StartFen = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"

proc sqName(sq: int): string =
  result = $chr(ord('a') + sq mod 8) & $chr(ord('1') + sq div 8)

proc moveToUci(m: Move): string =
  result = sqName(m.fromSq) & sqName(m.toSq)
  if m.promo != 0: result.add "nbrq"[m.promo - 2]

proc isAttacked(b: array[64, int], sq: int, byWhite: bool): bool =
  let f = sq mod 8
  let r = sq div 8
  let pr = if byWhite: r - 1 else: r + 1
  if pr >= 0 and pr < 8:
    let pawn = if byWhite: 1 else: -1
    for df in [-1, 1]:
      let pf = f + df
      if pf >= 0 and pf < 8 and b[pr * 8 + pf] == pawn: return true
  let knight = if byWhite: 2 else: -2
  for (df, dr) in KnightD:
    let nf = f + df; let nr = r + dr
    if nf >= 0 and nf < 8 and nr >= 0 and nr < 8 and
       b[nr * 8 + nf] == knight: return true
  let king = if byWhite: 6 else: -6
  for (df, dr) in KingD:
    let nf = f + df; let nr = r + dr
    if nf >= 0 and nf < 8 and nr >= 0 and nr < 8 and
       b[nr * 8 + nf] == king: return true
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

proc kingSq(b: array[64, int], white: bool): int =
  let k = if white: 6 else: -6
  for sq in 0 ..< 64:
    if b[sq] == k: return sq
  -1

proc inCheck(st: State, white: bool): bool =
  isAttacked(st.board, kingSq(st.board, white), not white)

proc genPseudo(st: State, capturesOnly = false): seq[Move] =
  result = @[]
  let b = st.board
  let white = st.white
  template addMove(fSq, tSq, pr, cap: untyped) =
    if not capturesOnly or cap:
      result.add Move(fromSq: fSq, toSq: tSq, promo: pr)
  for sq in 0 ..< 64:
    let p = b[sq]
    if p == 0 or (p > 0) != white: continue
    let f = sq mod 8; let r = sq div 8
    let t = abs(p)
    template tryAdd(nf, nr: int) =
      if nf >= 0 and nf < 8 and nr >= 0 and nr < 8:
        let q = b[nr * 8 + nf]
        if q == 0 or ((q > 0) != white and abs(q) != 6):
          addMove(sq, nr * 8 + nf, 0, q != 0)
    case t
    of 1:
      let dir = if white: 1 else: -1
      let startRank = if white: 1 else: 6
      let promoRank = if white: 7 else: 0
      let r1 = r + dir
      if r1 >= 0 and r1 < 8 and b[r1 * 8 + f] == 0:
        if r1 == promoRank:
          for pr in [5, 4, 3, 2]: addMove(sq, r1 * 8 + f, pr, true)
        else:
          addMove(sq, r1 * 8 + f, 0, false)
          let r2 = r + 2 * dir
          if r == startRank and b[r2 * 8 + f] == 0:
            addMove(sq, r2 * 8 + f, 0, false)
      for df in [-1, 1]:
        let nf = f + df
        if nf >= 0 and nf < 8 and r1 >= 0 and r1 < 8:
          let toSq = r1 * 8 + nf
          let q = b[toSq]
          if (q != 0 and (q > 0) != white and abs(q) != 6) or
             toSq == st.epSq:
            if r1 == promoRank:
              for pr in [5, 4, 3, 2]: addMove(sq, toSq, pr, true)
            else:
              addMove(sq, toSq, 0, true)
    of 2:
      for (df, dr) in KnightD: tryAdd(f + df, r + dr)
    of 6:
      for (df, dr) in KingD: tryAdd(f + df, r + dr)
      let home = if white: 4 else: 60
      if sq == home and not inCheck(st, white):
        let kBit = if white: 1 else: 4
        let qBit = if white: 2 else: 8
        let rook = if white: 4 else: -4
        if (st.castling and kBit) != 0 and b[home + 3] == rook and
           b[home + 1] == 0 and b[home + 2] == 0 and
           not isAttacked(b, home + 1, not white) and
           not isAttacked(b, home + 2, not white):
          addMove(sq, home + 2, 0, false)
        if (st.castling and qBit) != 0 and b[home - 4] == rook and
           b[home - 1] == 0 and b[home - 2] == 0 and b[home - 3] == 0 and
           not isAttacked(b, home - 1, not white) and
           not isAttacked(b, home - 2, not white):
          addMove(sq, home - 2, 0, false)
    of 3, 4, 5:
      let dIni = if t == 4: 4 else: 0
      let dFim = if t == 3: 3 else: 7
      for di in dIni .. dFim:
        let (df, dr) = if di < 4: BishopD[di] else: RookD[di - 4]
        var nf = f + df; var nr = r + dr
        while nf >= 0 and nf < 8 and nr >= 0 and nr < 8:
          let q = b[nr * 8 + nf]
          if q == 0:
            addMove(sq, nr * 8 + nf, 0, false)
          else:
            if (q > 0) != white and abs(q) != 6:
              addMove(sq, nr * 8 + nf, 0, true)
            break
          nf += df; nr += dr
    else: discard

proc makeMove(st: State, m: Move): State =
  result = st
  var p = result.board[m.fromSq]
  let captured = result.board[m.toSq]
  let isEp = abs(p) == 1 and m.toSq == st.epSq and captured == 0 and
             (m.fromSq mod 8) != (m.toSq mod 8)
  result.board[m.fromSq] = 0
  if isEp:
    let capSq = if p > 0: m.toSq - 8 else: m.toSq + 8
    result.board[capSq] = 0
  if m.promo != 0:
    p = if p > 0: m.promo else: -m.promo
  result.board[m.toSq] = p
  if abs(st.board[m.fromSq]) == 6 and abs(m.toSq - m.fromSq) == 2:
    if m.toSq > m.fromSq:
      result.board[m.fromSq + 1] = result.board[m.fromSq + 3]
      result.board[m.fromSq + 3] = 0
    else:
      result.board[m.fromSq - 1] = result.board[m.fromSq - 4]
      result.board[m.fromSq - 4] = 0
  if st.board[m.fromSq] == 6:
    result.castling = result.castling and not 3
  if st.board[m.fromSq] == -6:
    result.castling = result.castling and not 12
  for (sq, bit) in [(7, 1), (0, 2), (63, 4), (56, 8)]:
    if m.fromSq == sq or m.toSq == sq:
      result.castling = result.castling and not bit
  result.epSq = -1
  if abs(st.board[m.fromSq]) == 1 and abs(m.toSq - m.fromSq) == 16:
    result.epSq = (m.fromSq + m.toSq) div 2
  result.white = not st.white

proc legalMoves(st: State, capturesOnly = false): seq[Move] =
  result = @[]
  for m in genPseudo(st, capturesOnly):
    let ns = makeMove(st, m)
    if not isAttacked(ns.board, kingSq(ns.board, st.white), not st.white):
      result.add m

proc parseFen(fen: string): State =
  let parts = fen.splitWhitespace()
  result.epSq = -1
  var rank = 7
  var file = 0
  for ch in parts[0]:
    if ch == '/':
      dec rank; file = 0
    elif ch in '1' .. '8':
      file += ord(ch) - ord('0')
    else:
      let t = case ch.toLowerAscii
              of 'p': 1
              of 'n': 2
              of 'b': 3
              of 'r': 4
              of 'q': 5
              else: 6
      result.board[rank * 8 + file] = if ch.isUpperAscii: t else: -t
      inc file
  result.white = parts[1] == "w"
  result.castling = 0
  if 'K' in parts[2]: result.castling = result.castling or 1
  if 'Q' in parts[2]: result.castling = result.castling or 2
  if 'k' in parts[2]: result.castling = result.castling or 4
  if 'q' in parts[2]: result.castling = result.castling or 8
  if parts[3] != "-":
    result.epSq = (ord(parts[3][1]) - ord('1')) * 8 +
                  (ord(parts[3][0]) - ord('a'))

proc toFen(st: State): string =
  var rows: seq[string] = @[]
  for rank in countdown(7, 0):
    var row = ""
    var empty = 0
    for file in 0 ..< 8:
      let p = st.board[rank * 8 + file]
      if p == 0:
        inc empty
      else:
        if empty > 0: row.add $empty; empty = 0
        let ch = "pnbrqk"[abs(p) - 1]
        row.add if p > 0: ch.toUpperAscii else: ch
    if empty > 0: row.add $empty
    rows.add row
  var castStr = ""
  if (st.castling and 1) != 0: castStr.add 'K'
  if (st.castling and 2) != 0: castStr.add 'Q'
  if (st.castling and 4) != 0: castStr.add 'k'
  if (st.castling and 8) != 0: castStr.add 'q'
  if castStr.len == 0: castStr = "-"
  let ep = if st.epSq >= 0: sqName(st.epSq) else: "-"
  rows.join("/") & (if st.white: " w " else: " b ") & castStr & " " & ep &
    " 0 1"

# ------------------------------------------------------------- as redes
# Formato pesos da release: 4 blocos "XDT1", H int32, kind int32 (=2,
# ternario escala por unidade), s1[H] s2[H] b1[H] b2 em float32,
# ternarios empacotados 5 por byte. Entrada 768 = 12 pecas x 64 casas.
const
  Nin = 768
  H = 512
  YScale = 500.0

type Net = object
  s1, s2, b1: seq[float]
  b2: float
  t1, t2: seq[int]
  contrib: seq[float]  # contrib[k*65 + acc+32], tabela exata

var nets: seq[Net] = @[]
var pos = parseFen(StartFen)
var carregado = false
var pilhaDesfazer: seq[State] = @[]
var visitaBrancas = true

proc fastTanh(x: float): float =
  let c = clamp(x, -4.0, 4.0)
  let x2 = c * c
  let x4 = x2 * x2
  let x6 = x4 * x2
  c * (135135.0 + 17325.0 * x2 + 378.0 * x4 + x6) /
    (135135.0 + 62370.0 * x2 + 3150.0 * x4 + 28.0 * x6)

proc decodeBase64(s: string): seq[int] =
  ## Bytes como seq[int] 0..255 (evita uint8 no alvo JS).
  var tab: array[256, int]
  for i in 0 ..< 256: tab[i] = -1
  let abc = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  for i, ch in abc: tab[ord(ch)] = i
  result = @[]
  var acc = 0
  var nbits = 0
  for ch in s:
    if ch == '=': break
    let v = tab[ord(ch)]
    if v < 0: continue
    acc = acc * 64 + v
    nbits += 6
    if nbits >= 8:
      nbits -= 8
      result.add (acc div (1 shl nbits)) mod 256
      acc = acc mod (1 shl nbits)

proc rdI32(data: seq[int], off: int): int =
  ## So para campos pequenos (H, kind): int do alvo JS e 32 bits.
  data[off] + data[off + 1] * 256 + data[off + 2] * 65536

proc rdF32(data: seq[int], off: int): float =
  ## float32 IEEE 754 little-endian decodificado na mao, em float
  ## para nao estourar o int de 32 bits do JavaScript.
  let bits = float(data[off]) + float(data[off + 1]) * 256.0 +
             float(data[off + 2]) * 65536.0 +
             float(data[off + 3]) * 16777216.0
  let sinal = if bits >= 2147483648.0: -1.0 else: 1.0
  let resto = if bits >= 2147483648.0: bits - 2147483648.0 else: bits
  let expo = int(resto / 8388608.0)
  let mant = resto - float(expo) * 8388608.0
  if expo == 0:
    return sinal * mant / 8388608.0 * pow(2.0, -126.0)
  if expo == 255:
    return sinal * 1e30
  sinal * (1.0 + mant / 8388608.0) * pow(2.0, float(expo - 127))

proc unpackTernary(data: seq[int], off, n: int): seq[int] =
  result = newSeq[int](n)
  const pot = [1, 3, 9, 27, 81]
  for i in 0 ..< n:
    result[i] = (data[off + i div 5] div pot[i mod 5]) mod 3 - 1

proc carregarPesos(b64: string): string =
  let data = decodeBase64(b64)
  var off = 0
  nets = @[]
  while off < data.len:
    if data.len - off < 12 or data[off] != ord('X') or
       data[off + 1] != ord('D') or data[off + 2] != ord('T') or
       data[off + 3] != ord('1'):
      return "pesos invalidos"
    let h = rdI32(data, off + 4)
    let kind = rdI32(data, off + 8)
    if h != H or kind != 2:
      return "formato inesperado: H=" & $h & " kind=" & $kind
    off += 12
    var net: Net
    net.s1 = newSeq[float](H)
    net.s2 = newSeq[float](H)
    net.b1 = newSeq[float](H)
    for k in 0 ..< H: net.s1[k] = rdF32(data, off + k * 4)
    off += H * 4
    for k in 0 ..< H: net.s2[k] = rdF32(data, off + k * 4)
    off += H * 4
    for k in 0 ..< H: net.b1[k] = rdF32(data, off + k * 4)
    off += H * 4
    net.b2 = rdF32(data, off)
    off += 4
    let n1 = Nin * H
    net.t1 = unpackTernary(data, off, n1)
    off += (n1 + 4) div 5
    net.t2 = unpackTernary(data, off, H)
    off += (H + 4) div 5
    net.contrib = newSeq[float](H * 65)
    for k in 0 ..< H:
      for a in -32 .. 32:
        net.contrib[k * 65 + a + 32] =
          float(net.t2[k]) * net.s2[k] *
          fastTanh(net.s1[k] * float(a) + net.b1[k])
    nets.add net
  if nets.len == 0:
    return "nenhuma rede nos pesos"
  carregado = true
  "ok"

proc evalWhite(st: State): int =
  ## Media simples das redes, centipeoes do ponto de vista das brancas.
  ## Acessa as redes por indice, sem copiar: no alvo JS, copiar um Net
  ## copiaria os 393 mil ternarios junto e mataria a velocidade.
  var total = 0.0
  for ni in 0 ..< nets.len:
    var acc: array[H, int]
    for sq in 0 ..< 64:
      let p = st.board[sq]
      if p == 0: continue
      let fi = (if p > 0: 0 else: 384) + (abs(p) - 1) * 64 + sq
      let base = fi * H
      for k in 0 ..< H: acc[k] += nets[ni].t1[base + k]
    var s = nets[ni].b2
    for k in 0 ..< H:
      let a = clamp(acc[k], -32, 32)
      s += nets[ni].contrib[k * 65 + a + 32]
    total += s * YScale
  int(total / float(nets.len))

# ---------------------------------------------------------------- busca
proc orderMoves(st: State, moves: var seq[Move]) =
  ## Capturas primeiro, vitima mais valiosa antes (MVV-LVA simples).
  const val = [0, 100, 320, 330, 500, 900, 20000]
  proc score(m: Move): int =
    let vitima = abs(st.board[m.toSq])
    if vitima > 0: val[vitima] * 10 - val[abs(st.board[m.fromSq])] div 10
    elif m.promo != 0: val[m.promo]
    else: 0
  for i in 1 ..< moves.len:
    let m = moves[i]
    let sm = score(m)
    var j = i - 1
    while j >= 0 and score(moves[j]) < sm:
      moves[j + 1] = moves[j]
      dec j
    moves[j + 1] = m

var nosBusca = 0

proc quiesce(st: State, alphaIn, beta: int, ply: int): int =
  inc nosBusca
  let stand = if st.white: evalWhite(st) else: -evalWhite(st)
  if ply >= 12: return stand
  var alpha = alphaIn
  if stand >= beta: return stand
  if stand > alpha: alpha = stand
  var moves = legalMoves(st, capturesOnly = true)
  orderMoves(st, moves)
  for m in moves:
    let sc = -quiesce(makeMove(st, m), -beta, -alpha, ply + 1)
    if sc >= beta: return sc
    if sc > alpha: alpha = sc
  alpha

proc search(st: State, depth, alphaIn, beta, ply: int): int =
  inc nosBusca
  if nosBusca > 6000:
    return if st.white: evalWhite(st) else: -evalWhite(st)
  if depth <= 0:
    return quiesce(st, alphaIn, beta, ply)
  var moves = legalMoves(st)
  if moves.len == 0:
    if inCheck(st, st.white): return -MateScore + ply
    return 0
  orderMoves(st, moves)
  var alpha = alphaIn
  for m in moves:
    let sc = -search(makeMove(st, m), depth - 1, -beta, -alpha, ply + 1)
    if sc >= beta: return sc
    if sc > alpha: alpha = sc
  alpha

proc bestMove(st: State, depth: int): Move =
  nosBusca = 0
  var moves = legalMoves(st)
  orderMoves(st, moves)
  var alpha = -MateScore - 1
  result = moves[0]
  for m in moves:
    let sc = -search(makeMove(st, m), depth - 1, -MateScore - 1,
                     -alpha, 1)
    if sc > alpha:
      alpha = sc
      result = m

# ------------------------------------------------------- interface pagina
proc iniciar(pesosBase64: cstring): cstring {.exportc.} =
  carregarPesos($pesosBase64).cstring

proc novoJogo(): cstring {.exportc.} =
  pos = parseFen(StartFen)
  pilhaDesfazer = @[]
  visitaBrancas = true
  toFen(pos).cstring

proc comecarComo(brancas: int): cstring {.exportc.} =
  ## Novo jogo escolhendo a cor da visita: 1 = brancas (comeca),
  ## 0 = pretas (a IA comeca). Retorna "resposta|cp|fen|estado";
  ## resposta vazia quando a visita comeca.
  pos = parseFen(StartFen)
  pilhaDesfazer = @[]
  visitaBrancas = brancas != 0
  if visitaBrancas:
    return ("|" & $evalWhite(pos) & "|" & toFen(pos) & "|jogando").cstring
  let resposta = bestMove(pos, 2)
  pos = makeMove(pos, resposta)
  (moveToUci(resposta) & "|" & $evalWhite(pos) & "|" & toFen(pos) &
   "|jogando").cstring

proc desfazer(): cstring {.exportc.} =
  ## Volta a posicao de antes do ultimo lance da visita (desfaz o par).
  if pilhaDesfazer.len == 0:
    return ("|" & $evalWhite(pos) & "|" & toFen(pos)).cstring
  pos = pilhaDesfazer[^1]
  pilhaDesfazer.setLen(pilhaDesfazer.len - 1)
  ("ok|" & $evalWhite(pos) & "|" & toFen(pos)).cstring

proc fenAtual(): cstring {.exportc.} =
  toFen(pos).cstring

proc avaliar(): int {.exportc.} =
  if not carregado: return 0
  evalWhite(pos)

proc lancesLegais(): cstring {.exportc.} =
  var uci: seq[string] = @[]
  for m in legalMoves(pos): uci.add moveToUci(m)
  uci.join(" ").cstring

proc estadoAtual(visitaBrancas: bool): string =
  let moves = legalMoves(pos)
  if moves.len > 0: return "jogando"
  if inCheck(pos, pos.white):
    # quem esta em mate e quem tem a vez
    if pos.white == visitaBrancas: return "mate-ia"
    return "mate-visita"
  "empate"

proc jogar(uci: cstring): cstring {.exportc.} =
  ## Visita joga da cor escolhida; a IA responde da outra.
  if not carregado:
    return "erro|0||jogando".cstring
  let alvo = $uci
  var achou = false
  for m in legalMoves(pos):
    if moveToUci(m) == alvo:
      pilhaDesfazer.add pos
      pos = makeMove(pos, m)
      achou = true
      break
  if not achou:
    return ("ilegal|" & $evalWhite(pos) & "|" & toFen(pos) &
            "|jogando").cstring
  var estado = estadoAtual(visitaBrancas)
  if estado != "jogando":
    return ("|" & $evalWhite(pos) & "|" & toFen(pos) & "|" &
            estado).cstring
  let resposta = bestMove(pos, 2)
  pos = makeMove(pos, resposta)
  estado = estadoAtual(visitaBrancas)
  (moveToUci(resposta) & "|" & $evalWhite(pos) & "|" & toFen(pos) &
   "|" & estado).cstring

when not defined(js):
  # Bancada nativa: prova de que a mesma fonte avalia e joga legal.
  import std/os
  proc encodeBase64(data: string): string =
    const abc = "ABCDEFGHIJKLMNOPQRSTUVWXYZ" &
                "abcdefghijklmnopqrstuvwxyz0123456789+/"
    var i = 0
    while i < data.len:
      let b0 = ord(data[i])
      let b1 = if i + 1 < data.len: ord(data[i + 1]) else: 0
      let b2 = if i + 2 < data.len: ord(data[i + 2]) else: 0
      result.add abc[b0 div 4]
      result.add abc[(b0 mod 4) * 16 + b1 div 16]
      result.add if i + 1 < data.len: abc[(b1 mod 16) * 4 + b2 div 64]
                 else: '='
      result.add if i + 2 < data.len: abc[b2 mod 64] else: '='
      i += 3
  let caminho = if paramCount() >= 1: paramStr(1)
                else: "pesos_4xG512.bin"
  echo "iniciar: ", carregarPesos(encodeBase64(readFile(caminho)))
  echo "redes: ", nets.len
  discard novoJogo()
  echo "fen: ", fenAtual()
  echo "avaliacao inicial (cp): ", avaliar()
  echo "legais: ", lancesLegais()
  echo "e2e4 -> ", jogar("e2e4".cstring)
  echo "g1f3 -> ", jogar("g1f3".cstring)
  echo "ilegal e2e5 -> ", jogar("e2e5".cstring)
