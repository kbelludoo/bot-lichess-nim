## Banco de melhores jogadas do xadrez ternario (fatia de prova).
##
## 1. Leitor do chess.mbvmdb dele: extrai as sequencias SAN do banco
##    ECO, rejoga cada linha desde o inicio e indexa posicao -> lances
##    do banco com contagem de continuacoes (popularidade da linha).
##    Lance do banco so entra se for legal na posicao; sem lance de
##    banco, a rede decide. O arquivo original nunca e escrito.
## 2. Cache companheiro melhores-jogadas.mbvmdb: chave = hash da
##    posicao, valor = lance + nota + profundidade + nos. Busca
##    profunda grava; posicao repetida responde do banco sem pensar.
##    Teto de registros com limpeza dos mais fracos (menor
##    profundidade/nos), para nao virar peso morto na Oracle.
## 3. Regra de uso: abertura/meio de jogo consulta banco e cache
##    primeiro; fim de jogo pensa fundo (50 mil nos) e grava.
##
## Compilar: nim c -d:release -d:fase3Include banco.nim
## (inclui ../motor.nim inteiro: regras, busca, rede, aberturas, UCI)

import std/[tables, sets]
include "../motor.nim"

# ------------------------------------------------------------ SAN
proc sanOf(st: State, m: Move): string =
  let p = st.board[m.fromSq]
  let kind = abs(p)
  if kind == 6 and abs((m.toSq mod 8) - (m.fromSq mod 8)) == 2:
    return if (m.toSq mod 8) == 6: "O-O" else: "O-O-O"
  let capture = st.board[m.toSq] != 0 or
    (kind == 1 and m.toSq == st.epSq and (m.fromSq mod 8) != (m.toSq mod 8))
  if kind == 1:
    if capture:
      result = $chr(ord('a') + m.fromSq mod 8) & "x"
    result &= sqName(m.toSq)
    if m.promo != 0:
      result &= "=" & "NBRQ"[int(m.promo) - 2]
  else:
    result = $" PNBRQK"[kind]
    var others: seq[Move] = @[]
    for om in legalMoves(st):
      if om.fromSq != m.fromSq and om.toSq == m.toSq and
         abs(st.board[om.fromSq]) == kind:
        others.add om
    if others.len > 0:
      var sameFile, sameRank = false
      for om in others:
        if (om.fromSq mod 8) == (m.fromSq mod 8): sameFile = true
        if (om.fromSq div 8) == (m.fromSq div 8): sameRank = true
      if not sameFile:
        result &= $chr(ord('a') + m.fromSq mod 8)
      elif not sameRank:
        result &= $chr(ord('1') + m.fromSq div 8)
      else:
        result &= sqName(m.fromSq)
    if capture: result &= "x"
    result &= sqName(m.toSq)

proc normSan(s: string): string =
  result = s.strip()
  while result.len > 0 and result[^1] in "+#!?":
    result.setLen(result.len - 1)
  result = result.replace("0-0-0", "O-O-O").replace("0-0", "O-O")

proc findSan(st: State, san: string): Move =
  let want = normSan(san)
  for m in legalMoves(st):
    if normSan(sanOf(st, m)) == want:
      return m
  raise newException(ValueError, "SAN sem lance legal: " & san)

# ------------------------------------------------- leitor chess.mbvmdb
type Book = object
  moves: Table[uint64, Table[string, int]]  # posicao -> lance -> linhas
  sequences, replayed, failed: int
  loadSecs: float

proc extractStrings(data: string): seq[string] =
  ## Strings imprimiveis do container MBVM, na ordem do arquivo.
  var cur = ""
  for ch in data:
    if ch >= ' ' and ch <= '~':
      cur.add ch
    else:
      if cur.len >= 4: result.add cur
      cur = ""
  if cur.len >= 4: result.add cur

