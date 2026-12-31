# Independent complex statevector verification of the exact submitted QASM.
import std/[complex, math, json, strutils, tables]
let manifest=parseFile("nim_ibm_job.json")["pilot"]
var logical=initTable[int,int]()
for i in 0..<manifest["physical_qubits"].len:logical[manifest["physical_qubits"][i].getInt()]=i
proc qs(line:string):seq[int] =
  var i=0
  while i<line.len:
    if line[i]=='$':
      inc i
      let a=i
      while i<line.len and line[i] in Digits:inc i
      result.add(logical[parseInt(line[a..<i])])
    else:inc i
var state:array[8,Complex64]
state[0]=complex64(1,0)
var gates=0
var measured:array[3,bool]
for raw in readFile("nim_ibm_pilot.qasm").splitLines():
  let line=raw.strip()
  if line.len==0 or line.startsWith("OPENQASM ") or line.startsWith("include ") or line=="bit[3] c;":continue
  let q=qs(line)
  if line.startsWith("rz(pi/2)"):
    doAssert q.len==1
    for i in 0..7:
      let angle=if (i and (1 shl q[0]))==0: -PI/4 else:PI/4
      state[i]*=complex64(cos(angle),sin(angle))
  elif line.startsWith("sx "):
    doAssert q.len==1
    let mask=1 shl q[0]
    for i in 0..7:
      if (i and mask)==0:
        let a=state[i]
        let b=state[i or mask]
        state[i]=complex64(0.5,0.5)*a+complex64(0.5,-0.5)*b
        state[i or mask]=complex64(0.5,-0.5)*a+complex64(0.5,0.5)*b
  elif line.startsWith("cz "):
    doAssert q.len==2
    let mask=(1 shl q[0]) or (1 shl q[1])
    for i in 0..7:
      if (i and mask)==mask:state[i]= -state[i]
  elif line.startsWith("c["):
    doAssert q.len==1
    let cl=parseInt(line[2..<line.find(']')])
    doAssert cl==q[0] and not measured[cl]
    measured[cl]=true
    continue
  else:raise newException(ValueError,"unexpected instruction")
  inc gates
doAssert measured==[true,true,true]
var expected:array[8,bool]
for x in manifest["expected"]:expected[x.getInt()]=true
var probabilities:array[8,float]
for i in 0..7:
  let p=state[i].re^2+state[i].im^2
  probabilities[i]=p
  doAssert abs(p-(if expected[i]:0.25 else:0.0))<1e-12
let resultData=parseFile("nim_ibm_results.json")
var histogram:array[8,int]
var good,total:int
for s in resultData["results"][0]["data"]["c"]["samples"]:
  let x=parseHexInt(s.getStr())
  doAssert x in 0..7
  inc histogram[x]
  inc total
  if expected[x]:inc good
let row= %*{"gates_excluding_measurements":gates,"ideal_probabilities":probabilities,"histogram_by_integer":histogram,"correct":good,"shots":total,"accuracy":good.float/total.float}
writeFile("nim_ibm_audit.json",$row)
echo row
