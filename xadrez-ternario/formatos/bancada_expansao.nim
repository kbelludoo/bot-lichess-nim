## Expansao em vetor dos planos de bits na IA do xadrez ternario.
## Mesmo conjunto 4xG512 e mesmas 2.000 posicoes da bancada de formatos;
## modo incremental (copia do acumulador + 2 linhas + cabeca), que e o
## caminho quente do bot. Variantes:
##  - int8: formato atual do bot (referencia)
##  - planos bit a bit: expansao antiga, um bit ligado por vez
##  - planos PDEP: expansao em vetor via PDEP (BMI2) + AVX2, mesmo
##    truque que venceu na julgadora do TFT (311 mil/s no Daytona)
##  - planos AVX-512: mascara de 64 bits vira 64 bytes 0/1 numa
##    instrucao (vpmovm2b), so com -d:avx512
## Checksum tem que bater com o int8 (55898 no incremental).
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
  plus, minus: seq[uint64] # planos: Nin linhas x 8 palavras (64 B/linha)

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

# ---------- expansao em vetor (C via emit, como no bench do TFT) ----------
{.emit: """
#include <immintrin.h>
#include <stdint.h>
#include <string.h>

/* delta = (maisB-menosB) - (maisA-menosA) somado no acumulador int16.
   Cada plano e uma linha de 64 bytes (512 bits). PDEP expande 8 bits
   em 8 bytes 0/1 de uma vez; 16 unidades por vez viram epi16. */
static void delta_pdep(const unsigned char* maisA, const unsigned char* menosA,
                       const unsigned char* maisB, const unsigned char* menosB,
                       short* acc) {
  for (int by = 0; by < 64; by += 2) {
    uint64_t pb0 = _pdep_u64(maisB[by],   0x0101010101010101ULL);
    uint64_t pb1 = _pdep_u64(maisB[by+1], 0x0101010101010101ULL);
    uint64_t mb0 = _pdep_u64(menosB[by],   0x0101010101010101ULL);
    uint64_t mb1 = _pdep_u64(menosB[by+1], 0x0101010101010101ULL);
    uint64_t pa0 = _pdep_u64(maisA[by],   0x0101010101010101ULL);
    uint64_t pa1 = _pdep_u64(maisA[by+1], 0x0101010101010101ULL);
    uint64_t ma0 = _pdep_u64(menosA[by],   0x0101010101010101ULL);
    uint64_t ma1 = _pdep_u64(menosA[by+1], 0x0101010101010101ULL);
    __m128i d0 = _mm_sub_epi8(_mm_sub_epi8(_mm_cvtsi64_si128(pb0),
                                           _mm_cvtsi64_si128(mb0)),
                              _mm_sub_epi8(_mm_cvtsi64_si128(pa0),
                                           _mm_cvtsi64_si128(ma0)));
    __m128i d1 = _mm_sub_epi8(_mm_sub_epi8(_mm_cvtsi64_si128(pb1),
                                           _mm_cvtsi64_si128(mb1)),
                              _mm_sub_epi8(_mm_cvtsi64_si128(pa1),
                                           _mm_cvtsi64_si128(ma1)));
    __m128i d = _mm_unpacklo_epi64(d0, d1); /* 16 bytes delta */
    __m256i dw = _mm256_cvtepi8_epi16(d);
    short* a = acc + by * 8;
    _mm256_storeu_si256((__m256i*)a,
      _mm256_add_epi16(_mm256_loadu_si256((const __m256i*)a), dw));
  }
}
""".}
proc deltaPdep(maisA, menosA, maisB, menosB: ptr uint8, acc: ptr int16)
  {.importc: "delta_pdep", nodecl.}

{.emit: """
/* PDEP 32 unidades por vez: delta epi8 em ymm, dois cvt+add epi16. */
static void delta_pdep32(const unsigned char* maisA, const unsigned char* menosA,
                         const unsigned char* maisB, const unsigned char* menosB,
                         short* acc) {
  for (int by = 0; by < 64; by += 4) {
    uint64_t e[4];
    for (int j = 0; j < 4; j++) {
      uint64_t pb = _pdep_u64(maisB[by+j],  0x0101010101010101ULL);
      uint64_t mb = _pdep_u64(menosB[by+j], 0x0101010101010101ULL);
      uint64_t pa = _pdep_u64(maisA[by+j],  0x0101010101010101ULL);
      uint64_t ma = _pdep_u64(menosA[by+j], 0x0101010101010101ULL);
      __m128i d = _mm_sub_epi8(_mm_sub_epi8(_mm_cvtsi64_si128(pb),
                                            _mm_cvtsi64_si128(mb)),
                               _mm_sub_epi8(_mm_cvtsi64_si128(pa),
                                            _mm_cvtsi64_si128(ma)));
      e[j] = (uint64_t)_mm_cvtsi128_si64(d);
    }
    __m256i d = _mm256_set_epi64x((long long)e[3], (long long)e[2],
                                  (long long)e[1], (long long)e[0]);
    short* a = acc + by * 8;
    __m256i dlo = _mm256_cvtepi8_epi16(_mm256_castsi256_si128(d));
    __m256i dhi = _mm256_cvtepi8_epi16(_mm256_extracti128_si256(d, 1));
    _mm256_storeu_si256((__m256i*)a,
      _mm256_add_epi16(_mm256_loadu_si256((const __m256i*)a), dlo));
    _mm256_storeu_si256((__m256i*)(a + 16),
      _mm256_add_epi16(_mm256_loadu_si256((const __m256i*)(a + 16)), dhi));
  }
}
""".}
proc deltaPdep32(maisA, menosA, maisB, menosB: ptr uint8, acc: ptr int16)
  {.importc: "delta_pdep32", nodecl.}

