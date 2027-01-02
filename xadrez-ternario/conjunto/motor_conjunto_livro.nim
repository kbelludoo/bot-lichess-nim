## Fase 2 do experimento de xadrez ternario: motor nosso em Nim puro
## falando UCI + corredor de partidas contra Stockfish limitado.
##
## A calculadora de lances (regras completas: roque, en passant,
## subpromocao, mate, afogamento, 50 lances, tripla repeticao,
## material insuficiente) e a busca (negamax alfa-beta + quietude em
## capturas + ordenacao MVV-LVA) sao as mesmas para as juízas A
## (float), C (ternaria 128) e D (ternaria 512) da fase 1, carregando
## pesos_A.bin / pesos_C.bin / pesos_D.bin sem retreinar. O Stockfish
## e so oponente externo (processo separado, protocolo UCI); nenhum
## codigo dele entra aqui.
##
## Modos:
##   ./motor perft                      checagens de perft conhecidas
##   ./motor engine --juiza=C           motor UCI (pesos_C.bin ao lado)
##   ./motor partidas                   piloto + confrontos oficiais
## Reproduzir a fase 2 inteira: ./rodar-fase2.sh

import std/[algorithm, bitops, math, os, osproc, sequtils, strformat,
            sets, strutils, tables, times]
when defined(windows):
  import std/winlean
else:
  import std/posix

# ------------------------------------------------------------------ base
# Casa: 0=a1 ... 63=h8. Peca: +1..+6 brancas (P N B R Q K), -1..-6 pretas.
type
  Move = object
    fromSq, toSq: int16
    promo: int8          # 0 ou tipo da peca promovida (2..5)
  State = object
    board: array[64, int8]
    white: bool          # vez das brancas?
    castling: int8       # bits 1=WK 2=WQ 4=BK 8=BQ
    epSq: int8           # casa en passant ou -1
    halfmove: int16
    fullmove: int16
    wk, bk: int8         # casas dos reis (evita varrer o tabuleiro)
    occW, occB: uint64   # ocupacao por cor (geracao sem varrer 64 casas)
    hash: uint64         # Zobrist incremental (TT + repeticao na busca)
  MoveList = object
    moves: array[256, Move]
    len: int

const
  PieceVal: array[7, int] = [0, 100, 320, 330, 500, 900, 20000]
  KnightD: array[8, (int, int)] = [(1, 2), (2, 1), (2, -1), (1, -2),
                                    (-1, -2), (-2, -1), (-2, 1), (-1, 2)]
  KingD: array[8, (int, int)] = [(1, 0), (1, 1), (0, 1), (-1, 1),
                                  (-1, 0), (-1, -1), (0, -1), (1, -1)]
  BishopD: array[4, (int, int)] = [(1, 1), (1, -1), (-1, 1), (-1, -1)]
  RookD: array[4, (int, int)] = [(1, 0), (-1, 0), (0, 1), (0, -1)]
  MateScore = 100000
  StartFen = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"

# Zobrist deterministico (semente fixa): TT, repeticao e hash incremental
var ZPiece: array[13, array[64, uint64]]
var ZStm: uint64
var ZCastle: array[16, uint64]
var ZEp: array[8, uint64]
block:
  var x = 0x9E3779B97F4A7C15'u64
  proc rnd(): uint64 =
    x = x xor (x shr 12); x = x xor (x shl 25); x = x xor (x shr 27)
    x * 0x2545F4914F6CDD1D'u64
  for i in 0 ..< 13:
    for sq in 0 ..< 64: ZPiece[i][sq] = rnd()
  ZStm = rnd()
  for i in 0 ..< 16: ZCastle[i] = rnd()
  for i in 0 ..< 8: ZEp[i] = rnd()

proc zobrist(st: State): uint64 =
  for sq in 0 ..< 64:
    let p = st.board[sq]
    if p != 0: result = result xor ZPiece[int(p) + 6][sq]
  if st.white: result = result xor ZStm
  result = result xor ZCastle[int(st.castling)]
  if st.epSq >= 0: result = result xor ZEp[int(st.epSq) mod 8]

proc sqName(sq: int): string =
  result = $chr(ord('a') + sq mod 8) & $chr(ord('1') + sq div 8)

proc parseSq(s: string): int =
  (ord(s[1]) - ord('1')) * 8 + (ord(s[0]) - ord('a'))

proc moveToUci(m: Move): string =
  result = sqName(int(m.fromSq)) & sqName(int(m.toSq))
  if m.promo != 0:
    result.add "nbrq"[int(m.promo) - 2]

{.push checks: off, overflowChecks: off, boundChecks: off, rangeChecks: off, nilChecks: off, assertions: off.}
proc isAttacked(b: openArray[int8], sq: int, byWhite: bool): bool =
  let f = sq mod 8
  let r = sq div 8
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

proc kingSq(b: array[64, int8], white: bool): int =
  let k = if white: 6'i8 else: -6'i8
  for sq in 0 ..< 64:
    if b[sq] == k: return sq
  -1

proc inCheck(st: State, white: bool): bool =
  isAttacked(st.board, int(if white: st.wk else: st.bk), not white)

