## Fonte offline de pontuacao do banco: explorador de aberturas do
## Lichess (mestres e jogadores) e avaliacao em nuvem ja calculada.
## SO estudo offline e construcao do livro. Consulta ao vivo durante
## partida valendo seria assistencia externa e fica fora do desenho.
## API publica sem token, 1 pedido por segundo, cache em arquivo.

import std/[httpclient, json, uri, os]
include "../motor.nim"

proc client(): HttpClient =
  let proxyUrl = getEnv("https_proxy", getEnv("HTTPS_PROXY"))
  if proxyUrl.len > 0:
    result = newHttpClient(proxy = newProxy(proxyUrl), timeout = 30000)
  else:
    result = newHttpClient(timeout = 30000)
  result.headers = newHttpHeaders(
    {"User-Agent": "xadrez-ternario estudo offline (kbelludoo)"})

proc fetch(c: HttpClient, url, cachePath: string): JsonNode =
  if fileExists(cachePath):
    return parseJson(readFile(cachePath))
  sleep(1000)  # rate limit: 1 pedido por segundo
  let body = c.getContent(url)
  writeFile(cachePath, body)
  parseJson(body)

proc bestMove(j: JsonNode, whiteToMove: bool):
    tuple[uci: string, games: int, scorePct: float] =
  ## Melhor lance do explorador: maior pontuacao esperada de quem
  ## joga, exigindo amostra minima de 20 partidas.
  result = ("", 0, -1.0)
  if j.isNil or not j.hasKey("moves"): return
  for m in j["moves"]:
    let w = m["white"].getInt; let d = m["draws"].getInt
    let b = m["black"].getInt
    let games = w + d + b
    if games < 20: continue
    let pct = if whiteToMove: 100.0 * (w.float + 0.5 * d.float) / games.float
              else: 100.0 * (b.float + 0.5 * d.float) / games.float
    if pct > result.scorePct:
      result = (m["uci"].getStr, games, pct)

when isMainModule:
  let dir = getAppDir()
  let cacheDir = dir / "lichess-cache"
  createDir(cacheDir)
  let net = loadNet(dir / ".." / "pesos_C4v.bin")
  let c = client()
  var covMasters, covPlayers, covCloud, agreeMasters, signAgree = 0
  var sumAbsDiffCp = 0.0
  var diffCount = 0
  echo "== explorador Lichess offline x nossa busca (20 aberturas) =="
  for oi in 0 ..< Openings.len:
    let (name, fen) = Openings[oi]
    let st = parseFen(fen)
    var s = Searcher(net: net, history: @[st.hash])
    let r = searchRoot(s, st, 10000)
    let ourUci = moveToUci(r.move)
    let ourCpWhite = if st.white: r.score else: -r.score
    let enc = encodeUrl(fen)
    let masters = fetch(c,
      "https://explorer.lichess.ovh/masters?fen=" & enc & "&topGames=0",
      cacheDir / ("masters-" & $oi & ".json"))
    var players: JsonNode = nil
    try:
      players = fetch(c,
        "https://explorer.lichess.ovh/lichess?fen=" & enc &
        "&speeds=blitz,rapid,classical&ratings=1800,2000,2200,2500" &
        "&topGames=0",
        cacheDir / ("players-" & $oi & ".json"))
    except CatchableError:
      players = nil  # base de jogadores pede autenticacao (401)
    var cloudCp = int.low
    var cloudMove = ""
    try:
      let cloud = fetch(c,
        "https://lichess.org/api/cloud-eval?fen=" & enc & "&multiPv=1",
        cacheDir / ("cloud-" & $oi & ".json"))
      if cloud.hasKey("pvs") and cloud["pvs"].len > 0:
        cloudCp = cloud["pvs"][0]["cp"].getInt(int.low)
        cloudMove = cloud["pvs"][0]["moves"].getStr.splitWhitespace()[0]
    except CatchableError:
      discard
    let bm = bestMove(masters, st.white)
    let bp = bestMove(players, st.white)
    if bm.uci.len > 0: inc covMasters
    if bp.uci.len > 0: inc covPlayers
    if cloudCp != int.low:
      inc covCloud
      sumAbsDiffCp += abs(cloudCp - ourCpWhite).float
      inc diffCount
      if (cloudCp >= 0) == (ourCpWhite >= 0): inc signAgree
    if bm.uci == ourUci: inc agreeMasters
    echo &"{name}: nossa {ourUci} ({ourCpWhite} cp) | mestres " &
         (if bm.uci.len > 0: &"{bm.uci} {bm.scorePct:.1f}% em " &
            &"{bm.games} partidas" else: "sem amostra") &
         " | jogadores " &
         (if bp.uci.len > 0: &"{bp.uci} {bp.scorePct:.1f}% em " &
            &"{bp.games}" else: "sem amostra") &
         " | nuvem " &
         (if cloudCp != int.low: &"{cloudMove} {cloudCp} cp"
          else: "sem avaliacao")
  echo ""
  echo &"cobertura mestres: {covMasters}/20 | jogadores: " &
       &"{covPlayers}/20 | nuvem: {covCloud}/20"
  echo &"nosso lance = melhor dos mestres: {agreeMasters}/20"
  if diffCount > 0:
    echo &"nota nossa x nuvem: diferenca media " &
         &"{sumAbsDiffCp / diffCount.float:.0f} cp, mesmo sinal em " &
         &"{signAgree}/{diffCount}"
  echo "uso: so offline, construindo o livro; ao vivo em partida " &
       "valendo seria assistencia externa, fora do desenho"
