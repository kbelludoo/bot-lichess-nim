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

suite "loop principal alimenta aprendizado bot-lichess-nim":
  test "ciclos de stream ok/erro gravam log e retomam pesos":
    # Replica o padrao do runEventStream: medidas do ciclo geram a espera
    # e ficam pendentes; o ciclo seguinte julga bom (stream ok) ou ruim.
    let caminho = getTempDir() / "mini_ia_loop_teste_bot-lichess-nim.log"
    removeFile(caminho)
    var ia = novaMiniIaLichess(caminho)
    var pendente = MedidasLichess()
    var temPendente = false
    var errosRecentes = 0
    var estaveis = 0
    var registros = 0
    let ciclos = [(true, 350.0, 1), (false, 2500.0, 0),
                  (false, 2900.0, 2), (true, 500.0, 1)]
    for _ in 1 .. 10:
      for (streamOk, latencia, partidas) in ciclos:
        if temPendente:
          ia.registrarResultado(pendente, funcionou = streamOk)
          inc registros
        if streamOk:
          inc estaveis
          errosRecentes = 0
        else:
          inc errosRecentes
          estaveis = 0
        pendente = MedidasLichess(errosStream: errosRecentes.float,
          latenciaApiMs: latencia, partidasAtivas: partidas.float,
          conexoesEstaveis: estaveis.float)
        temPendente = true
        let ajuste = ia.esperaReconexaoStreamMs(pendente)
        check ajuste >= AjusteMinimo and ajuste <= AjusteMaximo
    check registros == 39
    let conteudo = readFile(caminho)
    check conteudo.count("resultado=bom") == 19
    check conteudo.count("resultado=ruim") == 20
    check "entradas=0.000,0.000,0.000,0.000" notin conteudo
    var ia2 = novaMiniIaLichess(caminho)
    check ia2.pesos == ia.pesos
    check ia2.esperaReconexaoStreamMs(pendente) ==
          ia.esperaReconexaoStreamMs(pendente)
    echo "  loop: registros=", registros, " bom=19 ruim=20 pesos=", ia.pesos,
         " ajuste=", ia.esperaReconexaoStreamMs(pendente)
    removeFile(caminho)

  test "falha de log nao derruba registrarResultado":
    var ia = novaMiniIaLichess(
      getTempDir() / "mini_ia_pasta_inexistente_xyz" / "mini_ia.log")
    var m = MedidasLichess()
    m.errosStream = 2.0
    ia.registrarResultado(m, funcionou = false)  # nao pode levantar
    let ajuste = ia.esperaReconexaoStreamMs(m)
    check ajuste >= AjusteMinimo and ajuste <= AjusteMaximo
