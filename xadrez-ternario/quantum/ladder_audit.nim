# Reproduce all three submitted circuits and rescore immutable raw samples.
import std/[json, strutils, tables, bitops]
import quantum_isa
proc parseCircuit(man:JsonNode; path:string):Isa =
  var lookup=initTable[int,int]()
  for i in 0..<man["physical_qubits"].len:
    let q=man["physical_qubits"][i].getInt()
    lookup[q]=i
    result.nodes.add(q)
  let n=man["qubits"].getInt()
  result.measurement=newSeq[int](n)
  var measured=newSeq[bool](n)
  for raw in readFile(path).splitLines():
    let line=raw.strip()
    if line.len==0 or line.startsWith("OPENQASM ") or line.startsWith("include ") or line.startsWith("bit["):continue
    var qs:seq[int]
    var j=0
    while j<line.len:
      if line[j]=='$':
        inc j
        let a=j
        while j<line.len and line[j] in Digits:inc j
        qs.add(lookup[parseInt(line[a..<j])])
      else:inc j
    if line.startsWith("c["):
      let idx=parseInt(line[2..<line.find(']')])
      doAssert idx in 0..<n and qs.len==1 and not measured[idx]
      measured[idx]=true
      result.measurement[idx]=qs[0]
    elif line.startsWith("rz("):
      result.ops.add(Op(kind:'R',a:qs[0],b: -1,theta:parseFloat(line[3..<line.find(')')])))
    elif line.startsWith("sx "):result.ops.add(Op(kind:'S',a:qs[0],b: -1))
    elif line.startsWith("x "):result.ops.add(Op(kind:'X',a:qs[0],b: -1))
    elif line.startsWith("cz "):result.ops.add(Op(kind:'Z',a:qs[0],b:qs[1]));inc result.cz
    else:raise newException(ValueError,"unexpected QASM operation")
  for i in 0..<n:
    doAssert measured[i] and result.measurement[i]==man["measurement_mapping"][i].getInt()
  doAssert result.ops.len==man["isa_gates"].getInt() and result.cz==man["cz"].getInt()
let job=parseFile("ladder_job.json")
let raw=parseFile("ladder_raw_samples.json")
let report=parseFile("ladder_results.json")
doAssert raw.len==3 and report.len==3
for i in 0..<3:
  let man=job["circuits"][i]
  let n=man["qubits"].getInt()
  let isa=parseCircuit(man,"ladder_" & $n & ".qasm")
  var expected:seq[int]
  for x in man["expected"]:expected.add(x.getInt())
  let err=verifyIsa(isa,expected)
  let samples=raw[i]["samples"]
  var correct,bits:int
  for s in samples:
    let v=parseHexInt(s.getStr())
    doAssert v>=0 and v<(1 shl n)
    let e=expected[v and (expected.len-1)]
    if v==e:inc correct
    bits+=n-countSetBits(v xor e)
  doAssert samples.len==report[i]["shots"].getInt() and correct==report[i]["correct"].getInt()
  doAssert abs(bits.float/(n*samples.len).float-report[i]["conditional_word_bit_agreement"].getFloat())<1e-12
  let indexBits=man["index_bits"].getInt()
  doAssert abs((bits-indexBits*samples.len).float/((n-indexBits)*samples.len).float-report[i]["output_bit_accuracy"].getFloat())<1e-12
  echo "AUDIT ",n," qubits: ",correct,"/",samples.len,"; ideal amplitude probability error ",err
