## Livro dos mestres: constroi offline, a partir do explorador de
## aberturas do Lichess (base de mestres, API publica sem token), uma
## arvore de aberturas com estatistica real de vitorias/empates/
## derrotas por lance. So estudo offline: nenhuma consulta ao vivo
## em partida. O motor consulta o arquivo pre-compilado
## livro-mestres.mbvmdb ao lado dele, sem rede.
##
## Uso: ./livro_mestres [maxPedidos] [profundidadeMeiosLances]
## Padrao: 900 pedidos, 20 meios-lances, 1,1 s entre pedidos reais,
## cache bruto em livro-cache/ (retomavel sem gastar rede de novo).
## Compilar: nim c -d:release -d:ssl -d:fase3Include livro_mestres.nim

import std/[httpclient, json, uri, os, tables, sets, heapqueue, times]
include "../troca-lichess/motor_ternario.nim"

const
  MinGamesStore = 50    # amostra minima para o lance entrar no livro
  MinGamesExpand = 100  # amostra minima para aprofundar a arvore
  MaxBranch = 10         # continuacoes aprofundadas por posicao
  BookMagic = "MBVM"
  BookVersion = 4'u8
  RecSize = 32

type
  BookRec = object
    hash: uint64
    fromSq, toSq, promo, depth: uint8
    games, white, draws, black: uint32
    scorePermille: int32  # pontuacao esperada de quem joga, x1000
  Node = object
    negGames: int  # fila de prioridade: maior amostra primeiro
    fen: string
    depth: int

proc `<`(a, b: Node): bool = a.negGames < b.negGames

proc bookKey(st: State): uint64 =
  ## Chave normalizada: en passant fora do hash, para transposicao
  ## nao quebrar a consulta. Legalidade e conferida na consulta.
  result = st.hash
  if st.epSq >= 0: result = result xor ZEp[st.epSq mod 8]

proc client(): HttpClient =
  let proxyUrl = getEnv("https_proxy", getEnv("HTTPS_PROXY"))
  if proxyUrl.len > 0:
    result = newHttpClient(proxy = newProxy(proxyUrl), timeout = 30000)
  else:
    result = newHttpClient(timeout = 30000)
  result.headers = newHttpHeaders(
    {"User-Agent": "xadrez-ternario livro offline (kbelludoo)"})

var requestsMade = 0
proc fetch(c: HttpClient, fen, cacheDir: string, key: uint64): JsonNode =
  let cachePath = cacheDir / (toHex(key) & ".json")
  if fileExists(cachePath):
    return parseJson(readFile(cachePath))
  let url = "https://explorer.lichess.ovh/masters?fen=" &
            encodeUrl(fen) & "&topGames=0&recentGames=0"
  for attempt in 1 .. 4:
    sleep(1100)  # rate limit: ~1 pedido por segundo
    try:
      let body = c.getContent(url)
      inc requestsMade
      writeFile(cachePath, body)
      return parseJson(body)
    except CatchableError as e:
      stderr.writeLine("  pedido falhou (tentativa " & $attempt &
                       "): " & e.msg)
      if attempt == 4: raise
      sleep(5000 * attempt)

proc putU64(buf: var string, pos: int, v: uint64) =
  for i in 0 ..< 8: buf[pos + i] = chr(int((v shr (8 * i)) and 0xff))
proc putU32(buf: var string, pos: int, v: uint32) =
  for i in 0 ..< 4: buf[pos + i] = chr(int((v shr (8 * i)) and 0xff))
proc putI32(buf: var string, pos: int, v: int32) =
  putU32(buf, pos, cast[uint32](v))

proc encodeRec(r: BookRec): string =
  result = newString(RecSize)
  result.putU64(0, r.hash)
  result[8] = chr(int(r.fromSq)); result[9] = chr(int(r.toSq))
  result[10] = chr(int(r.promo)); result[11] = chr(int(r.depth))
  result.putU32(12, r.games); result.putU32(16, r.white)
  result.putU32(20, r.draws); result.putU32(24, r.black)
  result.putI32(28, r.scorePermille)