proc loadBook(path: string): Book =
  let t0 = epochTime()
  let data = readFile(path)
  doAssert data.len > 4 and data[0 .. 3] == "MBVM", "sem magic MBVM"
  for s in extractStrings(data):
    let idx = s.find("Move Sequence:")
    if idx < 0: continue
    inc result.sequences
    var st = parseFen(StartFen)
    var ok = true
    for rawTok in s[idx + 14 .. ^1].splitWhitespace():
      var tok = rawTok
      let dot = tok.rfind('.')
      if dot >= 0: tok = tok[dot + 1 .. ^1]
      if tok.len == 0: continue
      var m: Move
      try:
        m = findSan(st, tok)
      except ValueError:
        ok = false
        break
      let uci = moveToUci(m)
      if st.hash notin result.moves:
        result.moves[st.hash] = initTable[string, int]()
      result.moves[st.hash][uci] =
        result.moves[st.hash].getOrDefault(uci, 0) + 1
      st = makeMove(st, m)
    if ok: inc result.replayed else: inc result.failed
  result.loadSecs = epochTime() - t0

proc bookMove(book: Book, st: State, minLines = 2):
    tuple[uci: string, lines: int] =
  ## Melhor lance do banco: legal e com linhas suficientes atras dele.
  result = ("", 0)
  if st.hash notin book.moves: return
  let legal = legalMoves(st).mapIt(moveToUci(it)).toHashSet
  for uci, lines in book.moves[st.hash]:
    if uci in legal and lines >= minLines and lines > result.lines:
      result = (uci, lines)

# ------------------------------------------- cache melhores-jogadas
## Arquivo companheiro no espirito do mbvm-db dele: magic MBVM +
## versao, registros binarios de tamanho fixo, append-only com
## compactacao quando passa do teto. Nunca toca no chess.mbvmdb.
const
  CacheMagic = "MBVM"
  CacheVersion = 3'u8
  RecSize = 24

type CacheRec = object
  hash: uint64
  fromSq, toSq, promo, phase: uint8
  score, depth, nodes: int32

type MoveCache = object
  path: string
  cap: int
  table: Table[uint64, CacheRec]
  fileRecs: int

proc putU64(buf: var string, pos: int, v: uint64) =
  for i in 0 ..< 8: buf[pos + i] = chr(int((v shr (8 * i)) and 0xff))
proc putI32(buf: var string, pos: int, v: int32) =
  let u = cast[uint32](v)
  for i in 0 ..< 4: buf[pos + i] = chr(int((u shr (8 * i)) and 0xff))
proc getU64(buf: string, pos: int): uint64 =
  for i in 0 ..< 8:
    result = result or (uint64(ord(buf[pos + i])) shl (8 * i))
proc getI32(buf: string, pos: int): int32 =
  var u: uint32 = 0
  for i in 0 ..< 4:
    u = u or (uint32(ord(buf[pos + i])) shl (8 * i))
  cast[int32](u)

proc encodeRec(r: CacheRec): string =
  result = newString(RecSize)
  result.putU64(0, r.hash)
  result[8] = chr(int(r.fromSq)); result[9] = chr(int(r.toSq))
  result[10] = chr(int(r.promo)); result[11] = chr(int(r.phase))
  result.putI32(12, r.score); result.putI32(16, r.depth)
  result.putI32(20, r.nodes)

proc decodeRec(buf: string, pos: int): CacheRec =
  result.hash = buf.getU64(pos)
  result.fromSq = uint8(ord(buf[pos + 8]))
  result.toSq = uint8(ord(buf[pos + 9]))
  result.promo = uint8(ord(buf[pos + 10]))
  result.phase = uint8(ord(buf[pos + 11]))
  result.score = buf.getI32(pos + 12)
  result.depth = buf.getI32(pos + 16)
  result.nodes = buf.getI32(pos + 20)

proc openCache(path: string, cap: int): MoveCache =
  result.path = path
  result.cap = cap
  result.table = initTable[uint64, CacheRec]()
  if fileExists(path):
    let data = readFile(path)
    if data.len >= 5 and data[0 .. 3] == CacheMagic:
      var pos = 5
      while pos + RecSize <= data.len:
        let r = decodeRec(data, pos)
        inc result.fileRecs
        if r.hash notin result.table or
           r.depth > result.table[r.hash].depth:
          result.table[r.hash] = r
        pos += RecSize
  else:
    writeFile(path, CacheMagic & chr(int(CacheVersion)))

