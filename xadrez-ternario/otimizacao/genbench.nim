include motor_base
let net = loadNet(getAppDir() / "pesos_C4v.bin")
for (name, fen) in Openings:
  var state = parseFen(fen)
  var s0 = Searcher(net: net, history: @[state.hash])
  for ply in 0 ..< 12:
    if legalMoves(state).len == 0: break
    let r = searchRoot(s0, state, 2000)
    state = makeMove(state, r.move)
  echo "  (\"", name, "\", \"", toFen(state), "\"),"