proc adjustedScore(r: BookRec): float =
  ## Pontuacao esperada com encolhimento para 50% em amostra pequena:
  ## lance com 50 partidas nao ganha de lance solido com 50 mil so
  ## por sorte estatistica.
  let points = r.scorePermille.float / 1000.0 * r.games.float
  (points + 50.0) / (r.games.float + 100.0)

when isMainModule:
  let args = commandLineParams()
  let maxRequests = if args.len > 0: parseInt(args[0]) else: 900
  let maxDepth = if args.len > 1: parseInt(args[1]) else: 20
  let dir = getAppDir()
  let cacheDir = dir / "livro-cache"
  createDir(cacheDir)
  let c = client()
  var queue = initHeapQueue[Node]()
  queue.push(Node(negGames: -3_000_000, fen: StartFen, depth: 0))
  var visited = initHashSet[uint64]()
  var records: seq[BookRec] = @[]
  var positions = 0
  var depthHist: array[64, int]
  let t0 = epochTime()
  echo "== livro dos mestres (offline, explorador Lichess) =="
  echo &"teto {maxRequests} pedidos, profundidade {maxDepth} " &
       &"meios-lances, amostra minima {MinGamesStore} para guardar, " &
       &"{MinGamesExpand} para aprofundar"
  while queue.len > 0 and requestsMade < maxRequests:
    let node = queue.pop()
    let st = parseFen(node.fen)
    let key = bookKey(st)
    if key in visited: continue
    visited.incl key
    let j = fetch(c, node.fen, cacheDir, key)
    inc positions
    if node.depth < 64: inc depthHist[node.depth]
    if positions mod 100 == 0:
      echo &"  {positions} posicoes, {records.len} lances, " &
           &"{requestsMade} pedidos, fila {queue.len}, " &
           &"{epochTime() - t0:.0f} s"
    if not j.hasKey("moves"): continue
    var branch = 0
    for m in j["moves"]:
      let w = m["white"].getInt; let d = m["draws"].getInt
      let b = m["black"].getInt
      let games = w + d + b
      if games < MinGamesStore: continue
      var mv: Move
      try:
        mv = findLegal(st, m["uci"].getStr)
      except ValueError:
        continue  # so lance legal entra
      let points = if st.white: w.float + 0.5 * d.float
                   else: b.float + 0.5 * d.float
      records.add BookRec(
        hash: key, fromSq: uint8(mv.fromSq), toSq: uint8(mv.toSq),
        promo: uint8(mv.promo), depth: uint8(node.depth),
        games: uint32(games), white: uint32(w), draws: uint32(d),
        black: uint32(b),
        scorePermille: int32(round(1000.0 * points / games.float)))
      if node.depth < maxDepth and games >= MinGamesExpand and
         branch < MaxBranch:
        inc branch
        let child = makeMove(st, mv)
        if bookKey(child) notin visited:
          queue.push(Node(negGames: -games, fen: toFen(child),
                          depth: node.depth + 1))
  records.sort(proc(a, b: BookRec): int =
    if a.hash != b.hash: cmp(a.hash, b.hash)
    elif a.fromSq != b.fromSq: cmp(a.fromSq, b.fromSq)
    else: cmp(a.toSq, b.toSq))
  var outBuf = BookMagic & chr(int(BookVersion))
  outBuf.setLen(9)
  outBuf.putU32(5, uint32(records.len))
  for r in records: outBuf &= encodeRec(r)
  let bookPath = dir / "livro-mestres.mbvmdb"
  writeFile(bookPath, outBuf)
  # indice em memoria para medir cobertura e consulta
  var byPos = initTable[uint64, seq[BookRec]]()
  for r in records:
    byPos.mgetOrPut(r.hash, @[]).add r
  proc bookBest(st: State): tuple[uci: string, rec: BookRec] =
    result.uci = ""
    let key = bookKey(st)
    if key notin byPos: return
    let legal = legalMoves(st).mapIt(moveToUci(it)).toHashSet
    var cand: seq[(string, BookRec, float)] = @[]
    var bestAdj = -1.0
    for r in byPos[key]:
      let uci = sqName(int(r.fromSq)) & sqName(int(r.toSq)) &
        (if r.promo != 0: $"nbrq"[int(r.promo) - 2] else: "")
      if uci notin legal: continue
      let adj = adjustedScore(r)
      cand.add (uci, r, adj)
      if adj > bestAdj: bestAdj = adj
    # entre lances a ate 3 pontos do melhor, o mais jogado pelos
    # mestres: linha principal, que o livro cobre mais fundo
    var bestGames = -1
    for (uci, r, adj) in cand:
      if adj >= bestAdj - 0.03 and int(r.games) > bestGames:
        bestGames = int(r.games)
        result = (uci, r)
  var covered = 0
  echo ""
  for (name, fen) in Openings:
    let st = parseFen(fen)
    let (uci, r) = bookBest(st)
    if uci.len > 0:
      inc covered
      echo &"  cobertura {name}: livro joga {uci} " &
           &"({r.scorePermille.float / 10.0:.1f}% em {r.games} " &
           &"partidas de mestres)"
    else:
      echo &"  cobertura {name}: fora do livro, rede decide"
  block:
    let st = parseFen(StartFen)
    let tq = epochTime()
    var sink = 0
    for i in 0 ..< 100000:
      sink += int(bookBest(st).rec.games)
    let us = (epochTime() - tq) / 100000.0 * 1e6
    echo &"consulta ao livro: {us:.1f} us media (100 mil, sink {sink})"
  block:
    var st = parseFen(StartFen)
    var line: seq[string] = @[]
    while line.len < 60:
      let (uci, _) = bookBest(st)
      if uci.len == 0: break
      line.add uci
      st = makeMove(st, findLegal(st, uci))
    echo &"seguindo so o livro desde o inicio: {line.len} " &
         &"meios-lances: {line.join(\" \")}"
  var hist: seq[string] = @[]
  for d in 0 .. maxDepth:
    if depthHist[d] > 0: hist.add &"{d}:{depthHist[d]}"
  echo ""
  echo &"posicoes no livro: {byPos.len} ({positions} consultadas)"
  echo &"lances guardados: {records.len}"
  echo &"arquivo: {bookPath} ({getFileSize(bookPath)} bytes)"
  echo &"pedidos reais ao explorador: {requestsMade} " &
       &"(cache em livro-cache/, retomavel)"
  echo &"cobertura nas 20 aberturas de prova: {covered}/20"
  echo &"posicoes por profundidade (meios-lances): {hist.join(\" \")}"
  echo &"tempo total: {epochTime() - t0:.0f} s"
  writeFile(dir / "livro-mestres.manifesto.txt",
    "livro dos mestres (offline)\n" &
    "fonte: explorador de aberturas do Lichess, base de mestres, " &
    "API publica sem token, ~1 pedido/s, cache em livro-cache/\n" &
    &"profundidade maxima: {maxDepth} meios-lances\n" &
    &"amostra minima: {MinGamesStore} partidas para guardar, " &
    &"{MinGamesExpand} para aprofundar, ate {MaxBranch} " &
    "continuacoes por posicao, fila por maior amostra\n" &
    &"posicoes: {byPos.len}\nlances: {records.len}\n" &
    &"arquivo: livro-mestres.mbvmdb ({getFileSize(bookPath)} bytes)\n" &
    &"cobertura 20 aberturas de prova: {covered}/20\n" &
    &"pedidos reais: {requestsMade}\n" &
    "uso: so offline construindo o livro; motor consulta o " &
    "arquivo local, nenhuma consulta ao vivo em partida\n")
