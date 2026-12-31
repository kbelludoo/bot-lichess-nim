# Scale real trained deltas in a single joint circuit at each rung.
import std/[json, os, strutils, bitops, times, monotimes, math]
import ibm_native, anf_native, quantum_isa
const recordPath="ladder_job.json"
const shots=512
proc selectNeuron(moves:JsonNode; ids:seq[int]; net:int):int =
  # Deterministic, nonconstant signed output; no hardware result used to select.
  var fallback = -1
  for j in 0..<512:
    var lo=10
    var hi= -10
    for i in ids:
      let d=moves[i]["delta"][net][j].getInt()
      lo=min(lo,d);hi=max(hi,d)
    if lo >= -4 and hi<=3 and lo<hi:
      if fallback<0:fallback=j
      if lo<0 and hi>0:return j
  doAssert fallback>=0
  fallback
proc fixture(n:int):tuple[manifest:JsonNode,logical:seq[Op],expected:seq[int]] =
  let positions=parseFile("positions.json")
  var pos:JsonNode
  for p in positions:
    if p["name"].getStr()=="ep":pos=p
  doAssert not pos.isNil
  let moves=pos["moves"]
  doAssert moves.len==7
  var ids:seq[int]
  let bits=if n==6:2 else:3
  let width=if n==6:4 else:3
  let networks=if n==6:1 elif n==9:2 else:4
  if n==6:
    # First three lexicographic legal moves plus the actual en passant.
    for i in 0..<3:ids.add(i)
    for i in 0..<moves.len:
      if moves[i]["ep"].getBool():
        if i notin ids:ids.add(i)
    if ids.len==3:ids.add(3)
    doAssert ids.len==4
  else:
    for i in 0..<moves.len:ids.add(i)
  var neurons:seq[int]
  # Fix the neuron choice across all rungs using all seven legal moves.
  var allIds:seq[int]
  for i in 0..<moves.len:allIds.add(i)
  for k in 0..<networks:neurons.add(selectNeuron(moves,allIds,k))
  let size=1 shl bits
  var values=newSeq[int](size)
  var names:seq[string]
  var deltas:seq[seq[int]]
  for x in 0..<size:
    var ds:seq[int]
    if x<ids.len:
      let m=moves[ids[x]]
      names.add(m["uci"].getStr())
      for k in 0..<networks:
        let d=m["delta"][k][neurons[k]].getInt()
        doAssert d >= -(1 shl (width-1)) and d<(1 shl (width-1))
        values[x]=values[x] or ((d and ((1 shl width)-1)) shl (width*k))
        ds.add(d)
      if n==16:values[x]=values[x] or (1 shl (networks*width))
    else:
      names.add("INVALID")
      for k in 0..<networks:ds.add(0)
    deltas.add(ds)
    result.expected.add(x or (values[x] shl bits))
  doAssert bits+networks*width+(if n==16:1 else:0)==n
  # Exact weighted ANF optimization across polarities. Gate estimates are
  # pre-routing; every candidate is independently checked by truth simulation.
  var bestCost=int.high
  var polarity=0
  var chosen:seq[Gate]
  for p in 0..<size:
    let coeff=coefficients(values,p)
    let g=logicalGates(coeff,n-bits)
    verify(g,values,p)
    var cost=2*countSetBits(p)
    for gate in g:
      let k=countSetBits(gate.mask)
      cost+=(if k<2:1 else:(1 shl (k+1))*(k+1))
    if cost<bestCost:bestCost=cost;polarity=p;chosen=g
  for i in 0..<bits:result.logical.add(Op(kind:'H',a:i,b: -1))
  for i in 0..<bits:
    if (polarity and (1 shl i))!=0:result.logical.add(Op(kind:'X',a:i,b: -1))
  jointAnf(result.logical,bits,n,chosen)
  for i in 0..<bits:
    if (polarity and (1 shl i))!=0:result.logical.add(Op(kind:'X',a:i,b: -1))
  result.manifest= %*{"qubits":n,"index_bits":bits,"signed_bits_per_neuron":width,"networks":networks,"neurons":neurons,"fen":pos["fen"],"moves":names,"deltas":deltas,"expected":result.expected,"polarity":polarity,"anf_gates":chosen.len}