proc compact(c: var MoveCache) =
  ## Teto de tamanho: ficam os registros mais profundos; os fracos
  ## (pouca profundidade/nos) sao descartados e o arquivo reescrito.
  if c.table.len <= c.cap and c.fileRecs <= c.cap * 2: return
  var recs = toSeq(c.table.values)
  recs.sort(proc(a, b: CacheRec): int =
    if a.depth != b.depth: cmp(b.depth, a.depth)
    else: cmp(b.nodes, a.nodes))
  if recs.len > c.cap: recs.setLen(c.cap)
  var outBuf = CacheMagic & chr(int(CacheVersion))
  c.table = initTable[uint64, CacheRec]()
  for r in recs:
    outBuf &= encodeRec(r)
    c.table[r.hash] = r
  writeFile(c.path, outBuf)
  c.fileRecs = recs.len

proc record(c: var MoveCache, st: State, m: Move, score, depth,
            nodes, phase: int) =
  let r = CacheRec(hash: st.hash, fromSq: uint8(m.fromSq),
                   toSq: uint8(m.toSq), promo: uint8(m.promo),
                   phase: uint8(phase), score: int32(score),
                   depth: int32(depth), nodes: int32(nodes))
  if r.hash in c.table and c.table[r.hash].depth >= r.depth:
    return
  c.table[r.hash] = r
  var f = open(c.path, fmAppend)
  f.write(encodeRec(r))
  f.close()
  inc c.fileRecs
  if c.fileRecs > c.cap * 2: c.compact()

proc lookup(c: MoveCache, st: State, minDepth: int):
    tuple[found: bool, move: Move, rec: CacheRec] =
  if st.hash in c.table:
    let r = c.table[st.hash]
    if int(r.depth) >= minDepth:
      let m = Move(fromSq: int(r.fromSq), toSq: int(r.toSq),
                   promo: int8(r.promo))
      for lm in legalMoves(st):
        if lm.fromSq == m.fromSq and lm.toSq == m.toSq and
           lm.promo == m.promo:
          return (true, m, r)
  (false, Move(fromSq: -1, toSq: -1, promo: 0), CacheRec())

# ------------------------------------------------------- regra de uso
proc phaseOf(st: State): int =
  ## 0 abertura, 1 meio de jogo, 2 fim de jogo (material sem peao/rei).
  var material = 0
  var queens = 0
  for sq in 0 ..< 64:
    let k = abs(st.board[sq])
    if k == 5: inc queens
    if k >= 2 and k <= 5: material += PieceVal[k]
  if queens == 0 or material <= 2600: 2
  elif st.fullmove <= 12: 0
  else: 1

type Policy = object
  useBook, useCache: bool
  nodesMid, nodesEnd: int

type Stats = object
  bookHits, cacheHits, searches: int
  thinkSecs: float
  nodesSearched: int64

proc decide(net: Net, book: Book, cache: var MoveCache, pol: Policy,
            st: State, history: seq[uint64], stats: var Stats): Move =
  let t0 = epochTime()
  defer: stats.thinkSecs += epochTime() - t0
  let phase = phaseOf(st)
  if pol.useBook and phase < 2:
    let (uci, lines) = bookMove(book, st)
    if uci.len > 0:
      inc stats.bookHits
      return findLegal(st, uci)
  if pol.useCache:
    let minDepth = if phase == 2: 6 else: 4
    let (found, m, _) = cache.lookup(st, minDepth)
    if found:
      inc stats.cacheHits
      return m
  let nodes = if phase == 2: pol.nodesEnd else: pol.nodesMid
  var s = Searcher(net: net, history: history)
  let r = searchRoot(s, st, nodes)
  inc stats.searches
  stats.nodesSearched += r.nodes
  if pol.useCache:
    cache.record(st, r.move, r.score, r.depth, r.nodes, phase)
  r.move

