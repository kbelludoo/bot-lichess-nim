import std/[json, os, strutils, tables, times]
import ibm_native, anf_native
const recordPath="nim_ibm_job.json"
proc selectPilot():JsonNode =
  let positions=parseFile("positions.json")
  for pos in positions:
    if pos["name"].getStr()!="ep":continue
    let moves=pos["moves"]
    for k in 0..<4:
      for j in 0..<512:
        var zero,one:seq[int]
        for m in 0..<moves.len:
          let d=moves[m]["delta"][k][j].getInt()
          if d==0:zero.add(m)
          if d==1:one.add(m)
        if zero.len>=2 and one.len>=2:
          let ids=[zero[0],one[0],one[1],zero[1]]
          var names:seq[string]
          var values:seq[int]
          for i in ids:
            names.add(moves[i]["uci"].getStr())
            values.add(moves[i]["delta"][k][j].getInt())
          let c=coefficients(values,0)
          doAssert c == @[0,1,1,0]
          verify(logicalGates(c,1),values,0)
          return %*{"fen":pos["fen"],"network":k,"neuron":j,"moves":names,"values":values,"expected":[0,5,6,3]}
  raise newException(ValueError,"no suitable measured pilot")
proc hadamard(q:int):string =
  "rz(pi/2) $" & $q & ";\nsx $" & $q & ";\nrz(pi/2) $" & $q & ";\n"
proc buildCircuit(config:JsonNode; pilot:var JsonNode):string =
  let basis=config["basis_gates"]
  for gate in ["rz","sx","cz"]:
    doAssert %gate in basis
  var graph=initTable[int,seq[int]]()
  for e in config["coupling_map"]:
    let a=e[0].getInt()
    let b=e[1].getInt()
    if b notin graph.mgetOrPut(a,@[]):graph[a].add(b)
    if a notin graph.mgetOrPut(b,@[]):graph[b].add(a)
  var a,b,c= -1
  for i in 0..<config["n_qubits"].getInt():
    if graph.hasKey(i) and graph[i].len>=2:
      b=i
      a=graph[i][0]
      c=graph[i][1]
      break
  doAssert a>=0 and b>=0 and c>=0
  pilot["physical_qubits"]= %*[a,c,b]
  result="OPENQASM 3.0;\ninclude \"stdgates.inc\";\nbit[3] c;\n"
  result.add(hadamard(a) & hadamard(c) & hadamard(b))
  result.add("cz $" & $a & ", $" & $b & ";\n")
  result.add("cz $" & $b & ", $" & $c & ";\n")
  result.add(hadamard(b))
  for i,q in [a,c,b]:
    result.add("c[" & $i & "] = measure $" & $q & ";\n")
proc main() =
  if paramCount()!=2:quit("Usage: ibm_pilot.exe <key.json> preview|submit|resume",1)
  let mode=paramStr(2)
  if mode notin ["preview","submit","resume"]:quit("invalid mode",1)
  if mode in ["submit","preview"] and fileExists(recordPath):quit("Existing job record. Use resume; no duplicate submit.",1)
  let lockPath=recordPath & ".lock"
  reserveRun(lockPath)
  defer: removeFile(lockPath)
  if mode!="resume" and fileExists(recordPath):raise newException(IOError,"Existing job record; no new run.")
  if mode=="resume" and fileExists("nim_ibm_results.json"):raise newException(IOError,"Existing evidence is immutable; use offline audit or a scratch copy.")
  let ibm=login(paramStr(1))
  let instance=ibm.api("/instance")
  if instance["plan_id"].getStr()!=openPlan:quit("Open Plan check failed",1)
  if mode=="resume":
    let record=parseFile(recordPath)
    let job=record["id"].getStr()
    if job.len==0:quit("Submission outcome unknown; check IBM dashboard before retry.",1)
    let detail=ibm.api("/jobs/" & job)
    echo "JOB ",job," STATUS ",detail["state"]
    try:
      let metrics=ibm.api("/jobs/" & job & "/metrics")
      writeFile("nim_ibm_usage.json",$metrics["usage"])
      echo "METRICS USAGE ",metrics["usage"]
    except CatchableError:echo "Metrics not available."
    # Keep full account-associated job detail in memory only.
    try:
      let res=ibm.api("/jobs/" & job & "/results")
      let rawSamples=res["results"][0]["data"]["c"]["samples"]
      writeFile("nim_ibm_results.json",$(%*{"results":[{"data":{"c":{"samples":rawSamples}}}]}))
      var correct,total:int
      for s in res["results"][0]["data"]["c"]["samples"]:
        let sample=s.getStr()
        let v=parseHexInt(sample)
        inc total
        for expected in record["pilot"]["expected"]:
          if expected.getInt()==v:inc correct;break
      if total>0:echo "CORRECT ",correct,"/",total
    except CatchableError:echo "Results not available yet."
    return
  let list=ibm.api("/backends")
  var backend=""
  var queue=int.high
  for d in list["devices"]:
    if d["status"]["name"].getStr()!="online" or d["clops"]["type"].getStr()!="hardware":continue
    if d["queue_length"].getInt(int.high)<queue:
      queue=d["queue_length"].getInt()
      backend=d["name"].getStr()
  if backend.len==0:quit("No online hardware backend",1)
  let config=ibm.api("/backends/" & backend & "/configuration")
  echo "DEVICE ",backend," BASIS ",config["basis_gates"]," QUBITS ",config["n_qubits"]
  var pilot=selectPilot()
  let qasm=buildCircuit(config,pilot)
  echo "PILOT ",pilot
  writeFile("nim_ibm_pilot.qasm",qasm)
  writeFile("nim_ibm_pilot_manifest.json",$pilot)
  if mode=="preview":return
  let payload = %*{"program_id":"sampler","backend":backend,"params":{"pubs":[[qasm,[],256]],"version":2},"max_execution_time":120}
  var record = %*{"id":"","status":"submission_pending","backend":backend,"plan":"open","shots":256,"pilot":pilot,"created": ($now())}
  writeFile(recordPath,$record)
  let response=ibm.api("/jobs","POST",$payload)
  let job=response["id"].getStr()
  if job.len==0:quit("No job id returned; inspect dashboard.",1)
  record["id"]= %job
  record["status"]= %"submitted"
  writeFile(recordPath,$record)
  echo "PHYSICAL JOB SUBMITTED ",job
when isMainModule:
  try:main()
  except CatchableError as e:
    # API errors contain only the status and host, never credentials.
    if e of IOError:echo e.msg
    else:echo "Pilot failed: ",e.name
    quit(1)
