include "motor_conjunto_livro.nim"
if commandLineParams() == @["--fake"]:
  for line in stdin.lines:
    case line
    of "uci": 
      stdout.write "uci"; stdout.flushFile(); sleep(25); echo "ok"
    of "isready": 
      stdout.write "ignored\r\nreadyok\r\n"; stdout.flushFile()
    of "ping": 
      stdout.write repeat('x', 5000) & "\r\npong\r\n"; stdout.flushFile()
    of "quit": quit(0)
    else: discard
  quit(0)
var e = startEngine(EngSpec(name: "synthetic", cmd: absolutePath(getAppFilename()), args: @["--fake"]))
try:
  e.sendLine("ping")
  doAssert e.readLineTimeout(1000) == repeat('x', 5000)
  doAssert e.waitFor("pong", 1000) == "pong"
  let started = epochTime()
  var timed = false
  try: discard e.readLineTimeout(80)
  except IOError as err: timed = err.msg.contains("timeout")
  doAssert timed
  doAssert epochTime() - started < 2.0
  e.sendLine("quit")
  var ended = false
  try: discard e.readLineTimeout(1000)
  except IOError as err: ended = err.msg.contains("processo encerrou")
  doAssert ended
  echo "synthetic UCI handshake, split/multiline, 5000-byte line, timeout, EOF: OK"
finally:
  closeEngine(e)
