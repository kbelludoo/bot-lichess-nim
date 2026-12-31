## Bancada de formatos para a IA do xadrez ternario (conjunto 4xG512).
## Mesmo teste da julgadora do TFT: float, int8 e planos de bits
## (camada +1, camada -1, zero implicito), pesos reais do pacote
## promovido em 2026-12-31, checksum identico nas mesmas posicoes.
##
## Dois modos:
##  - cheia: avaliacao do zero (todas as pecas), como no teste do TFT;
##  - incremental: copia do acumulador + 2 linhas (lance tipico sem
##    captura), que e o caminho quente do bot na busca.
## Cabeca comum int8/planos = tabela de contribuicao do motor atual;
## float usa tanh direto (acumulador float nao e discreto, sem tabela).
import std/[strutils, times, math, algorithm]

const Nin = 768
const H = 512
const YScale = 500.0'f32
const PesosEmb = staticRead("../ciclo-2026-12-31/pacote-promocao/pesos_C2.bin")
const PosEmb = staticRead("posicoes-amostra.txt")

proc fastTanh(x: float32): float32 {.inline.} =
  let c = clamp(x, -4.0'f32, 4.0'f32)
  let x2 = c * c
  let x4 = x2 * x2
  let x6 = x4 * x2
  c * (135135.0'f32 + 17325.0'f32 * x2 + 378.0'f32 * x4 + x6) /
    (135135.0'f32 + 62370.0'f32 * x2 + 3150.0'f32 * x4 + 28.0'f32 * x6)

proc ctzll(x: uint64): cint {.importc: "__builtin_ctzll", nodecl.}

type Net = object
  t1: seq[int8]
  t2: seq[int8]
  s1, s2, b1: seq[float32]
  b2: float32
  contrib: seq[float32]
  wF: seq[float32]        # float: t1 * s1[k]
  w2F: seq[float32]       # float: t2 * s2
  plus, minus: seq[uint64] # planos: Nin linhas x 8 palavras

proc unpackTernary(packed: openArray[uint8], n: int): seq[int8] =
  result = newSeq[int8](n)
  for i in 0 ..< n:
    result[i] = int8(int(packed[i div 5]) div [1, 3, 9, 27, 81][i mod 5] mod 3 - 1)

proc loadNets(): seq[Net] =
  let data = PesosEmb
  var off = 0
  while off < data.len:
    doAssert data[off .. off + 3] == "XDT1"
    var o = off + 4
    proc rdI32(): int32 =
      copyMem(addr result, unsafeAddr data[o], 4); o += 4
    proc rdF32(): float32 =
      copyMem(addr result, unsafeAddr data[o], 4); o += 4
    proc rdF32Seq(n: int): seq[float32] =
      result = newSeq[float32](n)
      copyMem(addr result[0], unsafeAddr data[o], n * 4); o += n * 4
    let h = int(rdI32()); let kind = int(rdI32())
    doAssert h == H and kind == 2
    var net: Net
    net.s1 = rdF32Seq(H); net.s2 = rdF32Seq(H); net.b1 = rdF32Seq(H)
    net.b2 = rdF32()
    let n1 = Nin * H
    let p1len = (n1 + 4) div 5
    var p1 = newSeq[uint8](p1len)
    copyMem(addr p1[0], unsafeAddr data[o], p1len); o += p1len
    net.t1 = unpackTernary(p1, n1)
    let p2len = (H + 4) div 5
    var p2 = newSeq[uint8](p2len)
    copyMem(addr p2[0], unsafeAddr data[o], p2len); o += p2len
    net.t2 = unpackTernary(p2, H)
    net.contrib = newSeq[float32](H * 65)
    for k in 0 ..< H:
      for a in -32 .. 32:
        net.contrib[k * 65 + a + 32] = float32(net.t2[k]) * net.s2[k] *
          fastTanh(net.s1[k] * float32(a) + net.b1[k])
    net.wF = newSeq[float32](n1)
    for fi in 0 ..< Nin:
      for k in 0 ..< H:
        net.wF[fi * H + k] = float32(net.t1[fi * H + k]) * net.s1[k]
    net.w2F = newSeq[float32](H)
    for k in 0 ..< H: net.w2F[k] = float32(net.t2[k]) * net.s2[k]
    net.plus = newSeq[uint64](Nin * 8)
    net.minus = newSeq[uint64](Nin * 8)
    for fi in 0 ..< Nin:
      for k in 0 ..< H:
        let t = net.t1[fi * H + k]
        if t > 0: net.plus[fi * 8 + k div 64] =
                    net.plus[fi * 8 + k div 64] or (1'u64 shl (k mod 64))
        elif t < 0: net.minus[fi * 8 + k div 64] =
                    net.minus[fi * 8 + k div 64] or (1'u64 shl (k mod 64))
    result.add net
    off = o

proc parseFeats(): seq[seq[int]] =
  for line in PosEmb.splitLines:
    if line.len == 0: continue
    let board = line.split(' ')[0]
    var feats: seq[int] = @[]
    var rank = 7; var file = 0
    for ch in board:
      if ch == '/': dec rank; file = 0
      elif ch in '1' .. '8': file += ord(ch) - ord('0')
      else:
        let t = case ch.toLowerAscii
                of 'p': 1
                of 'n': 2
                of 'b': 3
                of 'r': 4
                of 'q': 5
                else: 6
        let sq = rank * 8 + file
        feats.add (if ch.isUpperAscii: 0 else: 384) + (t - 1) * 64 + sq
        inc file
    result.add feats

{.push checks: off, overflowChecks: off.}

# ---------- avaliacao cheia ----------
proc evalFloat(net: var Net, feats: openArray[int]): float32 {.inline.} =
  var acc: array[H, float32]
  for k in 0 ..< H: acc[k] = net.b1[k]
  for fi in feats:
    let base = fi * H
    for k in 0 ..< H: acc[k] += net.wF[base + k]
  var s = net.b2
  for k in 0 ..< H: s += net.w2F[k] * fastTanh(acc[k])
  s * YScale

proc evalInt8(net: var Net, feats: openArray[int]): float32 {.inline.} =
  var acc: array[H, int16]
  for k in 0 ..< H: acc[k] = 0
  for fi in feats:
    let base = fi * H
    for k in 0 ..< H: acc[k] += int16(net.t1[base + k])
  var s = net.b2
  for k in 0 ..< H: s += net.contrib[k * 65 + int(acc[k]) + 32]
  s * YScale

proc addPlaneRow(plane: seq[uint64], fi: int, sign: int16,
                 acc: var array[H, int16]) {.inline.} =
  let base = fi * 8
  for w in 0 ..< 8:
    var word = plane[base + w]
    while word != 0:
      let k = w * 64 + int(ctzll(word))
      acc[k] += sign
      word = word and (word - 1)

proc evalPlanes(net: var Net, feats: openArray[int]): float32 {.inline.} =
  var acc: array[H, int16]
  for k in 0 ..< H: acc[k] = 0
  for fi in feats:
    addPlaneRow(net.plus, fi, 1'i16, acc)
    addPlaneRow(net.minus, fi, -1'i16, acc)
  var s = net.b2
  for k in 0 ..< H: s += net.contrib[k * 65 + int(acc[k]) + 32]
  s * YScale

# ---------- incremental: pai -> filho (tira fiA, poe fiB) ----------
proc headContrib(net: var Net, acc: openArray[int16]): float32 {.inline.} =
  var s = net.b2
  for k in 0 ..< H: s += net.contrib[k * 65 + int(acc[k]) + 32]
  s * YScale

proc incrFloat(net: var Net, parent: openArray[float32],
               fiA, fiB: int): float32 {.inline.} =
  var acc: array[H, float32]
  copyMem(addr acc[0], unsafeAddr parent[0], H * 4)
  let bA = fiA * H; let bB = fiB * H
  for k in 0 ..< H: acc[k] += net.wF[bB + k] - net.wF[bA + k]
  var s = net.b2
  for k in 0 ..< H: s += net.w2F[k] * fastTanh(acc[k])
  s * YScale

proc incrInt8(net: var Net, parent: openArray[int16],
              fiA, fiB: int): float32 {.inline.} =
  var acc: array[H, int16]
  copyMem(addr acc[0], unsafeAddr parent[0], H * 2)
  let bA = fiA * H; let bB = fiB * H
  for k in 0 ..< H: acc[k] += int16(net.t1[bB + k]) - int16(net.t1[bA + k])
  headContrib(net, acc)

proc incrPlanes(net: var Net, parent: openArray[int16],
                fiA, fiB: int): float32 {.inline.} =
  var acc: array[H, int16]
  copyMem(addr acc[0], unsafeAddr parent[0], H * 2)
  addPlaneRow(net.plus, fiA, -1'i16, acc)
  addPlaneRow(net.minus, fiA, 1'i16, acc)
  addPlaneRow(net.plus, fiB, 1'i16, acc)
  addPlaneRow(net.minus, fiB, -1'i16, acc)
  headContrib(net, acc)

{.pop.}

var nets = loadNets()
let posicoes = parseFeats()

# estatisticas dos pesos
var nz1, nz2, tot1, tot2 = 0
for net in nets:
  for t in net.t1: inc tot1; (if t != 0: inc nz1)
  for t in net.t2: inc tot2; (if t != 0: inc nz2)
echo "redes=", nets.len, " posicoes=", posicoes.len
echo "pesos camada1 nao-zero: ", nz1, "/", tot1, " = ",
     formatFloat(100.0 * nz1.float / tot1.float, ffDecimal, 1), "%"
echo "pesos camada2 nao-zero: ", nz2, "/", tot2, " = ",
     formatFloat(100.0 * nz2.float / tot2.float, ffDecimal, 1), "%"
var pecas = 0
for f in posicoes: pecas += f.len
echo "pecas por posicao (media): ",
     formatFloat(pecas.float / posicoes.len.float, ffDecimal, 1)

# tamanhos de trabalho (bytes), 4 redes
let kb = proc (b: int): string = formatFloat(b.float / 1024.0, ffDecimal, 0)
let pesosFloat = 4 * (Nin * H * 4 + H * 4)
let pesosInt8 = 4 * (Nin * H + H)
let pesosPlanos = 4 * (Nin * H * 2 div 8 + H div 4)
let tabela = 4 * H * 65 * 4
let escalas = 4 * (H * 4 * 3 + 4)
echo "tamanho pesos KB: float=", kb(pesosFloat), " int8=", kb(pesosInt8),
     " planos=", kb(pesosPlanos)
echo "tabela contribuicao KB=", kb(tabela), " escalas+vies KB=", kb(escalas)
echo "total trabalho KB: float=", kb(pesosFloat + escalas),
     " int8=", kb(pesosInt8 + tabela + escalas),
     " planos=", kb(pesosPlanos + tabela + escalas)

# checksums (nota do conjunto = media das 4, em cp inteiro como o motor)
proc checksumCheia[F](evalFn: F): int64 =
  for feats in posicoes:
    var soma = 0.0'f32
    for i in 0 ..< nets.len: soma += evalFn(nets[i], feats)
    result += int64(int(soma / float32(nets.len)))

echo "checksum cheia float=", checksumCheia(evalFloat)
echo "checksum cheia int8=", checksumCheia(evalInt8)
echo "checksum cheia planos=", checksumCheia(evalPlanes)

# acumuladores pai por posicao e rede (para o incremental)
var paisI: seq[array[4, array[H, int16]]] = @[]
var paisF: seq[array[4, array[H, float32]]] = @[]
var pares: seq[(int, int)] = @[]  # (tira, poe): mesma peca, casa seguinte
for feats in posicoes:
  var ai: array[4, array[H, int16]]
  var af: array[4, array[H, float32]]
  for i in 0 ..< nets.len:
    for k in 0 ..< H: ai[i][k] = 0; af[i][k] = nets[i].b1[k]
    for fi in feats:
      let base = fi * H
      for k in 0 ..< H:
        ai[i][k] += int16(nets[i].t1[base + k])
        af[i][k] += nets[i].wF[base + k]
  paisI.add ai; paisF.add af
  let fiA = feats[0]
  pares.add (fiA, if fiA mod 64 < 63: fiA + 1 else: fiA - 1)

proc checksumIncrFloat(): int64 =
  for p in 0 ..< posicoes.len:
    var soma = 0.0'f32
    for i in 0 ..< nets.len:
      soma += incrFloat(nets[i], paisF[p][i], pares[p][0], pares[p][1])
    result += int64(int(soma / float32(nets.len)))
proc checksumIncrInt8(): int64 =
  for p in 0 ..< posicoes.len:
    var soma = 0.0'f32
    for i in 0 ..< nets.len:
      soma += incrInt8(nets[i], paisI[p][i], pares[p][0], pares[p][1])
    result += int64(int(soma / float32(nets.len)))
proc checksumIncrPlanes(): int64 =
  for p in 0 ..< posicoes.len:
    var soma = 0.0'f32
    for i in 0 ..< nets.len:
      soma += incrPlanes(nets[i], paisI[p][i], pares[p][0], pares[p][1])
    result += int64(int(soma / float32(nets.len)))

echo "checksum incremental float=", checksumIncrFloat()
echo "checksum incremental int8=", checksumIncrInt8()
echo "checksum incremental planos=", checksumIncrPlanes()

# ---------- medicao ----------
proc mede(nome: string, volta: proc (): int64) =
  ## volta() = uma passagem por todas as posicoes, devolve checksum.
  var taxas: seq[float] = @[]
  var chk: int64 = 0
  for trial in 0 ..< 3:
    var passagens = 0
    let t0 = epochTime()
    while true:
      chk += volta()
      inc passagens
      if epochTime() - t0 >= 1.5: break
    let dt = epochTime() - t0
    taxas.add passagens.float * posicoes.len.float / dt
  taxas.sort()
  echo nome, ": ", formatFloat(taxas[1], ffDecimal, 0),
       " aval/s (mediana de 3; min ", formatFloat(taxas[0], ffDecimal, 0),
       " max ", formatFloat(taxas[2], ffDecimal, 0), ") chk=", chk

mede("cheia float", proc (): int64 = checksumCheia(evalFloat))
mede("cheia int8", proc (): int64 = checksumCheia(evalInt8))
mede("cheia planos", proc (): int64 = checksumCheia(evalPlanes))
mede("incremental float", proc (): int64 = checksumIncrFloat())
mede("incremental int8", proc (): int64 = checksumIncrInt8())
mede("incremental planos", proc (): int64 = checksumIncrPlanes())
