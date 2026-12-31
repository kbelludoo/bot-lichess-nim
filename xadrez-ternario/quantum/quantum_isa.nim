# Native logical compiler and physical routing on a backend's CZ topology.
import std/[json, math, bitops, random, algorithm, sequtils, complex]
type
  Op* = object
    kind*:char # H, X, R (Rz), C (CNOT), Z (CZ), S (SX)
    a*,b*:int
    theta*:float
  Isa* = object
    nodes*,measurement*:seq[int]
    ops*:seq[Op]
    swaps*,cz*,depth*:int
    qasm*:string
proc emit(ops:var seq[Op]; kind:char; a:int; b = -1; theta=0.0) =
  ops.add(Op(kind:kind,a:a,b:b,theta:theta))
proc mcx*(ops:var seq[Op]; controls:seq[int]; target:int) =
  case controls.len
  of 0:ops.emit('X',target)
  of 1:ops.emit('C',controls[0],target)
  else:
    # Exact ancilla-free phase polynomial for C^k Z, conjugated by H.
    # AND(x) = 2^(1-n) * sum_{S nonempty} (-1)^(|S|-1) XOR(S).
    ops.emit('H',target)
    let all=controls & @[target]
    let angle=PI/float(1 shl (all.len-1))
    for mask in 1..<(1 shl all.len):
      var subset:seq[int]
      for i,x in all:
        if (mask and (1 shl i))!=0:subset.add(x)
      let pivot=subset[^1]
      for i in 0..<subset.len-1:ops.emit('C',subset[i],pivot)
      ops.emit('R',pivot,theta=(if (countSetBits(mask) and 1)==1:angle else: -angle))
      if subset.len>1:
        for i in countdown(subset.len-2,0):ops.emit('C',subset[i],pivot)
    ops.emit('H',target)
proc h(ops:var seq[Op]; a:int) =
  ops.emit('R',a,theta=PI/2)
  ops.emit('S',a)
  ops.emit('R',a,theta=PI/2)
proc nativeCx(ops:var seq[Op]; a,b:int) =
  ops.h(b)
  ops.emit('Z',a,b)
  ops.h(b)
proc shortest(graph:seq[seq[int]]; a,b:int):seq[int] =
  var prev=newSeqWith(graph.len,-1)
  var todo = @[a]
  prev[a]=a
  var i=0
  while i<todo.len and prev[b]<0:
    let x=todo[i]
    inc i
    for y in graph[x]:
      if prev[y]<0:prev[y]=x;todo.add(y)
  doAssert prev[b]>=0
  var x=b
  while x!=a:result.add(x);x=prev[x]
  result.add(a)
  result.reverse()
proc route(logical:seq[Op]; graph:seq[seq[int]]; layout:seq[int]):Isa =
  let n=layout.len
  result.nodes=toSeq(0..<n)
  var loc=layout
  var owner=newSeq[int](n)
  for l,p in loc:owner[p]=l
  for op in logical:
    var a=loc[op.a]
    case op.kind
    of 'H':result.ops.h(a)
    of 'X','R':result.ops.emit(op.kind,a,theta=op.theta)
    of 'C':
      let b=loc[op.b]
      let path=shortest(graph,a,b)
      for i in 0..<path.len-2:
        let x=path[i]
        let y=path[i+1]
        result.ops.nativeCx(x,y)
        result.ops.nativeCx(y,x)
        result.ops.nativeCx(x,y)
        swap(owner[x],owner[y])
        loc[owner[x]]=x
        loc[owner[y]]=y
        inc result.swaps
      a=loc[op.a]
      doAssert loc[op.b] in graph[a]
      result.ops.nativeCx(a,loc[op.b])
    else:raise newException(ValueError,"invalid logical op")
  result.measurement=loc
  var layers=newSeq[int](n)
  for op in result.ops:
    if op.kind=='Z':
      let d=max(layers[op.a],layers[op.b])+1
      layers[op.a]=d;layers[op.b]=d
      inc result.cz
    else:inc layers[op.a]
  result.depth=max(layers)+1
proc physicalGraph(config:JsonNode; n:int):tuple[nodes:seq[int],graph:seq[seq[int]]] =
  var all=newSeq[seq[int]](config["n_qubits"].getInt())
  for edge in config["coupling_map"]:
    let a=edge[0].getInt()
    let b=edge[1].getInt()
    if b notin all[a]:all[a].add(b)
    if a notin all[b]:all[b].add(a)
  # Dense connected local region, deterministically chosen on backend graph.
  var bestScore= -1
  for start in 0..<all.len:
    var q = @[start]
    var j=0
    while j<q.len and q.len<n:
      for x in all[q[j]]:
        if x notin q:q.add(x)
        if q.len==n:break
      inc j
    if q.len!=n:continue
    var score=0
    for x in q:
      for y in all[x]:
        if y in q:inc score
    if score>bestScore:result.nodes=q;bestScore=score
  doAssert result.nodes.len==n
  result.graph=newSeq[seq[int]](n)
  for i,x in result.nodes:
    for j,y in result.nodes:
      if y in all[x]:result.graph[i].add(j)
