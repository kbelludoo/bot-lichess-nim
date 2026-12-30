## Teste da mini IA do bot-lichess-nim: empacotamento ternario,
## limite do ajuste e aprendizado mudando a saida.
import std/[os, strutils]
import std/unittest
import mini_ia

suite "mini IA bot-lichess-nim":
  test "empacotamento ternario 5 por byte sem erro":
    var pesos: seq[int]
    for i in 0 ..< 20: pesos.add((i mod 3) - 1)
    let bytes = empacotarTernario(pesos)
    check bytes.len == 4
    check desempacotarTernario(bytes, 20) == pesos

  test "sem dados devolve a base e extremo respeita o limite":
    let ia = novaMiniIaLichess()
    check ia.esperaReconexaoStreamMs(MedidasLichess()) == AjusteBase
    var m = MedidasLichess()
    m.errosStream = 1000.0
    let ajuste = ia.esperaReconexaoStreamMs(m)
    check ajuste >= AjusteMinimo and ajuste <= AjusteMaximo

  test "aprendizado muda a saida":
    var ia = novaMiniIaLichess()
    var m = MedidasLichess()
    m.errosStream = 5.0
    let antes = ia.esperaReconexaoStreamMs(m)
    for _ in 1 .. 30:
      ia.registrarResultado(m, funcionou = false)
    let depois = ia.esperaReconexaoStreamMs(m)
    echo "  ajuste antes=", antes, " depois de aprender=", depois,
         " pesos=", ia.pesos, " empacotados=", ia.pesosEmpacotados().len, " byte(s)"
    check depois != antes

suite "log persistente mini IA bot-lichess-nim":
  test "aprender grava log legivel e nova instancia retoma":
    let caminho = getTempDir() / "mini_ia_log_teste_bot-lichess-nim.log"
    removeFile(caminho)
    var m = MedidasLichess()
    m.latenciaApiMs = 1000.0
    var ia = novaMiniIaLichess(caminho)
    for _ in 1 .. 30:
      ia.registrarResultado(m, funcionou = false)
    check fileExists(caminho)
    let conteudo = readFile(caminho)
    check "ts=" in conteudo
    check "entradas=" in conteudo
    check "ajuste=" in conteudo
    check "resultado=ruim" in conteudo
    check "pesos=" in conteudo
    var ia2 = novaMiniIaLichess(caminho)
    check ia2.pesos == ia.pesos
    check ia2.esperaReconexaoStreamMs(m) == ia.esperaReconexaoStreamMs(m)
    echo "  log: ", conteudo.splitLines()[^2]
    removeFile(caminho)

  test "log ausente ou corrompido nao quebra":
    let caminho = getTempDir() / "mini_ia_log_teste_bot-lichess-nim.log"
    removeFile(caminho)
    check novaMiniIaLichess(caminho).pesos == novaMiniIaLichess("").pesos
    writeFile(caminho, "lixo sem pesos\npesos=zz\npesos=\n")
    check novaMiniIaLichess(caminho).pesos == novaMiniIaLichess("").pesos
    removeFile(caminho)