proc genPseudo(st: State, moves: var MoveList,
               capturesOnly = false) =
  ## Mesma ordem de sempre (casas crescentes); capturesOnly gera so
  ## capturas e promocoes, na mesma ordem relativa, para a quietude.
  moves.len = 0
  let b = st.board
  let white = st.white
  template addMove(fSq, tSq, pr, cap: untyped) =
    if not capturesOnly or cap:
      moves.moves[moves.len] = Move(fromSq: int16(fSq),
                                    toSq: int16(tSq),
                                    promo: int8(pr))
      inc moves.len
  var occ = if white: st.occW else: st.occB
  while occ != 0:
    let sq = countTrailingZeroBits(occ)
    occ = occ and (occ - 1)
    let p = b[sq]
    let f = sq mod 8; let r = sq div 8
    let t = abs(p)
    template tryAdd(nf, nr: int) =
      if nf >= 0 and nf < 8 and nr >= 0 and nr < 8:
        let q = b[nr * 8 + nf]
        if q == 0 or ((q > 0) != white and abs(q) != 6):
          addMove(sq, nr * 8 + nf, 0, q != 0)
    case t
    of 1: # peao, com en passant e subpromocao
      let dir = if white: 1 else: -1
      let startRank = if white: 1 else: 6
      let promoRank = if white: 7 else: 0
      let r1 = r + dir
      if r1 >= 0 and r1 < 8 and b[r1 * 8 + f] == 0:
        if r1 == promoRank:
          for pr in [5'i8, 4, 3, 2]:
            addMove(sq, r1 * 8 + f, pr, true)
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
              for pr in [5'i8, 4, 3, 2]:
                addMove(sq, toSq, pr, true)
            else:
              addMove(sq, toSq, 0, true)
    of 2:
      for (df, dr) in KnightD: tryAdd(f + df, r + dr)
    of 6:
      for (df, dr) in KingD: tryAdd(f + df, r + dr)
      # roque: direito, casas vazias, rei nao em xeque nem passa por xeque
      let home = if white: 4 else: 60
      if sq == home and not inCheck(st, white):
        let kBit = if white: 1 else: 4
        let qBit = if white: 2 else: 8
        let rook = if white: 4'i8 else: -4'i8
        if (int(st.castling) and kBit) != 0 and b[home + 3] == rook and
           b[home + 1] == 0 and b[home + 2] == 0 and
           not isAttacked(b, home + 1, not white) and
           not isAttacked(b, home + 2, not white):
          addMove(sq, home + 2, 0, false)
        if (int(st.castling) and qBit) != 0 and b[home - 4] == rook and
           b[home - 1] == 0 and b[home - 2] == 0 and b[home - 3] == 0 and
           not isAttacked(b, home - 1, not white) and
           not isAttacked(b, home - 2, not white):
          addMove(sq, home - 2, 0, false)
    of 3, 4, 5:
      # sem alocar seq de direcoes: bispo 0..3, torre 4..7, dama 0..7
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
  # roque: rei anda 2 casas, torre acompanha
  if abs(st.board[m.fromSq]) == 6 and abs(m.toSq - m.fromSq) == 2:
    if m.toSq > m.fromSq: # lado do rei
      result.board[m.fromSq + 1] = result.board[m.fromSq + 3]
      result.board[m.fromSq + 3] = 0
    else:                 # lado da dama
      result.board[m.fromSq - 1] = result.board[m.fromSq - 4]
      result.board[m.fromSq - 4] = 0
  # direitos de roque
  if st.board[m.fromSq] == 6: result.castling = int8(int(result.castling) and not 3)
  if st.board[m.fromSq] == -6: result.castling = int8(int(result.castling) and not 12)
  for (sq, bit) in [(7, 1), (0, 2), (63, 4), (56, 8)]:
    if m.fromSq == sq or m.toSq == sq:
      result.castling = int8(int(result.castling) and not bit)
  # en passant so no avanco duplo
  result.epSq = -1
  if abs(st.board[m.fromSq]) == 1 and abs(m.toSq - m.fromSq) == 16:
    result.epSq = int8((int(m.fromSq) + int(m.toSq)) div 2)
  if abs(st.board[m.fromSq]) == 1 or captured != 0 or isEp:
    result.halfmove = 0
  else:
    result.halfmove = st.halfmove + 1
  if not st.white: result.fullmove = st.fullmove + 1
  # hash incremental
  var h = st.hash xor ZStm xor ZCastle[int(st.castling)] xor
          ZCastle[int(result.castling)]
  if st.epSq >= 0: h = h xor ZEp[int(st.epSq) mod 8]
  if result.epSq >= 0: h = h xor ZEp[int(result.epSq) mod 8]
  h = h xor ZPiece[int(st.board[m.fromSq]) + 6][m.fromSq]
  if captured != 0:
    h = h xor ZPiece[int(captured) + 6][m.toSq]
  if isEp:
    let capSq = if st.board[m.fromSq] > 0: m.toSq - 8 else: m.toSq + 8
    h = h xor ZPiece[int(st.board[capSq]) + 6][capSq]
  h = h xor ZPiece[int(p) + 6][m.toSq]
  if abs(st.board[m.fromSq]) == 6 and abs(m.toSq - m.fromSq) == 2:
    let rook = if st.board[m.fromSq] > 0: 4'i8 else: -4'i8
    if m.toSq > m.fromSq:
      h = h xor ZPiece[int(rook) + 6][m.fromSq + 3] xor
          ZPiece[int(rook) + 6][m.fromSq + 1]
    else:
      h = h xor ZPiece[int(rook) + 6][m.fromSq - 4] xor
          ZPiece[int(rook) + 6][m.fromSq - 1]
  result.hash = h
  result.white = not st.white
  if st.board[m.fromSq] == 6: result.wk = int8(m.toSq)
  elif st.board[m.fromSq] == -6: result.bk = int8(m.toSq)
  # ocupacao por cor acompanha o lance
  let fromBit = 1'u64 shl int(m.fromSq)
  let toBit = 1'u64 shl int(m.toSq)
  if st.white:
    result.occW = (st.occW and not fromBit) or toBit
    if captured != 0: result.occB = st.occB and not toBit
    elif isEp:
      result.occB = st.occB and not (1'u64 shl (int(m.toSq) - 8))
    if abs(st.board[m.fromSq]) == 6 and
       abs(int(m.toSq) - int(m.fromSq)) == 2:
      if m.toSq > m.fromSq:
        result.occW = (result.occW and not (1'u64 shl (int(m.fromSq) + 3))) or
                      (1'u64 shl (int(m.fromSq) + 1))
      else:
        result.occW = (result.occW and not (1'u64 shl (int(m.fromSq) - 4))) or
                      (1'u64 shl (int(m.fromSq) - 1))
  else:
    result.occB = (st.occB and not fromBit) or toBit
    if captured != 0: result.occW = st.occW and not toBit
    elif isEp:
      result.occW = st.occW and not (1'u64 shl (int(m.toSq) + 8))
    if abs(st.board[m.fromSq]) == 6 and
       abs(int(m.toSq) - int(m.fromSq)) == 2:
      if m.toSq > m.fromSq:
        result.occB = (result.occB and not (1'u64 shl (int(m.fromSq) + 3))) or
                      (1'u64 shl (int(m.fromSq) + 1))
      else:
        result.occB = (result.occB and not (1'u64 shl (int(m.fromSq) - 4))) or
                      (1'u64 shl (int(m.fromSq) - 1))

proc isLegalAfter(st: State, m: Move): bool =
  ## Depois do lance, o proprio rei nao pode estar em xeque.
  let ns = makeMove(st, m)
  not isAttacked(ns.board, int(if st.white: ns.wk else: ns.bk),
                 not st.white)

proc genPseudoSeq(st: State, moves: var seq[Move]) =
  ## Compatibilidade para bancada/micro: caminho quente usa MoveList.
  var list: MoveList
  genPseudo(st, list)
  moves.setLen(0)
  for i in 0 ..< list.len: moves.add list.moves[i]

proc legalMoves(st: State): seq[Move] =
  var pseudo: MoveList
  genPseudo(st, pseudo)
  result = @[]
  for i in 0 ..< pseudo.len:
    let m = pseudo.moves[i]
    if isLegalAfter(st, m): result.add m

proc perft(st: State, depth: int): int64 =
  if depth == 0: return 1
  var pseudo: MoveList
  genPseudo(st, pseudo)
  for i in 0 ..< pseudo.len:
    let m = pseudo.moves[i]
    if isLegalAfter(st, m):
      result += perft(makeMove(st, m), depth - 1)

proc insufficientMaterial(st: State): bool =
  var minors = 0
  var bishopColor = -1
  var hasKnight = false
  for sq in 0 ..< 64:
    let p = st.board[sq]
    if p == 0 or abs(p) == 6: continue
    case abs(p)
    of 2:
      inc minors
      hasKnight = true
    of 3:
      inc minors
      let c = (sq mod 8 + sq div 8) mod 2
      if bishopColor < 0: bishopColor = c
      elif c != bishopColor: bishopColor = 2
    else:
      return false
  if minors <= 1: return true
  # so bispos, todos na mesma cor de casa: ninguem da mate
  not hasKnight and bishopColor != 2

{.pop.}

proc positionKey(st: State): string =
  result = newString(67)
  for sq in 0 ..< 64: result[sq] = chr(int(st.board[sq]) + 8)
  result[64] = if st.white: 'w' else: 'b'
  result[65] = chr(int(st.castling))
  result[66] = chr(int(st.epSq) + 1)

# ------------------------------------------------------------------- FEN
proc parseFen(fen: string): State =
  let parts = fen.splitWhitespace()
  doAssert parts.len >= 4, "FEN incompleta: " & fen
  result.epSq = -1
  result.fullmove = 1
  var rank = 7
  var file = 0
  for ch in parts[0]:
    if ch == '/':
      dec rank; file = 0
    elif ch in '1' .. '8':
      file += ord(ch) - ord('0')
    else:
      let t = case ch.toLowerAscii
              of 'p': 1'i8
              of 'n': 2'i8
              of 'b': 3'i8
              of 'r': 4'i8
              of 'q': 5'i8
              of 'k': 6'i8
              else: raise newException(ValueError, "peca invalida: " & ch)
      result.board[rank * 8 + file] = if ch.isUpperAscii: t else: -t
      if ch.isUpperAscii:
        result.occW = result.occW or (1'u64 shl (rank * 8 + file))
      else:
        result.occB = result.occB or (1'u64 shl (rank * 8 + file))
      if t == 6:
        if ch.isUpperAscii: result.wk = int8(rank * 8 + file)
        else: result.bk = int8(rank * 8 + file)
      inc file
  result.white = parts[1] == "w"
  result.castling = 0
  if 'K' in parts[2]: result.castling = int8(int(result.castling) or 1)
  if 'Q' in parts[2]: result.castling = int8(int(result.castling) or 2)
  if 'k' in parts[2]: result.castling = int8(int(result.castling) or 4)
  if 'q' in parts[2]: result.castling = int8(int(result.castling) or 8)
  if parts[3] != "-": result.epSq = int8(parseSq(parts[3]))
  if parts.len >= 5: result.halfmove = int16(parseInt(parts[4]))
  if parts.len >= 6: result.fullmove = int16(parseInt(parts[5]))
  result.hash = zobrist(result)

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
        let ch = "pnbrqk"[int(abs(p)) - 1]
        row.add if p > 0: ch.toUpperAscii else: ch
    if empty > 0: row.add $empty
    rows.add row
  var castStr = ""
  if (int(st.castling) and 1) != 0: castStr.add 'K'
  if (int(st.castling) and 2) != 0: castStr.add 'Q'
  if (int(st.castling) and 4) != 0: castStr.add 'k'
  if (int(st.castling) and 8) != 0: castStr.add 'q'
  if castStr.len == 0: castStr = "-"
  let ep = if st.epSq >= 0: sqName(int(st.epSq)) else: "-"
  rows.join("/") & (if st.white: " w " else: " b ") & castStr & " " & ep &
    " " & $st.halfmove & " " & $st.fullmove

proc findLegal(st: State, uci: string): Move =
  ## Casa o lance UCI com um lance legal; levanta se nao existir.
  for m in legalMoves(st):
    if moveToUci(m) == uci: return m
  raise newException(ValueError, "lance ilegal: " & uci &
                     " em " & toFen(st))

# ------------------------------------------------- juízas da fase 1
# Formato pesos_X.bin: "XDT1", H int32, kind int32 (0 float, 1 ternario
# escala de camada, 2 ternario escala por unidade), depois os floats e
# os ternarios empacotados 5/byte. Entrada 768 = 12 pecas x 64 casas
# (brancas 0..383, pretas 384..767), saida nota em centipeoes do ponto
# de vista das brancas. Sem retreinar: so carrega e avalia.
const Nin = 768
const YScale = 500.0'f32

proc fastTanh(x: float32): float32 {.inline.} =
  let c = clamp(x, -4.0'f32, 4.0'f32)
  let x2 = c * c
  let x4 = x2 * x2
  let x6 = x4 * x2
  c * (135135.0'f32 + 17325.0'f32 * x2 + 378.0'f32 * x4 + x6) /
    (135135.0'f32 + 62370.0'f32 * x2 + 3150.0'f32 * x4 + 28.0'f32 * x6)

type Net = object
  kind: int            # 0 float, 1/2 ternario
  H: int
  w1, w2: seq[float32]         # float
  t1, t2: seq[int8]            # ternario
  s1, s2: seq[float32]         # escalas (ternario)
  b1: seq[float32]
  b2: float32
  contrib: seq[float32]  # ternario: contrib[k*65 + acc+32], exato

proc unpackTernary(packed: openArray[uint8], n: int): seq[int8] =
  result = newSeq[int8](n)
  for i in 0 ..< n:
    result[i] = int8(int(packed[i div 5]) div [1, 3, 9, 27, 81][i mod 5] mod 3 - 1)

proc loadNetAt(data: string, off: var int, path: string): Net =
  ## Le uma rede XDT1 a partir de off; arquivo do conjunto traz
  ## varias redes concatenadas, uma atras da outra.
  doAssert off + 12 <= data.len and data[off .. off + 3] == "XDT1",
    "pesos invalidos: " & path
  var o = off + 4
  proc rdI32(): int32 =
    copyMem(addr result, unsafeAddr data[o], 4); o += 4
  proc rdF32(): float32 =
    copyMem(addr result, unsafeAddr data[o], 4); o += 4
  proc rdF32Seq(n: int): seq[float32] =
    result = newSeq[float32](n)
    copyMem(addr result[0], unsafeAddr data[o], n * 4); o += n * 4
  result.H = int(rdI32())
  result.kind = int(rdI32())
  let H = result.H
  if result.kind == 0:
    result.w1 = rdF32Seq(Nin * H)
    result.w2 = rdF32Seq(H)
    result.b1 = rdF32Seq(H)
    result.b2 = rdF32()
  else:
    if result.kind == 1:
      let a = rdF32(); let b = rdF32()
      result.s1 = newSeqWith(H, a)
      result.s2 = newSeqWith(H, b)
    else:
      result.s1 = rdF32Seq(H)
      result.s2 = rdF32Seq(H)
    result.b1 = rdF32Seq(H)
    result.b2 = rdF32()
    let n1 = Nin * H
    let p1len = (n1 + 4) div 5
    var p1 = newSeq[uint8](p1len)
    copyMem(addr p1[0], unsafeAddr data[o], p1len); o += p1len
    result.t1 = unpackTernary(p1, n1)
    let p2len = (H + 4) div 5
    var p2 = newSeq[uint8](p2len)
    copyMem(addr p2[0], unsafeAddr data[o], p2len); o += p2len
    result.t2 = unpackTernary(p2, H)
    # Tabela de contribuicao: acc[k] e soma de ate 32 ternarios, logo
    # fica em [-32, 32]. Cada entrada repete a MESMA conta float da
    # avaliacao cheia (t2*s2*tanh(s1*acc+b1)), entao a nota nao muda
    # nem no ultimo bit; so some o tanh do caminho quente.
    result.contrib = newSeq[float32](H * 65)
    for k in 0 ..< H:
      for a in -32 .. 32:
        let h = fastTanh(result.s1[k] * float32(a) + result.b1[k])
        result.contrib[k * 65 + a + 32] =
          float32(result.t2[k]) * result.s2[k] * h
  off = o

proc loadNet(path: string): Net =
  let data = readFile(path)
  var off = 0
  result = loadNetAt(data, off, path)
  doAssert off == data.len, "tamanho inesperado em " & path

proc loadNets(path: string): seq[Net] =
  ## Conjunto: 1 a 4 redes XDT1 concatenadas no mesmo arquivo.
  let data = readFile(path)
  var off = 0
  while off < data.len:
    result.add loadNetAt(data, off, path)
  doAssert result.len >= 1 and result.len <= 4,
    "conjunto fora de 1..4 redes: " & path
  for net in result:
    doAssert net.kind != 0 and net.H <= 512,
      "conjunto pede rede ternaria de ate 512 neuronios"

{.push checks: off, overflowChecks: off.}
proc evalWhite(net: var Net, st: State): int =
  ## Nota em centipeoes, positivo = brancas melhor (como a professora).
  let H = net.H
  if net.kind == 0:
    var h: array[4096, float32]
    for k in 0 ..< H: h[k] = net.b1[k]
    for sq in 0 ..< 64:
      let p = st.board[sq]
      if p == 0: continue
      let fi = (if p > 0: 0 else: 384) + (int(abs(p)) - 1) * 64 + sq
      let base = fi * H
      for k in 0 ..< H: h[k] += net.w1[base + k]
    var s = net.b2
    for k in 0 ..< H: s += net.w2[k] * fastTanh(h[k])
    int(s * YScale)
  else:
    var acc: array[4096, int16]
    for k in 0 ..< H: acc[k] = 0
    for sq in 0 ..< 64:
      let p = st.board[sq]
      if p == 0: continue
      let fi = (if p > 0: 0 else: 384) + (int(abs(p)) - 1) * 64 + sq
      let base = fi * H
      for k in 0 ..< H: acc[k] += int16(net.t1[base + k])
    var s = net.b2
    for k in 0 ..< H:
      let h = fastTanh(net.s1[k] * float32(acc[k]) + net.b1[k])
      s += float32(net.t2[k]) * net.s2[k] * h
    int(s * YScale)
{.pop.}

# ------------------------------------------- acumulador incremental
# Estilo NNUE: acc[k] = soma dos ternarios das pecas no tabuleiro.
# Lance muda 2 a 4 pecas, entao o filho herda o acc do pai e so
# soma/subtrai as linhas que mudaram (2-4 x H) em vez de remontar
# tudo (pecas x H). Nota identica a avaliacao cheia, provado no
# teste de igualdade da bancada.
{.push checks: off, overflowChecks: off.}
proc featIdx(p: int8, sq: int): int {.inline.} =
  (if p > 0: 0 else: 384) + (int(abs(p)) - 1) * 64 + sq

proc computeAcc(net: var Net, st: State, acc: var openArray[int16]) =
  let H = net.H
  for k in 0 ..< H: acc[k] = 0
  for sq in 0 ..< 64:
    let p = st.board[sq]
    if p == 0: continue
    let base = featIdx(p, sq) * H
    for k in 0 ..< H: acc[k] += int16(net.t1[base + k])

proc evalFromAccF(net: var Net, acc: openArray[int16]): float32 {.inline.} =
  var s = net.b2
  for k in 0 ..< net.H:
    s += net.contrib[k * 65 + int(acc[k]) + 32]
  s * YScale

proc evalFromAcc(net: var Net, acc: openArray[int16]): int {.inline.} =
  int(evalFromAccF(net, acc))

proc accAddRow(net: var Net, acc: var openArray[int16], fi: int,
               sign: int) {.inline.} =
  let H = net.H
  let base = fi * H
  if sign > 0:
    for k in 0 ..< H: acc[k] += int16(net.t1[base + k])
  else:
    for k in 0 ..< H: acc[k] -= int16(net.t1[base + k])

proc accDelta(net: var Net, parent: openArray[int16],
              child: var openArray[int16], st: State, m: Move) =
  ## child = parent com o lance m aplicado (mesmas pecas que o
  ## makeMove mexe: origem, captura, en passant, promocao, roque).
  copyMem(addr child[0], unsafeAddr parent[0], net.H * 2)
  let p = st.board[m.fromSq]
  let captured = st.board[m.toSq]
  accAddRow(net, child, featIdx(p, int(m.fromSq)), -1)
  if captured != 0:
    accAddRow(net, child, featIdx(captured, int(m.toSq)), -1)
  elif abs(p) == 1 and int(m.toSq) == int(st.epSq) and
       (int(m.fromSq) mod 8) != (int(m.toSq) mod 8):
    let capSq = if p > 0: int(m.toSq) - 8 else: int(m.toSq) + 8
    accAddRow(net, child, featIdx(st.board[capSq], capSq), -1)
  let placed = if m.promo != 0:
                 (if p > 0: m.promo else: -m.promo)
               else: p
  accAddRow(net, child, featIdx(placed, int(m.toSq)), 1)
  if abs(p) == 6 and abs(int(m.toSq) - int(m.fromSq)) == 2:
    let rook = if p > 0: 4'i8 else: -4'i8
    if m.toSq > m.fromSq:
      accAddRow(net, child, featIdx(rook, int(m.fromSq) + 3), -1)
      accAddRow(net, child, featIdx(rook, int(m.fromSq) + 1), 1)
    else:
      accAddRow(net, child, featIdx(rook, int(m.fromSq) - 4), -1)
      accAddRow(net, child, featIdx(rook, int(m.fromSq) - 1), 1)
{.pop.}

# ----------------------------------------------------------------- busca
type
  TTEntry = object
    key: uint64
    score: int32
    movePacked: int32    # fromSq | toSq<<6 | promo<<12
    depth: int8
    flag: int8           # 0 exato, 1 limite inferior, 2 limite superior
  Searcher = object
    nets: seq[Net]  # conjunto: media das notas
    nodes: int
    nodeLimit: int
    deadline: float  # epochTime limite; 0 = sem guarda de relogio
    stop: bool
    history: seq[uint64] # hashes das posicoes ja jogadas na partida
    path: seq[uint64]    # hashes no caminho atual da busca
    tt: seq[TTEntry]
    ttMask: uint64
    killers: array[128, array[2, Move]]
    histScore: array[64, array[64, int]]
    counter: array[64, array[64, Move]]  # countermove por lance anterior
    accStack: array[160, array[4, array[512, int16]]]  # acc por ply e rede
    accDirty: array[160, bool]   # delta pendente neste ply
    deltaMove: array[160, Move]  # lance que gerou o ply (fromSq -1 = nulo)
    deltaState: array[160, State]  # posicao pai do ply
    historySorted: seq[uint64]   # historico ordenado p/ busca binaria

proc checkStop(s: var Searcher) {.inline.} =
  ## Guarda de relogio: mira o limite de nos, mas para no prazo
  ## (bullet nao pode perder por tempo). Checa a cada 1024 nos.
  if s.nodes >= s.nodeLimit: s.stop = true
  elif s.deadline > 0 and (s.nodes and 1023) == 0 and
      epochTime() >= s.deadline: s.stop = true

proc ensureAcc(s: var Searcher, ply: int) =
  ## Aplica os deltas pendentes ate este ply. No que corta na TT ou
  ## por empate nunca avalia, entao nunca paga o delta.
  if ply <= 0 or ply >= 160 or not s.accDirty[ply]: return
  ensureAcc(s, ply - 1)
  for i in 0 ..< s.nets.len:
    if s.deltaMove[ply].fromSq < 0:
      copyMem(addr s.accStack[ply][i][0],
              addr s.accStack[ply - 1][i][0], s.nets[i].H * 2)
    else:
      accDelta(s.nets[i], s.accStack[ply - 1][i],
               s.accStack[ply][i], s.deltaState[ply],
               s.deltaMove[ply])
  s.accDirty[ply] = false

proc markDelta(s: var Searcher, ply: int, st: State, m: Move) {.inline.} =
  if s.nets[0].kind != 0 and ply < 160:
    s.deltaState[ply] = st
    s.deltaMove[ply] = m
    s.accDirty[ply] = true

proc evalStm(s: var Searcher, st: State, ply: int): int {.inline.} =
  ## Nota do ponto de vista de quem joga, pelo acumulador do ply
  ## (rede float, fora do caminho, cai na avaliacao cheia).
  let e = if s.nets[0].kind != 0 and ply < 160:
            ensureAcc(s, ply)
            var soma = 0.0'f32
            for i in 0 ..< s.nets.len:
              soma += evalFromAccF(s.nets[i], s.accStack[ply][i])
            int(soma / float32(s.nets.len))
          else:
            evalWhite(s.nets[0], st)
  if st.white: e else: -e

{.push checks: off, overflowChecks: off, boundChecks: off, rangeChecks: off, nilChecks: off, assertions: off.}
proc moveScore(st: State, m: Move): int =
  ## MVV-LVA: captura valiosa com peca barata primeiro; promocao bonus.
  let victim = st.board[m.toSq]
  if victim != 0:
    result = 100000 + 10 * PieceVal[int(abs(victim))] -
             PieceVal[int(abs(st.board[m.fromSq]))] div 10
  elif abs(st.board[m.fromSq]) == 1 and m.toSq == st.epSq:
    result = 100000 + 10 * 100 - 10
  if m.promo != 0:
    result += 90000 + PieceVal[int(m.promo)]

type MovePicker = object
  ## Seletor preguicoso: pontua todos, entrega um a um do maior
  ## para o menor, empate pela ordem original (mesma ordem da
  ## ordenacao estavel antiga), sem ordenar o que o corte descarta
  ## e sem alocar nada.
  list: MoveList
  scores: array[256, int]
  used: array[256, bool]
  left: int

proc initPicker(s: var Searcher, st: State, list: MoveList, ply: int,
                ttMove: Move, onlyCaptures = false,
                prevMove = Move(fromSq: -1, toSq: -1, promo: 0)):
    MovePicker =
  result.list = list
  for i in 0 ..< list.len:
    let m = list.moves[i]
    if onlyCaptures and st.board[m.toSq] == 0 and m.promo == 0 and
       not (abs(st.board[m.fromSq]) == 1 and int(m.toSq) == int(st.epSq)):
      result.used[i] = true
      continue
    var sc = moveScore(st, m)
    if m == ttMove:
      sc += 1000000
    elif sc == 0 and ply < 128:
      if m == s.killers[ply][0]: sc = 90000
      elif m == s.killers[ply][1]: sc = 80000
      elif prevMove.fromSq >= 0 and
           m == s.counter[prevMove.fromSq][prevMove.toSq]: sc = 75000
      else: sc = clamp(s.histScore[m.fromSq][m.toSq], -70000, 70000)
    result.scores[i] = sc
    inc result.left

proc next(p: var MovePicker): Move {.inline.} =
  var bestI = -1
  var bestSc = low(int)
  for i in 0 ..< p.list.len:
    if not p.used[i] and p.scores[i] > bestSc:
      bestSc = p.scores[i]
      bestI = i
  p.used[bestI] = true
  dec p.left
  p.list.moves[bestI]

proc orderMoves(s: var Searcher, st: State, moves: var seq[Move], ply: int,
                ttMove: Move) =
  ## Compatibilidade (raiz/bancada): mesma ordem do seletor.
  var list: MoveList
  list.len = moves.len
  for i, m in moves: list.moves[i] = m
  var picker = initPicker(s, st, list, ply, ttMove)
  for i in 0 ..< moves.len: moves[i] = picker.next()

proc isCaptureMove(st: State, m: Move): bool =
  st.board[m.toSq] != 0 or
    (abs(st.board[m.fromSq]) == 1 and m.toSq == st.epSq)

proc hasLegalMove(st: State): bool =
  ## Existe algum lance legal? Varredura com saida no primeiro
  ## candidato legal (gerar todos os pseudo-lances em todo no de
  ## quietude derrubava o NPS); usado so onde uma poda/stand-pat
  ## devolveria nota sem enumerar lances, para nao pontuar
  ## afogamento como avaliacao estatica. Se a varredura nao achar
  ## nada, cai para a enumeracao completa (cobre roque como unico
  ## lance e posicoes com tudo cravado, casos raros).
  proc legal(st: State, m: Move): bool =
    let child = makeMove(st, m)
    not isAttacked(child.board,
                   int(if st.white: child.wk else: child.bk),
                   not st.white)
  for pass in 0 .. 1:
   for sq in 0 ..< 64:
    let p = st.board[sq]
    if p == 0 or (p > 0) != st.white: continue
    # peoes primeiro: avanco de peao e o lance legal mais comum
    if (pass == 0) != (abs(p) == 1): continue
    let f = sq mod 8
    let r = sq div 8
    case abs(p)
    of 1:  # peao: avanco, avanco duplo, capturas (incl. ep)
      let dir = if st.white: 8 else: -8
      let startRank = if st.white: 1 else: 6
      let promoRank = if st.white: 7 else: 0
      let one = sq + dir
      if one in 0 .. 63 and st.board[one] == 0:
        let promo = if one div 8 == promoRank: 5'i8 else: 0'i8
        if legal(st, Move(fromSq: int16(sq), toSq: int16(one),
                          promo: promo)): return true
        let two = sq + 2 * dir
        if r == startRank and st.board[two] == 0 and
           legal(st, Move(fromSq: int16(sq), toSq: int16(two),
                          promo: 0)): return true
      for df in [-1, 1]:
        let nf = f + df
        if nf < 0 or nf > 7: continue
        let to = sq + dir + df
        if to < 0 or to > 63: continue
        let t = st.board[to]
        if (t != 0 and (t > 0) != st.white) or to == int(st.epSq):
          let promo = if to div 8 == promoRank: 5'i8 else: 0'i8
          if legal(st, Move(fromSq: int16(sq), toSq: int16(to),
                            promo: promo)): return true
    of 2, 6:  # cavalo e rei: saltos
      let offs = if abs(p) == 2:
                   [(1, 2), (2, 1), (-1, 2), (-2, 1), (1, -2),
                    (2, -1), (-1, -2), (-2, -1)]
                 else:
                   [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1),
                    (1, -1), (-1, 1), (-1, -1)]
      for (df, dr) in offs:
        let nf = f + df
        let nr = r + dr
        if nf < 0 or nf > 7 or nr < 0 or nr > 7: continue
        let to = nr * 8 + nf
        let t = st.board[to]
        if t != 0 and (t > 0) == st.white: continue
        if legal(st, Move(fromSq: int16(sq), toSq: int16(to),
                          promo: 0)): return true
    else:  # deslizantes
      for (df, dr) in [(1, 1), (1, -1), (-1, 1), (-1, -1),
                       (1, 0), (-1, 0), (0, 1), (0, -1)]:
        let diag = df != 0 and dr != 0
        if diag and abs(p) == 4: continue
        if not diag and abs(p) == 3: continue
        var nf = f + df
        var nr = r + dr
        while nf in 0 .. 7 and nr in 0 .. 7:
          let to = nr * 8 + nf
          let t = st.board[to]
          if t != 0 and (t > 0) == st.white: break
          if legal(st, Move(fromSq: int16(sq), toSq: int16(to),
                            promo: 0)): return true
          if t != 0: break
          nf += df
          nr += dr
  legalMoves(st).len > 0

proc isDrawish(s: var Searcher, st: State): bool =
  if st.halfmove >= 100: return true
  if insufficientMaterial(st): return true
  let key = st.hash
  if s.historySorted.len > 0:
    if binarySearch(s.historySorted, key) >= 0: return true
  elif key in s.history: return true
  for i in 0 ..< s.path.len - 1:
    if s.path[i] == key: return true
  false

proc qsearch(s: var Searcher, st: State, alphaIn, beta, ply: int): int
proc negamax(s: var Searcher, st: State, depthIn, alphaIn, betaIn,
             ply: int,
             prevMove = Move(fromSq: -1, toSq: -1, promo: 0)): int =
  inc s.nodes
  checkStop(s)
  if s.stop: return 0
  if ply >= 100: return evalStm(s, st, ply)  # teto: extensao de xeque nao recursa sem fim
  if ply > 0 and isDrawish(s, st): return 0
  var depth = depthIn
  if depth <= 0: return qsearch(s, st, alphaIn, betaIn, ply)
  var alpha = alphaIn
  var beta = betaIn
  let alphaOrig = alphaIn
  let checked = inCheck(st, st.white)
  if checked and ply > 0: inc depth  # extensao de xeque
  # tabela de transposicao
  let key = st.hash
  var ttMove = Move(fromSq: -1, toSq: -1, promo: 0)
  if s.tt.len > 0:
    let e = s.tt[int(key and s.ttMask)]
    if e.key == key and e.depth > 0:
      ttMove = Move(fromSq: int16(e.movePacked and 63),
                    toSq: int16((e.movePacked shr 6) and 63),
                    promo: int8((e.movePacked shr 12) and 7))
      if ply > 0 and int(e.depth) >= depth:
        var sc = int(e.score)
        if sc > MateScore - 1000: sc -= ply
        elif sc < -MateScore + 1000: sc += ply
        case e.flag
        of 0: return sc
        of 1:
          if sc > alpha: alpha = sc
        else:
          if sc < beta: beta = sc
        if alpha >= beta: return sc
  # reducao interna: sem lance da TT para ordenar, procura menos fundo
  if depth >= 4 and ply > 0 and ttMove.fromSq < 0 and not checked:
    dec depth
  let nonPv = beta - alpha == 1
  var staticEval = 0
  var haveStatic = false
  if not checked and ply > 0 and depth <= 3 and nonPv and
     beta < MateScore - 1000:
    staticEval = evalStm(s, st, ply)
    haveStatic = true
    # poda reversa de futilidade: posicao boa demais para este beta
    if staticEval - 90 * depth >= beta:
      # Limite positivo nao e lower bound valido de afogamento
      # (valor exato 0), mesmo com beta <= 0: confirma lance legal.
      if staticEval > 0 and not hasLegalMove(st): return 0
      return staticEval
    # razoring: posicao ruim demais, confirma na quietude
    if depth <= 2 and staticEval + 300 * depth < alpha:
      let sc = qsearch(s, st, alpha, beta, ply)
      if s.stop: return 0
      if sc < alpha: return sc
  # poda de lance nulo: se passar a vez ainda fica >= beta, corta
  if depth >= 3 and ply > 0 and not checked and beta < MateScore - 1000:
    var hasPiece = false
    var occ = if st.white: st.occW else: st.occB
    while occ != 0:
      let sq = countTrailingZeroBits(occ)
      occ = occ and (occ - 1)
      let t = abs(st.board[sq])
      if t != 1 and t != 6:
        hasPiece = true; break
    if hasPiece and (if haveStatic: staticEval
                     else: evalStm(s, st, ply)) >= beta:
      var nullSt = st
      nullSt.white = not st.white
      nullSt.epSq = -1
      inc nullSt.halfmove
      nullSt.hash = st.hash xor ZStm
      if st.epSq >= 0: nullSt.hash = nullSt.hash xor ZEp[int(st.epSq) mod 8]
      s.path.add st.hash
      markDelta(s, ply + 1, st, Move(fromSq: -1, toSq: -1, promo: 0))
      let r = 3 + depth div 4
      let sc = -negamax(s, nullSt, depth - 1 - r, -beta, -beta + 1,
                        ply + 1)
      s.path.setLen(s.path.len - 1)
      if s.stop: return 0
      if sc >= beta:
        let bound = if sc > MateScore - 1000: beta else: sc
        # Idem RFP: bound positivo nao vale para afogamento (0).
        if bound > 0 and not hasLegalMove(st): return 0
        return bound
  var list: MoveList
  genPseudo(st, list)
  var picker = initPicker(s, st, list, ply, ttMove, prevMove = prevMove)
  var legal = 0
  var best = -MateScore - 1
  var bestMove = Move(fromSq: -1, toSq: -1, promo: 0)
  var triedQuiets: array[64, Move]
  var nTriedQuiets = 0
  s.path.add st.hash
  while picker.left > 0:
    let m = picker.next()
    let child = makeMove(st, m)
    if isAttacked(child.board,
                  int(if st.white: child.wk else: child.bk),
                  not st.white):
      continue
    inc legal
    let quiet = not isCaptureMove(st, m) and m.promo == 0
    # futilidade: lance quieto tardio que nao alcanca alpha nem com
    # margem nao merece busca (so fora da PV e com lance ja provado)
    if quiet and legal > 1 and haveStatic and depth <= 2 and
       staticEval + 120 * depth <= alpha and
       alpha > -MateScore + 1000:
      continue
    markDelta(s, ply + 1, st, m)
    var score: int
    if legal == 1:
      score = -negamax(s, child, depth - 1, -beta, -alpha, ply + 1, m)
    else:
      # reducao de lances tardios quietos + janela nula (PVS);
      # historico bom reduz menos, historico ruim reduz mais
      var red = 0
      if depth >= 3 and quiet and not checked and legal >= 3:
        red = 1
        if legal >= 8: inc red
        if depth >= 6 and legal >= 14: inc red
        let hist = s.histScore[m.fromSq][m.toSq]
        if hist > 4000: dec red
        elif hist < -2000: inc red
        red = clamp(red, 0, depth - 2)
      score = -negamax(s, child, depth - 1 - red, -alpha - 1, -alpha,
                       ply + 1, m)
      if not s.stop and score > alpha and (red > 0 or score < beta):
        score = -negamax(s, child, depth - 1, -beta, -alpha, ply + 1, m)
    if quiet and nTriedQuiets < 64:
      triedQuiets[nTriedQuiets] = m
      inc nTriedQuiets
    if s.stop:
      s.path.setLen(s.path.len - 1)
      return 0
    if score > best:
      best = score
      bestMove = m
    if score > alpha: alpha = score
    if alpha >= beta:
      if quiet and ply < 128:
        if s.killers[ply][0] != m:
          s.killers[ply][1] = s.killers[ply][0]
          s.killers[ply][0] = m
        if prevMove.fromSq >= 0:
          s.counter[prevMove.fromSq][prevMove.toSq] = m
        # historico com gravidade (teto suave) e malus nos quietos
        # tentados antes do corte
        let bonus = min(depth * depth, 400)
        var h = s.histScore[m.fromSq][m.toSq]
        s.histScore[m.fromSq][m.toSq] =
          h + bonus - h * bonus div 16384
        for i in 0 ..< nTriedQuiets:
          let q = triedQuiets[i]
          if q == m: continue
          h = s.histScore[q.fromSq][q.toSq]
          s.histScore[q.fromSq][q.toSq] =
            h - bonus - h * bonus div 16384
      break
  s.path.setLen(s.path.len - 1)
  if legal == 0:
    if checked: return -MateScore + ply
    return 0
  if best == -MateScore - 1:
    # todos os lances alem do primeiro cairam na futilidade
    return alphaOrig
  if s.tt.len > 0 and not s.stop:
    var storeScore = best
    if storeScore > MateScore - 1000: storeScore += ply
    elif storeScore < -MateScore + 1000: storeScore -= ply
    let flag: int8 = if best <= alphaOrig: 2
                     elif best >= beta: 1
                     else: 0
    let idx = int(key and s.ttMask)
    if s.tt[idx].key != key or depth >= int(s.tt[idx].depth) - 2:
      s.tt[idx] = TTEntry(key: key, depth: int8(min(depth, 127)),
                          flag: flag, score: int32(storeScore),
                          movePacked: int32(bestMove.fromSq) or
                            (int32(bestMove.toSq) shl 6) or
                            (int32(bestMove.promo) shl 12))
  best

proc qsearch(s: var Searcher, st: State, alphaIn, beta, ply: int): int =
  inc s.nodes
  checkStop(s)
  if s.stop: return 0
  if ply >= 64: return evalStm(s, st, ply)
  let checked = inCheck(st, st.white)
  var alpha = alphaIn
  var best: int
  if checked:
    best = -MateScore - 1
  else:
    if ply > 0 and isDrawish(s, st): return 0
    best = evalStm(s, st, ply)
    if best >= beta:
      # Stand-pat positivo nao e lower bound valido de
      # afogamento (empate exato 0), mesmo com beta <= 0.
      # Bound <= 0 continua valido sem confirmar lance legal.
      if best > 0 and not hasLegalMove(st): return 0
      return best
    if best > alpha: alpha = best
  var list: MoveList
  genPseudo(st, list, capturesOnly = not checked)
  var picker = initPicker(s, st, list, ply,
                          Move(fromSq: -1, toSq: -1, promo: 0))
  var legal = 0
  s.path.add st.hash
  while picker.left > 0:
    let m = picker.next()
    # poda delta: captura que nem com margem alcanca alpha nao interessa
    if not checked and m.promo == 0:
      let victimVal = if st.board[m.toSq] != 0:
                        PieceVal[int(abs(st.board[m.toSq]))]
                      else: 100
      if best + victimVal + 200 < alpha: continue
    let child = makeMove(st, m)
    if isAttacked(child.board,
                  int(if st.white: child.wk else: child.bk),
                  not st.white):
      continue
    inc legal
    markDelta(s, ply + 1, st, m)
    let score = -qsearch(s, child, -beta, -alpha, ply + 1)
    if s.stop:
      s.path.setLen(s.path.len - 1)
      return 0
    if score > best: best = score
    if score > alpha: alpha = score
    if alpha >= beta: break
  s.path.setLen(s.path.len - 1)
  if legal == 0:
    if checked: return -MateScore + ply
    # nenhuma captura legal enumerada: pode ser afogamento (empate)
    # ou so lances quietos/poda delta; confirma antes do stand-pat
    if not hasLegalMove(st): return 0
  best

proc searchRoot(s: var Searcher, st: State, nodeLimit: int,
                deadline = 0.0):
    tuple[move: Move, score, depth, nodes: int] =
  ## Aprofundamento iterativo ate o limite de nos (ou o prazo, se
  ## houver guarda de relogio); vale a ultima profundidade completada.
  s.nodes = 0
  s.nodeLimit = nodeLimit
  s.deadline = deadline
  s.stop = false
  s.path = @[]
  if s.tt.len == 0: s.tt = newSeq[TTEntry](1 shl 18)
  s.ttMask = uint64(s.tt.len - 1)
  s.historySorted = s.history
  s.historySorted.sort()
  if s.nets[0].kind != 0:
    for i in 0 ..< s.nets.len:
      computeAcc(s.nets[i], st, s.accStack[0][i])
    s.accDirty[0] = false
  var moves = legalMoves(st)
  doAssert moves.len > 0, "sem lance legal na raiz"
  orderMoves(s, st, moves, 0, Move(fromSq: -1, toSq: -1, promo: 0))
  result.move = moves[0]
  result.score = evalStm(s, st, 0)
  var depth = 1
  while depth <= 64:
    var alpha = -MateScore - 1
    let beta = MateScore + 1
    var bestMove = moves[0]
    var bestScore = -MateScore - 1
    var scored: seq[(int, Move)] = @[]
    s.path = @[st.hash]
    var first = true
    for m in moves:
      let child = makeMove(st, m)
      markDelta(s, 1, st, m)
      var score: int
      if first:
        score = -negamax(s, child, depth - 1, -beta, -alpha, 1)
        first = false
      else:
        score = -negamax(s, child, depth - 1, -alpha - 1, -alpha, 1)
        if not s.stop and score > alpha:
          score = -negamax(s, child, depth - 1, -beta, -alpha, 1)
      if s.stop: break
      scored.add (score, m)
      if score > bestScore:
        bestScore = score
        bestMove = m
      if score > alpha: alpha = score
    if s.stop and depth > 1:
      break
    if scored.len > 0:
      result.move = bestMove
      result.score = bestScore
      result.depth = depth
      # proxima iteracao comeca pelos melhores desta
      scored.sort(proc(a, b: (int, Move)): int = cmp(b[0], a[0]))
      moves = @[]
      for (_, m) in scored: moves.add m
    if s.stop or s.nodes >= nodeLimit: break
    inc depth
  result.nodes = s.nodes

{.pop.}

# ------------------------------------------- livro dos mestres + cache
## Livro offline construido do explorador de mestres do Lichess
## (livro_mestres.nim): arquivo livro-mestres.mbvmdb ao lado do motor,
## indice pre-compilado, consulta local sem rede. Nenhuma consulta ao
## vivo em partida. Abertura/meio de jogo consulta o livro primeiro;
## fim de jogo pensa fundo e grava no cache companheiro
## melhores-jogadas.mbvmdb, que responde sem pensar quando a posicao
## repete. Cache com teto e limpeza dos registros fracos.
type
  LivroRec = object
    hash: uint64
    fromSq, toSq, promo, depth: uint8
    games, white, draws, black: uint32
    scorePermille: int32
  CacheRec = object
    hash: uint64
    fromSq, toSq, promo, phase: uint8
    score, depth, nodes: int32

proc chaveBanco(st: State): uint64 =
  ## Chave legada do livro dos mestres: o arquivo publicado foi
  ## construido cancelando o en passant, entao ela NAO muda aqui.
  result = st.hash
  if st.epSq >= 0: result = result xor ZEp[int(st.epSq) mod 8]

const CacheRulesRev = 1'u64
  ## Revisao das regras/busca que geram o cache de melhores jogadas.
  ## Subir quando uma correcao mudar a nota/lance esperado (ex.:
  ## terminal na fronteira), para nao reaproveitar registro obsoleto.

proc chaveCache(st: State, pesosFingerprint: uint64): uint64 =
  ## Chave propria do cache: hash completo (en passant incluido,
  ## posicao com ep nunca colide com a mesma sem ep) amarrado a
  ## impressao dos pesos e a revisao das regras.
  st.hash xor pesosFingerprint xor
    (CacheRulesRev * 0x9E3779B97F4A7C15'u64)

proc impressaoPesos(path: string): uint64 =
  ## FNV-1a dos bytes do arquivo de pesos; 0 se nao der para ler.
  try:
    result = 14695981039346656037'u64
    for ch in readFile(path):
      result = (result xor uint64(ord(ch))) * 1099511628211'u64
  except CatchableError:
    result = 0

proc lerU64(buf: string, pos: int): uint64 =
  for i in 0 ..< 8:
    result = result or (uint64(ord(buf[pos + i])) shl (8 * i))
proc lerU32(buf: string, pos: int): uint32 =
  for i in 0 ..< 4:
    result = result or (uint32(ord(buf[pos + i])) shl (8 * i))
proc lerI32(buf: string, pos: int): int32 = cast[int32](lerU32(buf, pos))

proc carregarLivro(): Table[uint64, seq[LivroRec]] =
  result = initTable[uint64, seq[LivroRec]]()
  try:
    let path = getAppDir() / "livro-mestres.mbvmdb"
    if not fileExists(path): return
    let data = readFile(path)
    if data.len < 9 or data[0 .. 3] != "MBVM" or ord(data[4]) != 4:
      return
    var pos = 9
    while pos + 32 <= data.len:
      let r = LivroRec(
        hash: lerU64(data, pos),
        fromSq: uint8(ord(data[pos + 8])),
        toSq: uint8(ord(data[pos + 9])),
        promo: uint8(ord(data[pos + 10])),
        depth: uint8(ord(data[pos + 11])),
        games: lerU32(data, pos + 12), white: lerU32(data, pos + 16),
        draws: lerU32(data, pos + 20), black: lerU32(data, pos + 24),
        scorePermille: lerI32(data, pos + 28))
      result.mgetOrPut(r.hash, @[]).add r
      pos += 32
  except CatchableError:
    result = initTable[uint64, seq[LivroRec]]()  # livro nunca derruba

proc lanceLivro(livro: Table[uint64, seq[LivroRec]], st: State):
    tuple[found: bool, move: Move, rec: LivroRec] =
  let key = chaveBanco(st)
  if key notin livro: return
  let legal = legalMoves(st).mapIt(moveToUci(it)).toHashSet
  var cand: seq[(LivroRec, float)] = @[]
  var bestAdj = -1.0
  for r in livro[key]:
    let uci = sqName(int(r.fromSq)) & sqName(int(r.toSq)) &
      (if r.promo != 0: $"nbrq"[int(r.promo) - 2] else: "")
    if uci notin legal: continue
    let points = r.scorePermille.float / 1000.0 * r.games.float
    let adj = (points + 50.0) / (r.games.float + 100.0)
    cand.add (r, adj)
    if adj > bestAdj: bestAdj = adj
  # entre lances a ate 3 pontos do melhor, o mais jogado pelos
  # mestres: linha principal, que o livro cobre mais fundo
  var bestGames = -1
  for (r, adj) in cand:
    if adj >= bestAdj - 0.03 and int(r.games) > bestGames:
      bestGames = int(r.games)
      result = (true, Move(fromSq: int16(r.fromSq), toSq: int16(r.toSq),
                           promo: int8(r.promo)), r)

const CacheCap = 50000
const CacheFileVersion = 4
  ## v4: chave com en passant + fingerprint dos pesos + revisao.
  ## Arquivo v3 (chave legada sem ep) e invalidado na carga.
proc caminhoCache(path: string): string =
  if path.len > 0: path
  else: getAppDir() / "melhores-jogadas.mbvmdb"

proc carregarCache(path = ""): Table[uint64, CacheRec] =
  result = initTable[uint64, CacheRec]()
  try:
    let path = caminhoCache(path)
    if not fileExists(path):
      writeFile(path, "MBVM" & chr(CacheFileVersion))
      return
    let data = readFile(path)
    if data.len < 5 or data[0 .. 3] != "MBVM" or
       ord(data[4]) != CacheFileVersion:
      writeFile(path, "MBVM" & chr(CacheFileVersion))
      return
    var pos = 5
    while pos + 24 <= data.len:
      let r = CacheRec(
        hash: lerU64(data, pos),
        fromSq: uint8(ord(data[pos + 8])),
        toSq: uint8(ord(data[pos + 9])),
        promo: uint8(ord(data[pos + 10])),
        phase: uint8(ord(data[pos + 11])),
        score: lerI32(data, pos + 12), depth: lerI32(data, pos + 16),
        nodes: lerI32(data, pos + 20))
      if r.hash notin result or r.depth > result[r.hash].depth:
        result[r.hash] = r
      pos += 24
  except CatchableError:
    discard

proc gravarCache(cache: var Table[uint64, CacheRec], st: State,
                 m: Move, score, depth, nodes, phase: int,
                 pesosFingerprint: uint64, path = "") =
  try:
    let r = CacheRec(hash: chaveCache(st, pesosFingerprint),
                     fromSq: uint8(m.fromSq),
                     toSq: uint8(m.toSq), promo: uint8(m.promo),
                     phase: uint8(phase), score: int32(score),
                     depth: int32(depth), nodes: int32(nodes))
    if r.hash in cache and cache[r.hash].depth >= r.depth: return
    cache[r.hash] = r
    var buf = newString(24)
    for i in 0 ..< 8:
      buf[i] = chr(int((r.hash shr (8 * i)) and 0xff))
    buf[8] = chr(int(r.fromSq)); buf[9] = chr(int(r.toSq))
    buf[10] = chr(int(r.promo)); buf[11] = chr(int(r.phase))
    for (pos, v) in [(12, cast[uint32](r.score)),
                     (16, cast[uint32](r.depth)),
                     (20, cast[uint32](r.nodes))]:
      for i in 0 ..< 4:
        buf[pos + i] = chr(int((v shr (8 * i)) and 0xff))
    let path = caminhoCache(path)
    if cache.len > CacheCap:
      # limpeza: ficam os mais profundos, arquivo reescrito
      var recs = toSeq(cache.values)
      recs.sort(proc(a, b: CacheRec): int =
        if a.depth != b.depth: cmp(b.depth, a.depth)
        else: cmp(b.nodes, a.nodes))
      recs.setLen(CacheCap)
      cache = initTable[uint64, CacheRec]()
      var outBuf = "MBVM" & chr(CacheFileVersion)
      for rr in recs:
        cache[rr.hash] = rr
        var b2 = newString(24)
        for i in 0 ..< 8:
          b2[i] = chr(int((rr.hash shr (8 * i)) and 0xff))
        b2[8] = chr(int(rr.fromSq)); b2[9] = chr(int(rr.toSq))
        b2[10] = chr(int(rr.promo)); b2[11] = chr(int(rr.phase))
        for (pos, v) in [(12, cast[uint32](rr.score)),
                         (16, cast[uint32](rr.depth)),
                         (20, cast[uint32](rr.nodes))]:
          for i in 0 ..< 4:
            b2[pos + i] = chr(int((v shr (8 * i)) and 0xff))
        outBuf &= b2
      writeFile(path, outBuf)
    else:
      let f = open(path, fmAppend)
      f.write(buf)
      f.close()
  except CatchableError:
    discard  # cache nunca derruba o jogo

proc faseJogo(st: State): int =
  var material = 0
  var queens = 0
  for sq in 0 ..< 64:
    let k = abs(st.board[sq])
    if k == 5: inc queens
    if k >= 2 and k <= 5: material += PieceVal[k]
  if queens == 0 or material <= 2600: 2
  elif int(st.fullmove) <= 12: 0
  else: 1

# ------------------------------------------------- memoria de partidas
## Autoaprendizado fora do jogo: o motor so registra, nunca muda peso
## durante a partida. Log legivel de cada posicao/lance/nota e memoria
## de casos limitada a 200, no padrao mini IA. O ciclo periodico rotula
## essas posicoes com a NNUE pura, retreina nascendo ternario e so
## promove rede nova se bater a atual no teste/partidas de prova.
proc registrarMemoria(st: State, lance: string, score, depth: int) =
  try:
    let dir = getAppDir()
    let linha = now().format("yyyy-MM-dd'T'HH:mm:ss") & " fen=" &
      toFen(st) & " lance=" & lance & " nota_cp=" & $score &
      " profundidade=" & $depth
    let log = open(dir / "memoria-partidas.log", fmAppend)
    log.writeLine(linha)
    log.close()
    let casosPath = dir / "memoria-casos.txt"
    var casos: seq[string] = @[]
    if fileExists(casosPath):
      casos = readFile(casosPath).splitLines().filterIt(it.len > 0)
    if linha notin casos:
      casos.add linha
    if casos.len > 200:
      casos = casos[^200 .. ^1]
    writeFile(casosPath, casos.join("\n") & "\n")
  except CatchableError:
    discard  # memoria nunca derruba o jogo

# ------------------------------------------------------------- motor UCI
proc runEngine(juiza: string, pesosPath: string) =
  let nets = loadNets(pesosPath)
  let pesosFingerprint = impressaoPesos(pesosPath)
  let livro = carregarLivro()
  var cache = carregarCache()
  var st = parseFen(StartFen)
  var history: seq[uint64] = @[st.hash]
  var tt = newSeq[TTEntry](1 shl 18)
  var nodesOption = 50000
  var line: string
  while stdin.readLine(line):
    let parts = line.splitWhitespace()
    if parts.len == 0: continue
    case parts[0]
    of "uci":
      echo "id name XadrezTernario-" & juiza
      echo "id author kbelludoo experimento fase2"
      echo "option name Nodes type spin default 50000 min 100 max 10000000"
      echo "uciok"
    of "isready":
      echo "readyok"
    of "ucinewgame":
      st = parseFen(StartFen)
      history = @[st.hash]
      # TT nao atravessa jogo: nota guardada pode depender do
      # historico/repeticao da partida anterior
      for i in 0 ..< tt.len: tt[i] = TTEntry()
    of "setoption":
      # option name Nodes value N (declarada no uci)
      for i in 1 ..< parts.len - 1:
        if parts[i] == "Nodes" and parts[i + 1] == "value" and
           i + 2 < parts.len:
          try: nodesOption = clamp(parseInt(parts[i + 2]), 100,
                                   10000000)
          except CatchableError: discard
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
      # Padrao decidido pelo dono: mirar 50000 nos por lance, com
      # guarda de relogio. movetime vira prazo (nao multiplicador):
      # em bullet o prazo curto corta a busca antes de estourar o
      # relogio; com tempo folgado, quem manda e o teto de 50000 nos.
      var nodes = nodesOption
      var deadline = 0.0
      var movetimeMs = 0
      var clockMs = 0
      var incMs = 0
      var i = 1
      while i < parts.len:
        if parts[i] == "nodes" and i + 1 < parts.len:
          nodes = parseInt(parts[i + 1]); i += 2
        elif parts[i] == "depth" and i + 1 < parts.len:
          nodes = 20000 * parseInt(parts[i + 1]); i += 2
        elif parts[i] == "movetime" and i + 1 < parts.len:
          movetimeMs = parseInt(parts[i + 1]); i += 2
        elif parts[i] == "wtime" and i + 1 < parts.len:
          if st.white: clockMs = parseInt(parts[i + 1])
          i += 2
        elif parts[i] == "btime" and i + 1 < parts.len:
          if not st.white: clockMs = parseInt(parts[i + 1])
          i += 2
        elif parts[i] == "winc" and i + 1 < parts.len:
          if st.white: incMs = parseInt(parts[i + 1])
          i += 2
        elif parts[i] == "binc" and i + 1 < parts.len:
          if not st.white: incMs = parseInt(parts[i + 1])
          i += 2
        else:
          inc i
      var budgetMs = 0
      if movetimeMs > 0:
        budgetMs = movetimeMs
      if clockMs > 0:
        # Nunca gastar mais que ~1/25 do relogio restante (+ metade
        # do incremento) num lance so.
        let clockBudget = clockMs div 25 + incMs div 2
        budgetMs = if budgetMs > 0: min(budgetMs, clockBudget)
                   else: clockBudget
      if budgetMs > 0:
        # Margem de 10% (minimo 20 ms) para rede e envio do lance.
        let usable = max(20, budgetMs * 9 div 10)
        deadline = epochTime() + usable.float / 1000.0
      if legalMoves(st).len == 0:
        echo "bestmove 0000"
      else:
        let fase = faseJogo(st)
        var reps = 0
        for h in history:
          if h == st.hash: inc reps
        var jogou = false
        if fase < 2 and reps < 2:
          let (achou, mv, rec) = lanceLivro(livro, st)
          if achou:
            let cp = int(rec.scorePermille) - 500
            echo &"info depth 0 score cp {cp} nodes 0 string " &
                 &"livro-mestres {rec.games} partidas " &
                 &"{rec.scorePermille.float / 10.0:.1f}%"
            echo "bestmove " & moveToUci(mv)
            registrarMemoria(st, moveToUci(mv), cp, 0)
            jogou = true
        if not jogou:
          let key = chaveCache(st, pesosFingerprint)
          let minDepth = if fase == 2: 6 else: 4
          if key in cache and int(cache[key].depth) >= minDepth:
            let cr = cache[key]
            let cm = Move(fromSq: int16(cr.fromSq),
                          toSq: int16(cr.toSq),
                          promo: int8(cr.promo))
            var legal = false
            for lm in legalMoves(st):
              if lm.fromSq == cm.fromSq and lm.toSq == cm.toSq and
                 lm.promo == cm.promo:
                legal = true
            if legal:
              echo &"info depth {cr.depth} score cp {cr.score} " &
                   &"nodes 0 string cache-melhores-jogadas"
              echo "bestmove " & moveToUci(cm)
              registrarMemoria(st, moveToUci(cm), int(cr.score),
                               int(cr.depth))
              jogou = true
        if not jogou:
          var s = Searcher(nets: nets, history: history, tt: tt)
          let r = searchRoot(s, st, nodes, deadline)
          echo &"info depth {r.depth} score cp {r.score} nodes {r.nodes}"
          echo "bestmove " & moveToUci(r.move)
          registrarMemoria(st, moveToUci(r.move), r.score, r.depth)
          gravarCache(cache, st, r.move, r.score, r.depth, r.nodes,
                      fase, pesosFingerprint)
    of "quit":
      break
    else:
      discard
    stdout.flushFile()

# ------------------------------------------------------------ checagens
proc runTerminalEpChecks(): bool =
  ## Fixture sintetica da issue #20: rede ternaria H=1, contrib zero,
  ## b2=0.2 (nota +100 brancas). Sem pesos reais nem treino.
  var tudoOk = true
  proc check(name: string, ok: bool) =
    echo &"terminal/ep {name}: " & (if ok: "OK" else: "FALHA")
    if not ok: tudoOk = false
  var net = Net(kind: 2, H: 1, t1: newSeq[int8](Nin), t2: @[0'i8],
                s1: @[0'f32], s2: @[0'f32], b1: @[0'f32], b2: 0.2'f32,
                contrib: newSeq[float32](65))
  var s = Searcher(nets: @[net], nodeLimit: 1000000)
  s.ttMask = 0
  computeAcc(s.nets[0], parseFen(StartFen), s.accStack[0][0])
  # afogamento na fronteira: pretas sem lance legal, sem xeque
  let stale = parseFen("7k/5Q2/6K1/8/8/8/8/8 b - - 0 1")
  check("afogamento legal=0", legalMoves(stale).len == 0)
  check("afogamento sem xeque", not inCheck(stale, stale.white))
  check("afogamento qsearch=0",
        qsearch(s, stale, -1000, 1000, 1) == 0)
  check("afogamento qsearch beta=0",
        qsearch(s, stale, -1000, 0, 1) == 0)
  check("afogamento negamax d1=0",
        negamax(s, stale, 1, -1000, 1000, 1) == 0)
  check("afogamento negamax d3=0",
        negamax(s, stale, 3, -1000, 1000, 1) == 0)
  # Contraexemplo fail-soft: b2=-0.2 da +100 ao lado a mover
  # (pretas). Bound positivo nao pode sair de afogamento (0),
  # nem com beta <= 0, em stand-pat, RFP ou lance nulo.
  var netNeg = net
  netNeg.b2 = -0.2'f32
  var sNeg = Searcher(nets: @[netNeg], nodeLimit: 1000000)
  sNeg.ttMask = 0
  computeAcc(sNeg.nets[0], stale, sNeg.accStack[0][0])
  for beta in [-1000, -50, 0, 50]:
    check("afogamento qsearch b2<0 beta=" & $beta,
          qsearch(sNeg, stale, -10000, beta, 1) == 0)
  for beta in [0, -50]:
    check("afogamento RFP b2<0 beta=" & $beta,
          negamax(sNeg, stale, 1, beta - 1, beta, 1) == 0)
  # Afogamento com peca cravada: exercita a poda de lance nulo
  # (cavalo g7 cravado pela dama a1 contra o rei h8).
  let stalePiece = parseFen("7k/5Pn1/6K1/8/8/8/8/Q7 b - - 0 1")
  check("afogamento peca legal=0", legalMoves(stalePiece).len == 0)
  check("afogamento peca sem xeque",
        not inCheck(stalePiece, stalePiece.white))
  for beta in [0, -50]:
    check("afogamento nulo b2<0 beta=" & $beta,
          negamax(sNeg, stalePiece, 3, beta - 1, beta, 1) == 0)
  # Sinal oposto: bound <= 0 continua valido sem virar exato
  # forcado; janela acima dele resolve o empate exato.
  let boundNeg = qsearch(s, stale, -10000, -1000, 1)
  check("afogamento qsearch bound<=0",
        boundNeg <= 0 and boundNeg >= -1000)
  check("afogamento qsearch b2>0 beta=-50",
        qsearch(s, stale, -10000, -50, 1) == 0)
  # Espelho: brancas afogadas com avaliacao +100 (b2=0.2).
  let staleWhite = parseFen("8/8/8/8/8/6k1/5q2/7K w - - 0 1")
  check("afogamento brancas legal=0",
        legalMoves(staleWhite).len == 0)
  for beta in [-1000, -50, 0]:
    check("afogamento brancas qsearch beta=" & $beta,
          qsearch(s, staleWhite, -10000, beta, 1) == 0)
  # mate na fronteira continua mate, nao empate
  let mate = parseFen(
    "rnb1kbnr/pppp1ppp/8/4p3/6Pq/5P2/PPPPP2P/RNBQKBNR w KQkq - 1 3")
  check("mate legal=0", legalMoves(mate).len == 0)
  check("mate em xeque", inCheck(mate, mate.white))
  check("mate qsearch", qsearch(s, mate, -1000, 1000, 1) ==
        -MateScore + 1)
  check("mate negamax d2", negamax(s, mate, 2, -1000, 1000, 1) ==
        -MateScore + 1)
  # empate por 50 lances e repeticao no caminho/historico
  var fifty = parseFen(StartFen)
  fifty.halfmove = 100
  check("50 lances drawish", isDrawish(s, fifty))
  var sRep = Searcher(nets: @[net], nodeLimit: 1000000,
                      history: @[stale.hash])
  check("repeticao historico drawish", isDrawish(sRep, stale))
  # en passant: posicao com ep tem um lance a mais que sem ep
  var epSt = parseFen(StartFen)
  for uci in ["e2e4", "a7a6", "e4e5", "d7d5"]:
    epSt = makeMove(epSt, findLegal(epSt, uci))
  var noEp = epSt
  noEp.epSq = -1
  noEp.hash = zobrist(noEp)
  check("ep legal 31 vs 30", legalMoves(epSt).len == 31 and
        legalMoves(noEp).len == 30)
  check("ep hash difere", epSt.hash != noEp.hash)
  check("ep livro legado igual", chaveBanco(epSt) == chaveBanco(noEp))
  check("ep cache difere", chaveCache(epSt, 12345'u64) !=
        chaveCache(noEp, 12345'u64))
  check("cache fingerprint difere", chaveCache(epSt, 1'u64) !=
        chaveCache(epSt, 2'u64))
  # cache v4 em arquivo temporario: v3 legado e invalidado, ep nao
  # colide e fingerprint diferente nao reaproveita registro
  let dir = getTempDir() / "xadrez-cache-ep-teste"
  createDir(dir)
  let path = dir / "cache.mbvmdb"
  writeFile(path, "MBVM" & chr(3) & newString(24))
  var cache = carregarCache(path)
  check("cache v3 invalidado", cache.len == 0 and
        readFile(path) == "MBVM" & chr(4))
  let mv = findLegal(epSt, "e5d6")
  gravarCache(cache, epSt, mv, 42, 7, 1000, 1, 999'u64, path)
  var cache2 = carregarCache(path)
  check("cache v4 roundtrip ep",
        chaveCache(epSt, 999'u64) in cache2)
  check("cache v4 sem colisao sem-ep",
        chaveCache(noEp, 999'u64) notin cache2)
  check("cache v4 fingerprint isola",
        chaveCache(epSt, 1000'u64) notin cache2)
  removeFile(path)
  removeDir(dir)
  tudoOk

proc runPerftChecks(): bool =
  ## Posicoes conhecidas cobrindo roque, en passant e promocao.
  let cases = [
    ("inicial", StartFen, 3, 8902'i64),
    ("Kiwipete (roque)",
     "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
     3, 97862'i64),
    ("en passant",
     "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1",
     4, 43238'i64),
    ("promocao/roque",
     "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1",
     3, 9467'i64)]
  result = true
  # hash incremental confere com o hash recalculado apos roque, en
  # passant e promocao
  block:
    var st = parseFen(StartFen)
    for uci in ["e2e4", "a7a6", "e4e5", "d7d5", "e5d6", "c7d6",
                "g1f3", "g8f6", "f1e2", "e7e6", "e1g1", "f8e7",
                "d2d4", "e8g8"]:
      st = makeMove(st, findLegal(st, uci))
      if st.hash != zobrist(st):
        echo "FALHA hash incremental apos " & uci
        result = false
    var st2 = parseFen("8/P7/8/8/8/8/k6K/8 w - - 0 1")
    st2 = makeMove(st2, findLegal(st2, "a7a8q"))
    if st2.hash != zobrist(st2):
      echo "FALHA hash incremental apos promocao"
      result = false
    if result: echo "hash incremental (roque/en passant/promocao): OK"
  for (name, fen, depth, expected) in cases:
    let got = perft(parseFen(fen), depth)
    let ok = got == expected
    if not ok: result = false
    echo &"perft {name} profundidade {depth}: {got} (esperado {expected}) " &
         (if ok: "OK" else: "FALHA")

# ------------------------------------------------- corredor de partidas
const Openings: array[20, (string, string)] = [
  ("inicial", StartFen),
  ("Ruy Lopez", "r1bqkbnr/1ppp1ppp/p1n5/1B2p3/4P3/5N2/PPPP1PPP/RNBQK2R w KQkq - 0 4"),
  ("Siciliana Najdorf", "rnbqkb1r/1p2pppp/p2p1n2/8/3NP3/2N5/PPP2PPP/R1BQKB1R w KQkq - 0 6"),
  ("Francesa", "rnbqkb1r/ppp2ppp/4pn2/3pP3/3P4/2N5/PPP2PPP/R1BQKBNR w KQkq - 0 5"),
  ("Caro-Kann", "rn1qkbnr/pp2pppp/2p5/5b2/3PN3/8/PPP2PPP/R1BQKBNR w KQkq - 0 5"),
  ("Gambito da Dama recusado", "rnbqk2r/ppp1bppp/4pn2/3p2B1/2PP4/2N5/PP2PPPP/R2QKBNR w KQkq - 0 5"),
  ("India do Rei", "rnbqk2r/ppp1ppbp/3p1np1/8/2PPP3/2N5/PP3PPP/R1BQKBNR w KQkq - 0 5"),
  ("Inglesa", "r1bqkb1r/ppp2ppp/2n2n2/3pp3/2P5/2N2NP1/PP1PPP1P/R1BQKB1R w KQkq - 0 5"),
  ("Londres", "rnbqkb1r/pp3ppp/4pn2/2pp4/3P1B2/4PN2/PPP2PPP/RN1QKB1R w KQkq - 0 5"),
  ("Italiana", "r1bqk2r/pppp1ppp/2n2n2/2b1p3/2B1P3/2P2N2/PP1P1PPP/RNBQK2R w KQkq - 0 5"),
  ("Escandinava", "rnb1kb1r/ppp1pppp/5n2/q7/3P4/2N5/PPP2PPP/R1BQKBNR w KQkq - 0 4"),
  ("Pirc", "rnbqk2r/ppp1ppbp/3p1np1/8/3PP3/2N2N2/PPP2PPP/R1BQKB1R w KQkq - 0 5"),
  ("Eslava", "rnbqkb1r/pp2pppp/2p2n2/8/2pP4/2N2N2/PP2PPPP/R1BQKB1R w KQkq - 0 5"),
  ("Nimzo-India", "rnbq1rk1/pppp1ppp/4pn2/8/1bPP4/2N1P3/PP3PPP/R1BQKBNR w KQ - 0 5"),
  ("Petroff", "rnbqkb1r/ppp2ppp/3p4/8/4n3/5N2/PPPP1PPP/RNBQKB1R w KQkq - 0 4"),
  ("Holandesa", "rnbqkb1r/ppp3pp/4pn2/3p1p2/2PP4/6P1/PP2PPBP/RNBQK1NR w KQkq - 0 5"),
  ("Benoni", "rnbqkb1r/pp3ppp/3p1n2/2pP4/8/2N5/PP2PPPP/R1BQKBNR w KQkq - 0 6"),
  ("Gambito do Rei aceito", "rnbqkbnr/pppp1p1p/8/8/4PppP/5N2/PPPP2P1/RNBQKB1R w KQkq - 0 4"),
  ("Catala", "rnbqk2r/ppp1bppp/4pn2/3p4/2PP4/6P1/PP2PPBP/RNBQK1NR w KQkq - 0 5"),
  ("Grunfeld", "rnbqk2r/ppp1ppbp/6p1/8/3PP3/2P5/P3PPPP/R1BQKBNR w KQkq - 0 6")]

type
  EngSpec = object
    name, cmd: string
    args: seq[string]
    options: seq[(string, string)]
  UciEngine = object
    spec: EngSpec
    p: Process
    buf: string

proc sendLine(e: var UciEngine, line: string) =
  let data = line & "\n"
  var sent = 0
  while sent < data.len:
    when defined(windows):
      var written: int32
      let count = min(data.len - sent, int(high(int32))).int32
      if winlean.writeFile(e.p.inputHandle.Handle, unsafeAddr data[sent],
                               count, addr written, nil) == 0:
        raise newException(IOError, e.spec.name & ": escrita falhou")
      let n = int(written)
    else:
      let n = posix.write(e.p.inputHandle, unsafeAddr data[sent],
                          data.len - sent)
    if n <= 0: raise newException(IOError, e.spec.name & ": escrita falhou")
    sent += n

proc readLineTimeout(e: var UciEngine, timeoutMs: int): string =
  let deadline = epochTime() + timeoutMs.float / 1000.0
  while true:
    let nl = e.buf.find('\n')
    if nl >= 0:
      result = e.buf[0 ..< nl].strip()
      e.buf = e.buf[nl + 1 .. ^1]
      return
    let remainMs = int((deadline - epochTime()) * 1000)
    if remainMs <= 0:
      raise newException(IOError, e.spec.name & ": timeout esperando resposta")
    var chunk: array[4096, char]
    when defined(windows):
      # Anonymous process pipes are not sockets; select cannot wait on them.
      var available: int32
      if not winlean.peekNamedPipe(e.p.outputHandle.Handle,
                                  lpTotalBytesAvail = addr available):
        raise newException(IOError, e.spec.name & ": processo encerrou")
      if available <= 0:
        sleep(min(10, remainMs))
        continue
      var received: int32
      if winlean.readFile(e.p.outputHandle.Handle, addr chunk[0],
                              min(available, chunk.len.int32),
                              addr received, nil) == 0:
        raise newException(IOError, e.spec.name & ": processo encerrou")
      let n = int(received)
    else:
      var rfds: TFdSet
      FD_ZERO(rfds)
      FD_SET(e.p.outputHandle, rfds)
      var tv: Timeval
      tv.tv_sec = posix.Time(remainMs div 1000)
      tv.tv_usec = Suseconds((remainMs mod 1000) * 1000)
      let ready = posix.select(e.p.outputHandle + 1, addr rfds, nil, nil,
                               addr tv)
      if ready < 0:
        raise newException(IOError, e.spec.name & ": select falhou")
      if ready == 0: continue
      let n = posix.read(e.p.outputHandle, addr chunk[0], chunk.len)
    if n <= 0:
      raise newException(IOError, e.spec.name & ": processo encerrou")
    for i in 0 ..< n: e.buf.add chunk[i]

proc waitFor(e: var UciEngine, token: string, timeoutMs = 30000): string =
  while true:
    let line = e.readLineTimeout(timeoutMs)
    if line.startsWith(token): return line

proc startEngine(spec: EngSpec): UciEngine =
  result.spec = spec
  result.p = startProcess(spec.cmd, args = spec.args,
                          options = {poUsePath})
  result.sendLine("uci")
  discard result.waitFor("uciok")
  for (k, v) in spec.options:
    result.sendLine("setoption name " & k & " value " & v)
  result.sendLine("isready")
  discard result.waitFor("readyok")

proc closeEngine(e: var UciEngine) =
  try: e.sendLine("quit")
  except IOError: discard
  var waited = 0
  while e.p.peekExitCode() == -1 and waited < 2000:
    sleep(20); waited += 20
  if e.p.peekExitCode() == -1:
    e.p.terminate()
  e.p.close()

proc newGame(e: var UciEngine) =
  e.sendLine("ucinewgame")
  e.sendLine("isready")
  discard e.waitFor("readyok")

proc ourSpec(letter: string): EngSpec =
  let dir = getAppDir()
  EngSpec(name: "nossa-" & letter,
          cmd: absolutePath(getAppFilename()),
          args: @["engine", "--juiza=" & letter,
                  "--pesos=" & dir / ("pesos_" & letter & ".bin")])

proc sfSpec(elo: int): EngSpec =
  EngSpec(name: "Stockfish" & $elo, cmd: "/usr/games/stockfish",
          options: @[("Threads", "1"), ("Hash", "16"),
                     ("UCI_LimitStrength", "true"),
                     ("UCI_Elo", $elo)])

type GameResult = object
  score: string      # 1-0, 0-1, 1/2-1/2
  reason: string
  plies: int
  moves: seq[string]
  failure: string    # "" se limpo; senao lance ilegal/timeout nomeado

proc playGame(white, black: var UciEngine, fen: string,
              nodes: int): GameResult =
  var st = parseFen(fen)
  var keys = @[positionKey(st)]
  white.newGame()
  black.newGame()
  while true:
    let legal = legalMoves(st)
    if legal.len == 0:
      if inCheck(st, st.white):
        result.score = if st.white: "0-1" else: "1-0"
        result.reason = "xeque-mate"
      else:
        result.score = "1/2-1/2"
        result.reason = "afogamento"
      break
    if st.halfmove >= 100:
      result.score = "1/2-1/2"; result.reason = "regra dos 50 lances"; break
    if insufficientMaterial(st):
      result.score = "1/2-1/2"; result.reason = "material insuficiente"; break
    var reps = 0
    for k in keys:
      if k == keys[^1]: inc reps
    if reps >= 3:
      result.score = "1/2-1/2"; result.reason = "tripla repeticao"; break
    if result.plies >= 200:
      result.score = "1/2-1/2"; result.reason = "teto de 200 meios-lances"; break
    var eng = if st.white: addr white else: addr black
    var best = ""
    try:
      eng[].sendLine("position fen " & fen &
        (if result.moves.len > 0: " moves " & result.moves.join(" ")
         else: ""))
      eng[].sendLine("go nodes " & $nodes)
      let line = eng[].waitFor("bestmove", 60000)
      let parts = line.splitWhitespace()
      if parts.len >= 2: best = parts[1]
    except IOError as e:
      result.score = "1/2-1/2"
      result.reason = "falha de comunicacao"
      result.failure = eng[].spec.name & ": " & e.msg
      break
    var mv: Move
    try:
      mv = findLegal(st, best)
    except ValueError:
      result.score = "1/2-1/2"
      result.reason = "lance ilegal"
      result.failure = eng[].spec.name & " jogou lance ilegal '" & best &
                       "' em " & toFen(st)
      break
    result.moves.add best
    inc result.plies
    st = makeMove(st, mv)
    keys.add positionKey(st)

type MatchResult = object
  first, second: string
  w, d, l: int       # do ponto de vista do primeiro
  failures: seq[string]

proc points(m: MatchResult): float = m.w.float + 0.5 * m.d.float
proc games(m: MatchResult): int = m.w + m.d + m.l
proc pct(m: MatchResult): float =
  if m.games > 0: 100.0 * m.points / m.games.float else: 0.0

proc eloFromPct(p: float): float =
  let c = clamp(p, 0.001, 0.999)
  -400.0 * log10(1.0 / c - 1.0)

proc eloReport(m: MatchResult): tuple[elo, lo, hi: float] =
  ## Elo do primeiro contra o segundo, com intervalo aproximado de 95%
  ## pela variancia trinomial do placar por partida.
  let n = m.games.float
  let p = m.points / n
  let pSmooth = (m.points + 0.5) / (n + 1.0)
  let ex2 = (m.w.float + 0.25 * m.d.float) / n
  let se = sqrt(max(ex2 - p * p, 0.0) / n)
  (eloFromPct(pSmooth), eloFromPct(p - 1.96 * se),
   eloFromPct(p + 1.96 * se))

var recordFile: File

proc playMatch(first, second: EngSpec, nodes, nOpenings: int):
    MatchResult =
  result.first = first.name
  result.second = second.name
  echo ""
  echo &"== confronto: {first.name} x {second.name} " &
       &"({nOpenings * 2} partidas, {nodes} nos/lance) =="
  var eFirst = startEngine(first)
  var eSecond = startEngine(second)
  defer:
    eFirst.closeEngine()
    eSecond.closeEngine()
  var gameNo = 0
  for oi in 0 ..< nOpenings:
    let (opName, fen) = Openings[oi]
    for swap in [false, true]:
      inc gameNo
      var g: GameResult
      var firstWhite: bool
      if not swap:
        firstWhite = true
        g = playGame(eFirst, eSecond, fen, nodes)
      else:
        firstWhite = false
        g = playGame(eSecond, eFirst, fen, nodes)
      let firstPts = if g.score == "1/2-1/2": 0.5
                     elif (g.score == "1-0") == firstWhite: 1.0
                     else: 0.0
      if firstPts == 1.0: inc result.w
      elif firstPts == 0.5: inc result.d
      else: inc result.l
      if g.failure.len > 0: result.failures.add g.failure
      let line = &"{first.name} x {second.name} | partida {gameNo} | " &
        &"abertura {oi + 1} {opName} | {first.name} de " &
        (if firstWhite: "brancas" else: "pretas") &
        &" | resultado {g.score} ({g.reason}) | {g.plies} meios-lances | " &
        "lances: " & g.moves.join(" ")
      recordFile.writeLine(line)
      recordFile.flushFile()
      echo &"  [{gameNo}/{nOpenings * 2}] {opName}, {first.name} de " &
           (if firstWhite: "brancas" else: "pretas") &
           &": {g.score} ({g.reason}, {g.plies} meios-lances) | " &
           &"placar {result.w}V {result.d}E {result.l}D " &
           &"({result.pct:.1f}%)"
      if g.failure.len > 0:
        echo "  FALHA: " & g.failure
        return result

proc validateOpenings(): bool =
  result = true
  for (name, fen) in Openings:
    let st = parseFen(fen)
    var kingsW, kingsB = 0
    var bad = false
    for sq in 0 ..< 64:
      let p = st.board[sq]
      if p == 6: inc kingsW
      if p == -6: inc kingsB
      if abs(p) == 1 and (sq div 8 == 0 or sq div 8 == 7): bad = true
    # rei de quem nao joga nao pode estar em xeque; precisa haver lance
    if kingsW != 1 or kingsB != 1 or bad or legalMoves(st).len == 0 or
       inCheck(st, not st.white):
      echo &"abertura invalida: {name} {fen}"
      result = false
  if result:
    echo &"aberturas: {Openings.len} posicoes validadas (reis, lances " &
         "legais, rei adversario fora de xeque)"

proc pilot(): int =
  ## Piloto de velocidade: mede tempo por lance a 20000 nos e escolhe o
  ## limite mirando fechar os 3 confrontos em ~20 min. Ajuste so por
  ## velocidade, registrado antes das partidas oficiais.
  echo ""
  echo "== piloto de velocidade (antes das partidas, so velocidade) =="
  let dir = getAppDir()
  let positions = [StartFen,
    "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1"]
  var ourWorst = 0.0
  for letter in ["A", "C", "D"]:
    let net = loadNet(dir / ("pesos_" & letter & ".bin"))
    var total = 0.0
    for fen in positions:
      let st = parseFen(fen)
      var s = Searcher(nets: @[net], history: @[st.hash])
      let t0 = epochTime()
      let r = searchRoot(s, st, 20000)
      total += epochTime() - t0
      echo &"  juiza {letter} em {fen[0 .. 12]}...: {r.nodes} nos, " &
           &"profundidade {r.depth}, lance {moveToUci(r.move)}"
    let perMove = total / positions.len.float
    echo &"  juiza {letter}: {perMove:.3f} s/lance a 20000 nos"
    if letter != "D": ourWorst = max(ourWorst, perMove)
  var sf = startEngine(sfSpec(1320))
  sf.sendLine("position fen " & positions[1])
  let t0 = epochTime()
  sf.sendLine("go nodes 20000")
  discard sf.waitFor("bestmove", 60000)
  let sfPerMove = epochTime() - t0
  sf.closeEngine()
  echo &"  Stockfish1320: {sfPerMove:.3f} s/lance a 20000 nos"
  # estimativa (partida entre as nossas e longa, ~180 meios-lances no
  # smoke): 40 partidas C x A (180 lances nossos cada) + 80 contra
  # Stockfish (60 lances nossos + 60 dele por partida)
  for nodes in [20000, 12000, 8000, 5000, 3000]:
    let scale = nodes.float / 20000.0
    let est = 12000.0 * ourWorst * scale + 4800.0 * sfPerMove * scale
    echo &"  estimativa com {nodes} nos/lance: {est / 60.0:.1f} min " &
         "para os 3 confrontos"
    if est <= 1200.0:
      echo &"  limite escolhido: {nodes} nos/lance (maior da escada " &
           "com estimativa ate ~20 min; ajuste so por velocidade)"
      return nodes
  echo "  limite escolhido: 3000 nos/lance (piso da escada)"
  3000

proc fmtElo(x: float): string =
  let v = int(round(x))
  (if v >= 0: "+" else: "") & $v

proc printMatchSummary(m: MatchResult) =
  let (elo, lo, hi) = eloReport(m)
  echo &"| {m.first} x {m.second} | {m.w}V {m.d}E {m.l}D | " &
       &"{m.points:.1f}/{m.games} ({m.pct:.1f}%) | " &
       &"Elo {fmtElo(elo)} (intervalo aprox. {fmtElo(lo)} a {fmtElo(hi)}) |"

proc runPartidas(smoke: bool, smokeSf = false): int =
  echo "== fase 2: partidas contra Stockfish limitado =="
  if not runPerftChecks():
    echo "FALHA: perft nao bateu; partidas nao rodadas"
    return 1
  if not validateOpenings():
    echo "FALHA: abertura invalida; partidas nao rodadas"
    return 1
  let nodes = if smoke or smokeSf: 2000 else: pilot()
  let nOpenings = if smokeSf: 1 elif smoke: 2 else: Openings.len
  let recordPath = getAppDir() /
    (if smoke or smokeSf: "partidas-smoke.txt" else: "partidas-fase2.txt")
  recordFile = open(recordPath, fmWrite)
  defer: recordFile.close()
  recordFile.writeLine("# fase 2 xadrez ternario: " & $nodes &
    " nos/lance para todos (inclusive Stockfish), teto 200 meios-lances")
  let tStart = epochTime()
  var matches: seq[MatchResult] = @[]
  var failures: seq[string] = @[]

  proc doMatch(first, second: EngSpec): MatchResult =
    result = playMatch(first, second, nodes, nOpenings)
    matches.add result
    failures.add result.failures

  let mCA = if smokeSf: doMatch(ourSpec("C"), sfSpec(1320))
            else: doMatch(ourSpec("C"), ourSpec("A"))
  var mCSf, mASf: MatchResult
  var haveSf = false
  if failures.len == 0 and not smoke and not smokeSf:
    mCSf = doMatch(ourSpec("C"), sfSpec(1320))
    haveSf = true
  if failures.len == 0 and not smoke and not smokeSf:
    mASf = doMatch(ourSpec("A"), sfSpec(1320))
  var mCSf1600: MatchResult
  var have1600 = false
  if failures.len == 0 and haveSf and mCSf.pct > 65.0:
    echo ""
    echo "C pontuou acima de 65% contra 1320: escada adicional C x 1600"
    mCSf1600 = doMatch(ourSpec("C"), sfSpec(1600))
    have1600 = true
  var mDSf: MatchResult
  var haveD = false
  let elapsed = epochTime() - tStart
  if failures.len == 0 and not smoke and not smokeSf and elapsed <= 900.0:
    echo ""
    echo &"confrontos obrigatorios fecharam em {elapsed / 60.0:.1f} min " &
         "(ate 15): D x Stockfish1320 entra como adicional"
    mDSf = doMatch(ourSpec("D"), sfSpec(1320))
    haveD = true
  elif not smoke and not smokeSf:
    echo ""
    echo &"D x Stockfish1320 nao rodou: confrontos obrigatorios levaram " &
         &"{elapsed / 60.0:.1f} min (regra previa: so ate 15 min)"

  echo ""
  echo "== tabela final (placar do primeiro nome) =="
  echo "| confronto | V/E/D | pontos | Elo estimado |"
  echo "|---|---|---|---|"
  for m in matches: printMatchSummary(m)
  echo ""
  echo &"tempo total das partidas: {(epochTime() - tStart) / 60.0:.1f} min; " &
       &"registro partida a partida em {recordPath.extractFilename}"
  if failures.len > 0:
    echo "FALHAS (lance ilegal/travamento):"
    for f in failures: echo "  " & f
    return 1
  echo "lances ilegais: 0; travamentos: 0"
  if not smoke and not smokeSf:
    echo ""
    echo "criterio previo: a busca compensa se C fizer pelo menos 40% " &
         "contra A"
    echo &"  C contra A: {mCA.pct:.1f}% -> " &
         (if mCA.pct >= 40.0: "PASSA (busca compensa nesta configuracao)"
          else: "NAO PASSA (o erro da ternaria custa forca de verdade)")
    if haveSf:
      echo &"regua externa contra Stockfish1320: C {mCSf.pct:.1f}% | " &
           &"A {mASf.pct:.1f}%"
      if mASf.pct + 0.001 < mCSf.pct:
        echo "  SANIDADE INVERTIDA: A pontuou menos que C contra o " &
             "Stockfish; amostra pequena, declarar e nao esconder"
      else:
        echo "  sanidade OK: A pontuou pelo menos tanto quanto C"
    if have1600:
      echo &"escada adicional: C contra Stockfish1600: {mCSf1600.pct:.1f}%"
    if haveD:
      echo &"adicional: D contra Stockfish1320: {mDSf.pct:.1f}%"
  0

when isMainModule and not defined(fase3Include):
  # fase3.nim inclui este arquivo inteiro e tem o proprio main;
  # compilar a fase 3 com -d:fase3Include desliga este bloco
  let args = commandLineParams()
  if args.len == 0:
    # Sem argumentos = motor UCI ternario C2 (pesos ao lado do executavel),
    # para o bot Lichess chamar igual chamava o Stockfish.
    runEngine("4xG512-Forte-Livro", getAppDir() / "pesos_C2.bin")
    quit(0)
  case args[0]
  of "perft":
    quit(if runPerftChecks(): 0 else: 1)
  of "testes":
    let okT = runTerminalEpChecks()
    let okP = runPerftChecks()
    quit(if okT and okP: 0 else: 1)
  of "engine":
    var juiza = "C"
    var pesos = ""
    for a in args[1 .. ^1]:
      if a.startsWith("--juiza="): juiza = a[8 .. ^1].toUpperAscii
      elif a.startsWith("--pesos="): pesos = a[8 .. ^1]
    if pesos.len == 0:
      pesos = getAppDir() / ("pesos_" & juiza & ".bin")
    runEngine(juiza, pesos)
  of "partidas":
    quit(runPartidas("--smoke" in args, "--smoke-sf" in args))
  else:
    echo "modo desconhecido: " & args[0]
    quit(1)