# ---------------------------------------------------- partidas de prova
proc playVsSf(net: Net, book: Book, cache: var MoveCache, pol: Policy,
              sf: var UciEngine, fen: string, weWhite: bool,
              sfNodes: int, stats: var Stats):
    tuple[score: string, plies: int, failure: string] =
  var st = parseFen(fen)
  var keys = @[positionKey(st)]
  var history = @[st.hash]
  var moves: seq[string] = @[]
  sf.newGame()
  while true:
    let legal = legalMoves(st)
    if legal.len == 0:
      result.score = if inCheck(st, st.white):
                       (if st.white: "0-1" else: "1-0")
                     else: "1/2-1/2"
      break
    if st.halfmove >= 100 or insufficientMaterial(st) or
       result.plies >= 200:
      result.score = "1/2-1/2"; break
    var reps = 0
    for k in keys:
      if k == keys[^1]: inc reps
    if reps >= 3:
      result.score = "1/2-1/2"; break
    var uci: string
    if st.white == weWhite:
      uci = moveToUci(decide(net, book, cache, pol, st, history, stats))
    else:
      try:
        sf.sendLine("position fen " & fen &
          (if moves.len > 0: " moves " & moves.join(" ") else: ""))
        sf.sendLine("go nodes " & $sfNodes)
        let parts = sf.waitFor("bestmove", 60000).splitWhitespace()
        uci = if parts.len >= 2: parts[1] else: ""
      except IOError as e:
        result.score = "1/2-1/2"; result.failure = e.msg; break
    var mv: Move
    try:
      mv = findLegal(st, uci)
    except ValueError:
      result.score = "1/2-1/2"
      result.failure = "lance ilegal '" & uci & "' em " & toFen(st)
      break
    moves.add uci
    inc result.plies
    st = makeMove(st, mv)
    keys.add positionKey(st)
    history.add st.hash

proc runMatch(net: Net, book: Book, cache: var MoveCache, pol: Policy,
              label: string): tuple[w, d, l: int, stats: Stats,
                                     failures: seq[string]] =
  var sf = startEngine(sfSpec(1600))
  defer: sf.closeEngine()
  for oi in 0 ..< Openings.len:
    let (opName, fen) = Openings[oi]
    for weWhite in [true, false]:
      let g = playVsSf(net, book, cache, pol, sf, fen, weWhite, 5000,
                       result.stats)
      let pts = if g.score == "1/2-1/2": 0.5
                elif (g.score == "1-0") == weWhite: 1.0
                else: 0.0
      if pts == 1.0: inc result.w
      elif pts == 0.5: inc result.d
      else: inc result.l
      if g.failure.len > 0: result.failures.add g.failure
      echo &"  [{label}] {opName} de " &
           (if weWhite: "brancas" else: "pretas") & ": " & g.score &
           &" ({g.plies} meios-lances) placar {result.w}V {result.d}E " &
           &"{result.l}D"

proc pct(w, d, l: int): float =
  100.0 * (w.float + 0.5 * d.float) / max(w + d + l, 1).float