proc compileIsa*(config:JsonNode; logical:seq[Op]; n:int):Isa =
  for name in ["rz","sx","cz","x"]:doAssert %name in config["basis_gates"]
  let (physical,graph)=physicalGraph(config,n)
  var rng=initRand(20261231+n)
  var layout=toSeq(0..<n)
  result=route(logical,graph,layout)
  for _ in 0..<79:
    rng.shuffle(layout)
    let candidate=route(logical,graph,layout)
    if candidate.cz<result.cz or (candidate.cz==result.cz and candidate.depth<result.depth):result=candidate
  result.nodes=physical
  result.qasm="OPENQASM 3.0;\ninclude \"stdgates.inc\";\nbit[" & $n & "] c;\n"
  for op in result.ops:
    let a="$" & $physical[op.a]
    case op.kind
    of 'R':result.qasm.add("rz(" & $op.theta & ") " & a & ";\n")
    of 'S':result.qasm.add("sx " & a & ";\n")
    of 'X':result.qasm.add("x " & a & ";\n")
    of 'Z':result.qasm.add("cz " & a & ", $" & $physical[op.b] & ";\n")
    else:raise newException(ValueError,"invalid ISA op")
  for i,j in result.measurement:result.qasm.add("c[" & $i & "] = measure $" & $physical[j] & ";\n")
proc verifyIsa*(isa:Isa; expected:seq[int]):float =
  # Independent complex statevector on mapped physical qubits.
  let n=isa.nodes.len
  var state=newSeq[Complex64](1 shl n)
  state[0]=complex64(1,0)
  for op in isa.ops:
    let m=1 shl op.a
    case op.kind
    of 'R':
      let lo=complex64(cos(-op.theta/2),sin(-op.theta/2))
      let hi=conjugate(lo)
      for i in 0..<state.len:
        state[i]*=(if (i and m)==0:lo else:hi)
    of 'S','X':
      for base in countup(0,state.len-1,2*m):
        for k in 0..<m:
          let i=base+k
          let j=i+m
          let a=state[i]
          let b=state[j]
          if op.kind=='X':state[i]=b;state[j]=a
          else:
            state[i]=complex64(0.5,0.5)*a+complex64(0.5,-0.5)*b
            state[j]=complex64(0.5,-0.5)*a+complex64(0.5,0.5)*b
    of 'Z':
      let mask=m or (1 shl op.b)
      for i in 0..<state.len:
        if (i and mask)==mask:state[i] = -state[i]
    else:raise newException(ValueError,"invalid ISA statevector op")
  var probs=newSeq[float](state.len)
  for i,v in state:
    var k=0
    for logical,physical in isa.measurement:
      if (i and (1 shl physical))!=0:k=k or (1 shl logical)
    probs[k]=v.re*v.re+v.im*v.im
  for i,p in probs:
    let target=if i in expected:1.0/expected.len.float else:0.0
    result=max(result,abs(p-target))
  doAssert result<1e-9

proc jointAnf*(ops:var seq[Op]; bits,n:int; gates:seq[tuple[mask,target:int]]) =
  # Combine all diagonal phase-polynomial terms before synthesizing them.
  # Denominator 2^bits, integer coefficients modulo 2^(bits+1).
  let scale=1 shl bits
  var coeff=newSeq[int](1 shl n)
  var active=newSeq[bool](n)
  for g in gates:
    let t=bits+g.target
    active[t]=true
    let term=g.mask or (1 shl t)
    let k=countSetBits(term)-1
    let v=scale shr k
    var s=term
    while s>0:
      coeff[s] += (if (countSetBits(s) and 1)==1:v else: -v)
      s=(s-1) and term
  for t in bits..<n:
    if active[t]:ops.emit('H',t)
  for pivot in 0..<n:
    var relevant=0
    let p=1 shl pivot
    # Only input bits may appear below target pivots.
    let limit=1 shl min(bits,pivot)
    for m in 0..<limit:
      if coeff[p or m] mod (2*scale)!=0:relevant=relevant or m
    var small:seq[int]
    for j in 0..<min(bits,pivot):
      if (relevant and (1 shl j))!=0:small.add(j)
    var last=0
    for k in 0..<(1 shl small.len):
      let gray=k xor (k shr 1)
      var mask=0
      for j,b in small:
        if (gray and (1 shl j))!=0:mask=mask or (1 shl b)
      let v=coeff[p or mask] mod (2*scale)
      if v==0:continue
      let change=last xor mask
      for j,b in small:
        if (change and (1 shl b))!=0:ops.emit('C',b,pivot)
      ops.emit('R',pivot,theta=PI*float(v)/scale.float)
      last=mask
    for b in small:
      if (last and (1 shl b))!=0:ops.emit('C',b,pivot)
  for t in bits..<n:
    if active[t]:ops.emit('H',t)
