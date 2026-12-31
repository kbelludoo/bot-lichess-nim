# Test harness only, using a Windows-compatible extraction of the original core.
include core_windows
import std/[json, monotimes]
type
  TNode = object
    st: State
    m: Move
    children: seq[TNode]
var s: Searcher
s.nets = loadNets("pesos_4xG512.bin")
let root = parseFen(StartFen)
proc resetAcc(s: var Searcher, st: State) =
  for k in 0..<s.nets.len: computeAcc(s.nets[k],st,s.accStack[0][k])
  s.accDirty[0]=false
proc build(st: State, m: Move, depth:int): TNode =
  result.st=st;result.m=m
  if depth==0: return
  var moves=legalMoves(st)
  moves.sort(proc(a,b:Move):int = cmp(moveToUci(a),moveToUci(b)))
  for i in 0..<min(4,moves.len):
    let mv=moves[i]
    result.children.add(build(makeMove(st,mv),mv,depth-1))
proc solve(s:var Searcher,n:TNode,ply,alphaIn,beta:int,prune:bool,
           visits,leaves:var int): int =
  inc visits
  if n.children.len==0:
    inc leaves
    return evalStm(s,n.st,ply)
  var a=alphaIn
  result = -MateScore-1
  for ch in n.children:
    markDelta(s,ply+1,n.st,ch.m)
    let v= -solve(s,ch,ply+1,-beta,-a,prune,visits,leaves)
    result=max(result,v)
    if prune:
      a=max(a,v)
      if a>=beta: break
proc collect(s:var Searcher,n:TNode,ply:int):JsonNode =
  if n.children.len==0:
    let score=evalStm(s,n.st,ply)
    return %(if n.st.white: score else: -score)
  result=newJArray()
  for ch in n.children:
    markDelta(s,ply+1,n.st,ch.m)
    result.add(collect(s,ch,ply+1))
var report=newJObject()
var trees=newJArray()
for depth in [2,3]:
  let tree=build(root,Move(fromSq: -1,toSq: -1),depth)
  resetAcc(s,root)
  let tload=getMonoTime()
  let scores=collect(s,tree,0)
  let loadms=inNanoseconds(getMonoTime()-tload).float/1e6
  var row=newJObject()
  row["depth"] = %depth
  row["scores"] = scores
  row["leaf_table_ms"] = %loadms
  row["root_moves"] = %(tree.children.mapIt(moveToUci(it.m)))
  var refs:array[2,int]
  for mode in 0..1:
    var visit,leaf,score:int
    let t=getMonoTime()
    for rep in 0..<100:
      resetAcc(s,root)
      visit=0;leaf=0
      score=solve(s,tree,0,-MateScore-1,MateScore+1,mode==1,visit,leaf)
    let ms=inNanoseconds(getMonoTime()-t).float/1e6/100
    refs[mode]=score
    row[if mode==0: "minimax" else: "alpha_beta"] = %*{"score":score,"nodes":visit,"leaves":leaf,"ms":ms}
  doAssert refs[0]==refs[1]
  trees.add row
  echo row
report["trees"]=trees
# Production engine's full search (all legal moves, original pruning/quiescence).
resetAcc(s,root)
let t0=getMonoTime()
let prod=searchRoot(s,root,50000)
let prodms=inNanoseconds(getMonoTime()-t0).float/1e6
report["original_engine"] = %*{"move":moveToUci(prod.move),"score":prod.score,"depth":prod.depth,"nodes":prod.nodes,"ms":prodms,"nodes_per_s":prod.nodes.float/(prodms/1000)}
echo report["original_engine"]
# Eight legal pawn moves, same full incremental evaluation as quantum test.
var pawns:seq[Move]
for f in 0..<8:
  for m in legalMoves(root):
    if int(m.fromSq)==8+f and int(m.toSq)==16+f:pawns.add m
doAssert pawns.len==8
resetAcc(s,root)
var acc:array[4,array[512,int16]]
var checksum:int64
let t1=getMonoTime()
for i in 0..<50000:
  var sum=0.0'f32
  let m=pawns[i and 7]
  for k in 0..<s.nets.len:
    accDelta(s.nets[k],s.accStack[0][k],acc[k],root,m)
    sum+=evalFromAccF(s.nets[k],acc[k])
  checksum+=int(sum/float32(s.nets.len))
let ms=inNanoseconds(getMonoTime()-t1).float/1e6
report["incremental"] = %*{"evals":50000,"ms":ms,"evals_per_s":50000000.0/ms,"checksum":checksum}
echo report["incremental"]
# Match the deltas measured in Aer: 8 pawn moves, interleaved networks.
var classic=newJArray()
for n in [16,64,256,512,2048]:
  var sink:int64
  let t=getMonoTime()
  for i in 0..<40000:
    let f=i and 7
    for k in 0..<4:
      let baseA=(8+f)*512
      let baseB=(16+f)*512
      for j in 0..<(n div 4):
        sink+=int(s.nets[k].t1[baseB+j])-int(s.nets[k].t1[baseA+j])
  let elapsed=inNanoseconds(getMonoTime()-t).float/1e6
  classic.add(%*{"neurons":n,"candidates":40000,"ms":elapsed,"us_per_candidate":elapsed*1000/40000,"checksum":sink})
report["classic_delta"]=classic
echo classic
# Export actual parent-child increments for the first neuron of each net.
# Validate all 2048 accumulators at every edge against independent full reconstruction.
var checked:int64
proc exportDelta(s:var Searcher,n:TNode,ply:int):JsonNode =
  if n.children.len==0:
    var vals:seq[int]= @[]
    for k in 0..<4:vals.add(int(s.accStack[ply][k][0]))
    return %*{"leaf_acc":vals}
  result=newJArray()
  for ch in n.children:
    ensureAcc(s,ply)
    markDelta(s,ply+1,n.st,ch.m)
    ensureAcc(s,ply+1)
    var ds:seq[int]= @[]
    for k in 0..<4:
      var full:array[512,int16]
      computeAcc(s.nets[k],ch.st,full)
      for j in 0..<512:
        doAssert full[j]==s.accStack[ply+1][k][j]
        inc checked
      ds.add(int(s.accStack[ply+1][k][0])-int(s.accStack[ply][k][0]))
    result.add(%*{"move":moveToUci(ch.m),"delta":ds,"next":exportDelta(s,ch,ply+1)})
var deltaTrees=newJArray()
for depth in [2,3]:
  let t=build(root,Move(fromSq: -1,toSq: -1),depth)
  resetAcc(s,root)
  var base:seq[int]= @[]
  for k in 0..<4:base.add(int(s.accStack[0][k][0]))
  deltaTrees.add(%*{"depth":depth,"base":base,"tree":exportDelta(s,t,0)})
report["delta_tree"]=deltaTrees
report["all_accumulators_verified"]= %checked
echo "ACCUMULATOR CHECKS ",checked

writeFile("nim_results.json",pretty(report))
