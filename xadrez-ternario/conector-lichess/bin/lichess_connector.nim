## Lichess connector helper: public API only, no token.
## Offline study only: finished games, opening explorer statistics,
## cloud evaluations already computed, public profile/rating.
## Never live assistance in a rated game, never play or challenge
## on the user's account. Rate limit respected with a minimum
## interval between calls, a small local cache and a clean 429
## message instead of a crash.
import std/[httpclient, json, os, strutils, times, uri, hashes]

const
  UserAgent = "muse-lichess-connector/1.0 (offline study; kbelludoo)"
  MinIntervalMs = 1100
  CacheTtlSec = 3600

proc fail(msg: string) {.noreturn.} =
  stderr.writeLine("error: " & msg)
  quit(1)

proc cacheDir(): string =
  result = getHomeDir() / ".cache" / "lichess-connector"
  createDir(result)

proc cachePath(url: string): string =
  cacheDir() / ("c" & $hash(url) & ".json")

proc throttle() =
  ## Keep at least MinIntervalMs between real network calls.
  let stamp = cacheDir() / "last-call.txt"
  let nowMs = int64(epochTime() * 1000)
  if fileExists(stamp):
    try:
      let last = parseBiggestInt(readFile(stamp).strip())
      let wait = MinIntervalMs - int(nowMs - last)
      if wait > 0: sleep(wait)
    except CatchableError:
      discard
  writeFile(stamp, $int64(epochTime() * 1000))

proc fetch(url, accept: string, useCache = true): string =
  let cp = cachePath(url)
  if useCache and fileExists(cp):
    let age = epochTime() - getLastModificationTime(cp).toUnixFloat()
    if age < CacheTtlSec.float:
      return readFile(cp)
  throttle()
  let proxyUrl = getEnv("https_proxy", getEnv("HTTPS_PROXY"))
  var client: HttpClient
  if proxyUrl.len > 0:
    client = newHttpClient(userAgent = UserAgent, proxy = newProxy(proxyUrl),
        timeout = 30000)
  else:
    client = newHttpClient(userAgent = UserAgent, timeout = 30000)
  client.headers = newHttpHeaders({"Accept": accept})
  var resp: Response
  try:
    resp = client.get(url)
  except CatchableError as e:
    fail("network error reaching Lichess: " & e.msg)
  let code = resp.code.int
  let body = resp.body
  if code == 429:
    fail("Lichess rate limit (HTTP 429): wait a minute and try again; " &
        "cached answers keep working meanwhile")
  if code == 404:
    fail("not found on Lichess (HTTP 404): " & url)
  if code != 200:
    fail("Lichess answered HTTP " & $code & ": " & body[0 ..< min(200, body.len)])
  if useCache:
    writeFile(cp, body)
  body

proc printJson(node: JsonNode) =
  echo node.pretty()

proc cmdPerfil(user: string) =
  let body = fetch("https://lichess.org/api/user/" & encodeUrl(user),
      "application/json")
  var j: JsonNode
  try: j = parseJson(body)
  except CatchableError: fail("profile answer was not JSON")
  var perfs = newJObject()
  for name, p in j{"perfs"}:
    if p{"games"}.getInt() > 0:
      perfs[name] = %*{"rating": p{"rating"}.getInt(),
          "games": p{"games"}.getInt(), "rd": p{"rd"}.getInt()}
  printJson(%*{
    "username": j{"username"}.getStr(),
    "title": j{"title"}.getStr(),
    "online": j{"online"}.getBool(),
    "perfs": perfs,
    "count": j{"count"}
  })

proc cmdPartidas(user: string, maxGames: int) =
  let url = "https://lichess.org/api/games/user/" & encodeUrl(user) &
      "?max=" & $maxGames & "&finished=true"
  let body = fetch(url, "application/x-ndjson", useCache = false)
  var outGames = newJArray()
  for line in body.splitLines():
    if line.strip().len == 0: continue
    var g: JsonNode
    try: g = parseJson(line)
    except CatchableError: continue
    proc side(s: JsonNode): JsonNode =
      %*{"name": s{"user"}{"name"}.getStr(),
         "title": s{"user"}{"title"}.getStr(),
         "rating": s{"rating"}.getInt()}
    outGames.add(%*{
      "id": g{"id"}.getStr(),
      "speed": g{"speed"}.getStr(),
      "status": g{"status"}.getStr(),
      "winner": g{"winner"}.getStr(),
      "white": side(g{"players"}{"white"}),
      "black": side(g{"players"}{"black"}),
      "opening": g{"opening"}{"name"}.getStr(),
      "moves": g{"moves"}.getStr()
    })
  printJson(%*{"user": user, "games": outGames})

