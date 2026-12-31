# Standalone experimental harness; production core is included unchanged.
include core_windows
import std/[json,monotimes]
var nets=loadNets("pesos_4xG512.bin")
proc exportPosition(name,fen:string):JsonNode =
  let parent=parseFen(fen)
  var moves=legalMoves(parent)
  moves.sort(proc(a,b:Move):int=cmp(moveToUci(a),moveToUci(b)))
  var rootAcc:array[4,array[512,int16]]
  for k in 0..<4:computeAcc(nets[k],parent,rootAcc[k])
  var rows=newJArray()
  var checks,castles,eps,promotions,captures:int
  let start=getMonoTime()
  for m in moves:
    let child=makeMove(parent,m)
    var changes:seq[array[2,int]] = @[]
    for sq in 0..<64:
      let old=parent.board[sq]
      let newp=child.board[sq]
      if old!=newp:
        if old!=0:changes.add([featIdx(old,sq),-1])
        if newp!=0:changes.add([featIdx(newp,sq),1])
    let p=parent.board[m.fromSq]
    let castle=abs(p)==6 and abs(int(m.toSq)-int(m.fromSq))==2
    let ep=abs(p)==1 and m.toSq.int==parent.epSq.int and parent.board[m.toSq]==0 and m.fromSq mod 8!=m.toSq mod 8
    let promotion=m.promo!=0
    let capture=parent.board[m.toSq]!=0 or ep
    if castle:inc castles
    if ep:inc eps
    if promotion:inc promotions
    if capture:inc captures
    var delta:seq[seq[int]]= @[]
    for k in 0..<4:
      var incremental,full:array[512,int16]
      accDelta(nets[k],rootAcc[k],incremental,parent,m)
      computeAcc(nets[k],child,full)
      var ds:seq[int]= @[]
      for j in 0..<512:
        var direct=0
        for pair in changes:direct+=pair[1]*int(nets[k].t1[pair[0]*512+j])
        doAssert incremental[j]==full[j] and direct==int(full[j])-int(rootAcc[k][j])
        doAssert direct >= -4 and direct <= 4
        ds.add(direct);inc checks
      delta.add(ds)
    rows.add(%*{"uci":moveToUci(m),"changes":changes,"castle":castle,"ep":ep,"promotion":promotion,"capture":capture,"delta":delta})
  let ms=inNanoseconds(getMonoTime()-start).float/1e6
  result = %*{"name":name,"fen":fen,"legal_moves":moves.len,"checked":checks,"castles":castles,"en_passant":eps,"promotions":promotions,"captures":captures,"ms":ms,"moves":rows}
  echo name," moves=",moves.len," checked=",checks," castles=",castles," ep=",eps," promotions=",promotions," captures=",captures
var outp=newJArray()
var args:seq[string] = @[]
var outputPath="positions.json"
for a in commandLineParams():
  if a.startsWith("--out="): outputPath=a[6..^1]
  else: args.add(a)
if args.len>0:
  outp.add(exportPosition("custom",args.join(" ")))
else:
  for (name,fen) in [
      ("start",StartFen),
      ("kiwipete","r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1"),
      ("ep","4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 1"),
      ("promotion","1r2k3/P7/8/8/8/8/8/4K3 w - - 0 1"),
      ("black_castle","r3k2r/8/8/8/8/8/8/R3K2R b KQkq - 0 1"),
      ("black_promotion","4k3/8/8/8/8/8/p7/1R2K3 b - - 0 1"),
      ("terminal","7k/6Q1/6K1/8/8/8/8/8 b - - 0 1")]:
    outp.add(exportPosition(name,fen))
  doAssert outp[1]["castles"].getInt()>0
  doAssert outp[2]["en_passant"].getInt()==1
  doAssert outp[3]["promotions"].getInt()>=4
  doAssert outp[4]["castles"].getInt()>0
  doAssert outp[5]["promotions"].getInt()>=4
  doAssert outp[6]["legal_moves"].getInt()==0
writeFile(outputPath,$outp)
echo "POSITION EXPORT PASS"