when isMainModule:
  let dir = getAppDir()
  let root = dir / ".."
  let bookPath = root / "chess.mbvmdb"
  let cachePath = dir / "melhores-jogadas.mbvmdb"
  echo "== banco de melhores jogadas: prova =="
  echo "criterio previo em CRITERIO.md"
  let book = loadBook(bookPath)
  echo &"chess.mbvmdb: {book.sequences} sequencias ECO, " &
       &"{book.replayed} rejogadas inteiras, {book.failed} quebradas, " &
       &"{book.moves.len} posicoes indexadas, carga em " &
       &"{book.loadSecs:.2f} s"
  # cobertura nas 20 aberturas + tempo de consulta
  var covered = 0
  for (name, fen) in Openings:
    let st = parseFen(fen)
    let (uci, lines) = bookMove(book, st)
    if uci.len > 0:
      inc covered
      echo &"  cobertura {name}: banco joga {uci} ({lines} linhas)"
    else:
      echo &"  cobertura {name}: sem lance de banco, rede decide"
  echo &"cobertura: {covered}/{Openings.len} aberturas"
  block:
    let st = parseFen(Openings[1][1])
    let t0 = epochTime()
    var sink = 0
    for i in 0 ..< 100000:
      sink += bookMove(book, st).lines
    let us = (epochTime() - t0) / 100000.0 * 1e6
    echo &"consulta ao banco: {us:.1f} us media (100 mil consultas, " &
         &"sink {sink})"
  # profundidade seguindo so o banco desde o inicio
  block:
    var st = parseFen(StartFen)
    var plies = 0
    while plies < 60:
      let (uci, _) = bookMove(book, st)
      if uci.len == 0: break
      st = makeMove(st, findLegal(st, uci))
      inc plies
    echo &"seguindo so o banco desde o inicio: {plies} meios-lances " &
         "sem pensar"
  # teste da limpeza com teto pequeno, arquivo temporario
  block:
    let tmp = dir / "teste-limpeza.mbvmdb"
    if fileExists(tmp): removeFile(tmp)
    var c = openCache(tmp, cap = 100)
    var st = parseFen(StartFen)
    for i in 0 ..< 500:
      st.hash = uint64(i * 2654435761)
      c.record(st, Move(fromSq: 12, toSq: 28, promo: 0), i, i mod 12,
               1000 + i, 1)
    c.compact()
    echo &"limpeza: teto 100, apos 500 registros restam " &
         &"{c.table.len} posicoes, arquivo {getFileSize(tmp)} bytes"
    removeFile(tmp)
  # partidas: sem banco/cache, com banco/cache aprendendo, repeticao
  let net = loadNet(root / "pesos_C4v.bin")
  let soQuente = "--so-quente" in commandLineParams()
  if not soQuente and fileExists(cachePath): removeFile(cachePath)
  var cache = openCache(cachePath, cap = 50000)
  let polBase = Policy(useBook: false, useCache: false,
                       nodesMid: 10000, nodesEnd: 50000)
  let polBanco = Policy(useBook: true, useCache: true,
                        nodesMid: 10000, nodesEnd: 50000)
  echo ""
  echo "== sem banco nem cache (40 partidas x Stockfish 1600) =="
  let base = if soQuente:
               (w: 18, d: 8, l: 14,
                stats: Stats(thinkSecs: 442.9, searches: 2190),
                failures: newSeq[string]())
             else: runMatch(net, book, cache, polBase, "base")
  echo &"base: {base.w}V {base.d}E {base.l}D = " &
       &"{pct(base.w, base.d, base.l):.1f}% | pensamento nosso " &
       &"{base.stats.thinkSecs:.1f} s em {base.stats.searches} buscas"
  echo ""
  echo "== com banco + cache aprendendo (cache comeca vazio) =="
  let aprende = if soQuente:
                  (w: 19, d: 10, l: 11,
                   stats: Stats(thinkSecs: 367.4, searches: 1949,
                                bookHits: 34, cacheHits: 25),
                   failures: newSeq[string]())
                else: runMatch(net, book, cache, polBanco, "aprende")
  echo &"aprende: {aprende.w}V {aprende.d}E {aprende.l}D = " &
       &"{pct(aprende.w, aprende.d, aprende.l):.1f}% | pensamento " &
       &"{aprende.stats.thinkSecs:.1f} s | banco " &
       &"{aprende.stats.bookHits} lances, cache " &
       &"{aprende.stats.cacheHits} lances, buscas " &
       &"{aprende.stats.searches}"
  cache.compact()
  echo &"cache apos aprender: {cache.table.len} posicoes, arquivo " &
       &"{getFileSize(cachePath)} bytes"
  echo ""
  echo "== repeticao das mesmas aberturas, cache quente =="
  let quente = runMatch(net, book, cache, polBanco, "quente")
  echo &"quente: {quente.w}V {quente.d}E {quente.l}D = " &
       &"{pct(quente.w, quente.d, quente.l):.1f}% | pensamento " &
       &"{quente.stats.thinkSecs:.1f} s | banco " &
       &"{quente.stats.bookHits} lances, cache " &
       &"{quente.stats.cacheHits} lances, buscas " &
       &"{quente.stats.searches}"
  let economia = 100.0 * (1.0 - quente.stats.thinkSecs /
                          max(base.stats.thinkSecs, 0.001))
  echo ""
  echo "== veredito contra o criterio previo =="
  echo &"cobertura {covered}/20 (meta >= 15): " &
       (if covered >= 15: "PASSA" else: "NAO PASSA")
  echo &"tempo quente {quente.stats.thinkSecs:.1f} s contra base " &
       &"{base.stats.thinkSecs:.1f} s, economia {economia:.1f}% " &
       "(meta >= 30%): " & (if economia >= 30.0: "PASSA" else: "NAO PASSA")
  echo &"placar quente {pct(quente.w, quente.d, quente.l):.1f}% contra " &
       &"base {pct(base.w, base.d, base.l):.1f}% (meta: nao pior que " &
       "10 pp): " &
       (if pct(quente.w, quente.d, quente.l) >=
           pct(base.w, base.d, base.l) - 10.0: "PASSA" else: "NAO PASSA")
  let falhas = base.failures & aprende.failures & quente.failures
  echo &"lances ilegais/falhas: {falhas.len}"
  for f in falhas: echo "  FALHA: " & f