proc retrieve(ibm:IBM) =
  var record=parseFile(recordPath)
  let job=record["id"].getStr()
  if job.len==0:quit("Unknown submission outcome; inspect IBM dashboard.",1)
  let jobDetail=ibm.api("/jobs/" & job)
  let state=jobDetail["state"]["status"].getStr()
  echo "JOB ",job," STATUS ",state
  record["status"]= %state
  writeFile(recordPath,$record)
  if state!="Completed":return
  let metrics=ibm.api("/jobs/" & job & "/metrics")
  # Publish only usage, never full account/job detail.
  writeFile("ladder_usage.json",$metrics["usage"])
  echo "USAGE ",metrics["usage"]
  let res=ibm.api("/jobs/" & job & "/results")
  let pubs=res["results"]
  doAssert pubs.len==record["circuits"].len
  var report=newJArray()
  var raw=newJArray()
  for i in 0..<pubs.len:
    let man=record["circuits"][i]
    let n=man["qubits"].getInt()
    let samples=pubs[i]["data"]["c"]["samples"]
    var expected:seq[int]
    for x in man["expected"]:expected.add(x.getInt())
    var good=0
    var bitGood=0
    var bins=newSeq[int](expected.len)
    var binGood=newSeq[int](expected.len)
    for s in samples:
      let x=parseHexInt(s.getStr())
      let idx=x and (expected.len-1)
      inc bins[idx]
      if x==expected[idx]:inc good;inc binGood[idx]
      bitGood+=n-countSetBits(x xor expected[idx])
    doAssert samples.len==shots
    let accuracy=good.float/samples.len.float
    let indexBits=man["index_bits"].getInt()
    let outputBitAccuracy=(bitGood-indexBits*samples.len).float/((n-indexBits)*samples.len).float
    let z=1.959963984540054
    let den=1+z*z/samples.len.float
    let mid=(accuracy+z*z/(2*samples.len.float))/den
    let half=z*sqrt(accuracy*(1-accuracy)/samples.len.float+z*z/(4*samples.len.float*samples.len.float))/den
    let row= %*{"qubits":n,"shots":samples.len,"correct":good,"accuracy":accuracy,"ci95":[mid-half,mid+half],"conditional_word_bit_agreement":bitGood.float/(n*samples.len).float,"output_bit_accuracy":outputBitAccuracy,"index_bits":indexBits,"per_index_shots":bins,"per_index_correct":binGood,"isa_gates":man["isa_gates"],"cz":man["cz"],"depth_including_measurement":man["depth"],"swaps":man["swaps"]}
    echo row
    report.add(row)
    raw.add(%*{"qubits":n,"samples":samples})
  writeFile("ladder_results.json",$report)
  writeFile("ladder_raw_samples.json",$raw)
proc main() =
  if paramCount()!=2:quit("Usage: ladder_native.exe <key.json> preview|submit|resume",1)
  let mode=paramStr(2)
  if mode notin ["preview","submit","resume"]:quit("Invalid mode",1)
  if mode=="submit" and fileExists(recordPath):quit("Existing ladder record. Use resume.",1)
  if mode=="preview" and fileExists(recordPath):quit("Keep submitted circuits immutable; use resume.",1)
  let lockPath=recordPath & ".lock"
  reserveRun(lockPath)
  defer: removeFile(lockPath)
  if mode!="resume" and fileExists(recordPath):raise newException(IOError,"Existing job record; no new run.")
  if mode=="resume" and fileExists("ladder_results.json"):raise newException(IOError,"Existing evidence is immutable; use offline audit or a scratch copy.")
  let ibm=login(paramStr(1))
  if ibm.api("/instance")["plan_id"].getStr()!=openPlan:quit("Open Plan check failed",1)
  if mode=="resume":retrieve(ibm);return
  let devices=ibm.api("/backends")["devices"]
  var found=false
  for d in devices:
    if d["name"].getStr()=="ibm_kingston" and d["status"]["name"].getStr()=="online" and d["clops"]["type"].getStr()=="hardware":found=true
  if not found:quit("Kingston unavailable; no submission to a different device.",1)
  let config=ibm.api("/backends/ibm_kingston/configuration")
  var manifests=newJArray()
  var pubs=newJArray()
  for n in [6,9,16]:
    let start=getMonoTime()
    var (man,logical,expected)=fixture(n)
    let isa=compileIsa(config,logical,n)
    let error=verifyIsa(isa,expected)
    man["physical_qubits"]= %isa.nodes
    man["measurement_mapping"]= %isa.measurement
    man["isa_gates"]= %isa.ops.len
    man["cz"]= %isa.cz
    man["depth"]= %isa.depth
    man["swaps"]= %isa.swaps
    man["ideal_max_error"]= %error
    man["compile_verify_ms"]= %(inNanoseconds(getMonoTime()-start).float/1e6)
    echo man
    writeFile("ladder_" & $n & ".qasm",isa.qasm)
    manifests.add(man)
    pubs.add(%*[isa.qasm,[],shots])
  writeFile("ladder_manifest.json",$manifests)
  if mode=="preview":return
  let payload= %*{"program_id":"sampler","backend":"ibm_kingston","params":{"pubs":pubs,"version":2},"max_execution_time":120}
  var record= %*{"id":"","status":"submission_pending","backend":"ibm_kingston","plan":"open","shots_per_circuit":shots,"circuits":manifests,"created":($now())}
  writeFile(recordPath,$record)
  let response=ibm.api("/jobs","POST",$payload)
  let job=response["id"].getStr()
  doAssert job.len>0
  record["id"]= %job
  record["status"]= %"submitted"
  writeFile(recordPath,$record)
  echo "PHYSICAL LADDER SUBMITTED ",job
when isMainModule:
  try:main()
  except CatchableError as e:
    if e of IOError:echo e.msg
    else:echo "Ladder failed: ",e.name
    quit(1)