proc cmdExplorador(fen, base: string) =
  var url: string
  if base == "lichess":
    url = "https://explorer.lichess.ovh/lichess?variant=standard" &
        "&speeds=blitz,rapid,classical&ratings=1600,1800,2000,2200,2500" &
        "&fen=" & encodeUrl(fen) & "&topGames=0&recentGames=0"
  else:
    url = "https://explorer.lichess.ovh/masters?fen=" & encodeUrl(fen) &
        "&topGames=0&recentGames=0"
  let body = fetch(url, "application/json")
  var j: JsonNode
  try: j = parseJson(body)
  except CatchableError: fail("explorer answer was not JSON")
  let total = j{"white"}.getInt() + j{"draws"}.getInt() + j{"black"}.getInt()
  var moves = newJArray()
  for m in j{"moves"}:
    let t = m{"white"}.getInt() + m{"draws"}.getInt() + m{"black"}.getInt()
    moves.add(%*{
      "san": m{"san"}.getStr(), "uci": m{"uci"}.getStr(),
      "games": t,
      "white_pct": if t > 0: m{"white"}.getInt() * 100 div t else: 0,
      "draw_pct": if t > 0: m{"draws"}.getInt() * 100 div t else: 0,
      "black_pct": if t > 0: m{"black"}.getInt() * 100 div t else: 0,
      "average_rating": m{"averageRating"}.getInt(),
      "opening": m{"opening"}{"name"}.getStr()
    })
  printJson(%*{"base": base, "fen": fen, "total_games": total,
      "white": j{"white"}.getInt(), "draws": j{"draws"}.getInt(),
      "black": j{"black"}.getInt(), "moves": moves})

proc cmdAvaliacao(fen: string) =
  let url = "https://lichess.org/api/cloud-eval?fen=" & encodeUrl(fen) &
      "&multiPv=1"
  let body = fetch(url, "application/json")
  var j: JsonNode
  try: j = parseJson(body)
  except CatchableError: fail("cloud-eval answer was not JSON")
  var pv = newJObject()
  if j{"pvs"}.kind == JArray and j{"pvs"}.len > 0:
    pv = j{"pvs"}[0]
  printJson(%*{"fen": j{"fen"}.getStr(), "depth": j{"depth"}.getInt(),
      "knodes": j{"knodes"}.getInt(), "cp": pv{"cp"}.getInt(),
      "mate": pv{"mate"}.getInt(), "best_line": pv{"moves"}.getStr()})

proc cmdSaude() =
  let body = fetch("https://explorer.lichess.ovh/masters?fen=" &
      encodeUrl("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1") &
      "&topGames=0&recentGames=0", "application/json")
  var j: JsonNode
  try: j = parseJson(body)
  except CatchableError: fail("health answer was not JSON")
  printJson(%*{"ok": true, "explorer_total_games":
      j{"white"}.getInt() + j{"draws"}.getInt() + j{"black"}.getInt()})

when isMainModule:
  let args = commandLineParams()
  if args.len == 0:
    fail("usage: lichess_connector saude | perfil <user> | " &
        "partidas <user> [max] | explorador <fen> [masters|lichess] | " &
        "avaliacao <fen>")
  case args[0]
  of "saude": cmdSaude()
  of "perfil":
    if args.len < 2: fail("perfil needs a username")
    cmdPerfil(args[1])
  of "partidas":
    if args.len < 2: fail("partidas needs a username")
    let n = if args.len >= 3: parseInt(args[2]) else: 10
    if n < 1 or n > 300: fail("max must be between 1 and 300")
    cmdPartidas(args[1], n)
  of "explorador":
    if args.len < 2: fail("explorador needs a FEN")
    cmdExplorador(args[1], if args.len >= 3: args[2] else: "masters")
  of "avaliacao":
    if args.len < 2: fail("avaliacao needs a FEN")
    cmdAvaliacao(args[1])
  else:
    fail("unknown command: " & args[0])