when defined(avx512):
  {.emit: """
/* AVX-512BW: a palavra de 64 bits do plano ja e a mascara; vpmovm2b
   expande 64 bits em 64 bytes 0/1 numa instrucao. */
static void delta_avx512(const unsigned char* maisA, const unsigned char* menosA,
                         const unsigned char* maisB, const unsigned char* menosB,
                         short* acc) {
  const __m512i ones = _mm512_set1_epi8(1);
  for (int w = 0; w < 8; w++) {
    __mmask64 pb, mb, pa, ma;
    memcpy(&pb, maisB + w*8, 8);  memcpy(&mb, menosB + w*8, 8);
    memcpy(&pa, maisA + w*8, 8);  memcpy(&ma, menosA + w*8, 8);
    __m512i d = _mm512_sub_epi8(
      _mm512_sub_epi8(_mm512_maskz_mov_epi8(pb, ones),
                      _mm512_maskz_mov_epi8(mb, ones)),
      _mm512_sub_epi8(_mm512_maskz_mov_epi8(pa, ones),
                      _mm512_maskz_mov_epi8(ma, ones)));
    short* a = acc + w * 64;
    __m512i dlo = _mm512_cvtepi8_epi16(_mm512_castsi512_si256(d));
    __m512i dhi = _mm512_cvtepi8_epi16(_mm512_extracti64x4_epi64(d, 1));
    _mm512_storeu_si512(a,      _mm512_add_epi16(
      _mm512_loadu_si512(a), dlo));
    _mm512_storeu_si512(a + 32, _mm512_add_epi16(
      _mm512_loadu_si512(a + 32), dhi));
  }
}
""".}
  proc deltaAvx512(maisA, menosA, maisB, menosB: ptr uint8, acc: ptr int16)
    {.importc: "delta_avx512", nodecl.}

{.push checks: off, overflowChecks: off.}

proc headContrib(net: var Net, acc: openArray[int16]): float32 {.inline.} =
  var s = net.b2
  for k in 0 ..< H: s += net.contrib[k * 65 + int(acc[k]) + 32]
  s * YScale

proc incrInt8(net: var Net, parent: openArray[int16],
              fiA, fiB: int): float32 {.inline.} =
  var acc: array[H, int16]
  copyMem(addr acc[0], unsafeAddr parent[0], H * 2)
  let bA = fiA * H; let bB = fiB * H
  for k in 0 ..< H: acc[k] += int16(net.t1[bB + k]) - int16(net.t1[bA + k])
  headContrib(net, acc)

proc addPlaneRow(plane: seq[uint64], fi: int, sign: int16,
                 acc: var array[H, int16]) {.inline.} =
  let base = fi * 8
  for w in 0 ..< 8:
    var word = plane[base + w]
    while word != 0:
      let k = w * 64 + int(ctzll(word))
      acc[k] += sign
      word = word and (word - 1)

proc incrPlanes(net: var Net, parent: openArray[int16],
                fiA, fiB: int): float32 {.inline.} =
  var acc: array[H, int16]
  copyMem(addr acc[0], unsafeAddr parent[0], H * 2)
  addPlaneRow(net.plus, fiA, -1'i16, acc)
  addPlaneRow(net.minus, fiA, 1'i16, acc)
  addPlaneRow(net.plus, fiB, 1'i16, acc)
  addPlaneRow(net.minus, fiB, -1'i16, acc)
  headContrib(net, acc)

proc incrPdep(net: var Net, parent: openArray[int16],
              fiA, fiB: int): float32 {.inline.} =
  var acc: array[H, int16]
  copyMem(addr acc[0], unsafeAddr parent[0], H * 2)
  let p = cast[ptr UncheckedArray[uint8]](addr net.plus[0])
  let m = cast[ptr UncheckedArray[uint8]](addr net.minus[0])
  deltaPdep(addr p[fiA * 64], addr m[fiA * 64],
            addr p[fiB * 64], addr m[fiB * 64], addr acc[0])
  headContrib(net, acc)

proc incrPdep32(net: var Net, parent: openArray[int16],
                fiA, fiB: int): float32 {.inline.} =
  var acc: array[H, int16]
  copyMem(addr acc[0], unsafeAddr parent[0], H * 2)
  let p = cast[ptr UncheckedArray[uint8]](addr net.plus[0])
  let m = cast[ptr UncheckedArray[uint8]](addr net.minus[0])
  deltaPdep32(addr p[fiA * 64], addr m[fiA * 64],
              addr p[fiB * 64], addr m[fiB * 64], addr acc[0])
  headContrib(net, acc)

when defined(avx512):
  proc incrAvx512(net: var Net, parent: openArray[int16],
                  fiA, fiB: int): float32 {.inline.} =
    var acc: array[H, int16]
    copyMem(addr acc[0], unsafeAddr parent[0], H * 2)
    let p = cast[ptr UncheckedArray[uint8]](addr net.plus[0])
    let m = cast[ptr UncheckedArray[uint8]](addr net.minus[0])
    deltaAvx512(addr p[fiA * 64], addr m[fiA * 64],
                addr p[fiB * 64], addr m[fiB * 64], addr acc[0])
    headContrib(net, acc)

{.pop.}

var nets = loadNets()
let posicoes = parseFeats()

# maquina
try:
  for line in readFile("/proc/cpuinfo").splitLines:
    if line.startsWith("model name"):
      echo "cpu: ", line.split(':')[1].strip; break
  for line in readFile("/proc/cpuinfo").splitLines:
    if line.startsWith("flags"):
      var tem: seq[string] = @[]
      for f in ["avx2", "bmi2", "avx512f", "avx512bw"]:
        if (" " & f & " ") in (" " & line & " "): tem.add f
      echo "flags: ", tem.join(" "); break
except: discard
echo "redes=", nets.len, " posicoes=", posicoes.len

var nz1, tot1 = 0
for net in nets:
  for t in net.t1: inc tot1; (if t != 0: inc nz1)
echo "pesos camada1 nao-zero: ",
     formatFloat(100.0 * nz1.float / tot1.float, ffDecimal, 1), "%"

let kb = proc (b: int): string = formatFloat(b.float / 1024.0, ffDecimal, 0)
let pesosInt8 = 4 * (Nin * H + H)
let pesosPlanos = 4 * (Nin * H * 2 div 8 + H div 4)
let tabela = 4 * H * 65 * 4
let escalas = 4 * (H * 4 * 3 + 4)
echo "total trabalho KB: int8=", kb(pesosInt8 + tabela + escalas),
     " planos(expansao em vetor, sem tabela extra)=",
     kb(pesosPlanos + tabela + escalas)

# acumuladores pai e pares (tira, poe), iguais a bancada anterior
var paisI: seq[array[4, array[H, int16]]] = @[]
var pares: seq[(int, int)] = @[]
for feats in posicoes:
  var ai: array[4, array[H, int16]]
  for i in 0 ..< nets.len:
    for k in 0 ..< H: ai[i][k] = 0
    for fi in feats:
      let base = fi * H
      for k in 0 ..< H: ai[i][k] += int16(nets[i].t1[base + k])
  paisI.add ai
  let fiA = feats[0]
  pares.add (fiA, if fiA mod 64 < 63: fiA + 1 else: fiA - 1)

template checksumIncr(fn: untyped): int64 =
  var total: int64 = 0
  for p in 0 ..< posicoes.len:
    var soma = 0.0'f32
    for i in 0 ..< nets.len:
      soma += fn(nets[i], paisI[p][i], pares[p][0], pares[p][1])
    total += int64(int(soma / float32(nets.len)))
  total

echo "checksum incremental int8=", checksumIncr(incrInt8)
echo "checksum incremental planos bit a bit=", checksumIncr(incrPlanes)
echo "checksum incremental planos PDEP=", checksumIncr(incrPdep)
echo "checksum incremental planos PDEP32=", checksumIncr(incrPdep32)
when defined(avx512):
  echo "checksum incremental planos AVX-512=", checksumIncr(incrAvx512)

proc mede(nome: string, volta: proc (): int64) =
  var taxas: seq[float] = @[]
  var chk: int64 = 0
  for trial in 0 ..< 3:
    var passagens = 0
    let t0 = epochTime()
    while true:
      chk += volta()
      inc passagens
      if epochTime() - t0 >= 1.5: break
    taxas.add passagens.float * posicoes.len.float / (epochTime() - t0)
  taxas.sort()
  echo nome, ": ", formatFloat(taxas[1], ffDecimal, 0),
       " aval/s (mediana de 3; min ", formatFloat(taxas[0], ffDecimal, 0),
       " max ", formatFloat(taxas[2], ffDecimal, 0), ") chk=", chk

mede("incremental int8", proc (): int64 = checksumIncr(incrInt8))
mede("incremental planos bit a bit", proc (): int64 = checksumIncr(incrPlanes))
mede("incremental planos PDEP", proc (): int64 = checksumIncr(incrPdep))
mede("incremental planos PDEP32", proc (): int64 = checksumIncr(incrPdep32))
when defined(avx512):
  mede("incremental planos AVX-512", proc (): int64 = checksumIncr(incrAvx512))
  mede("incremental int8 (build avx512)", proc (): int64 = checksumIncr(incrInt8))
