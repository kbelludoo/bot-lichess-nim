import std/[json, bitops, monotimes, times]
when isMainModule: import std/os
type Gate* = tuple[mask, target:int]
proc coefficients*(values:seq[int]; polarity:int):seq[int] =
  result=newSeq[int](values.len)
  for i in 0..<values.len:result[i]=values[i xor polarity]
  var bit=1
  while bit<values.len:
    for i in 0..<values.len:
      if (i and bit)!=0:result[i]=result[i] xor result[i xor bit]
    bit=bit shl 1
proc logicalGates*(coeff:seq[int]; width:int):seq[Gate] =
  for mask,x in coeff:
    for t in 0..<width:
      if (x and (1 shl t))!=0:result.add((mask,t))
proc cost(c:seq[int]; polarity:int):int =
  result=2*countSetBits(polarity)
  for m,v in c:
    # Reversible logical gate count, not physical primitive decomposition.
    result+=countSetBits(v)
proc best*(values:seq[int]):tuple[polarity:int, coeff:seq[int], gates:int] =
  result.coeff=coefficients(values,0)
  result.gates=cost(result.coeff,0)
  for p in 1..<values.len:
    let c=coefficients(values,p)
    let n=cost(c,p)
    if n<result.gates:result=(p,c,n)
proc verify*(gates:seq[Gate]; values:seq[int]; polarity:int) =
  # Simulate reversible controlled-X gates on every computational basis input.
  # Uniform superposition is exact because the gate permutation has no phases.
  for x,v in values:
    var outBits=0
    for g in gates:
      if ((x xor polarity) and g.mask)==g.mask:outBits=outBits xor (1 shl g.target)
    doAssert outBits==v
proc benchmark*(path:string):JsonNode =
  result=newJArray()
  for pos in parseFile(path):
    let moves=pos["moves"]
    if moves.len==0:continue
    var n=1
    while n<moves.len:n=n shl 1
    var allCases, original, optimized=0
    let t=getMonoTime()
    for k in 0..<4:
      for neuron in 0..<512:
        var values=newSeq[int](n)
        for j in 0..<moves.len:
          values[j]=(moves[j]["delta"][k][neuron].getInt() and 15) or 16
        let c=coefficients(values,0)
        let b=best(values)
        let g=logicalGates(c,5)
        let bg=logicalGates(b.coeff,5)
        verify(g,values,0)
        verify(bg,values,b.polarity)
        original+=g.len
        optimized+=b.gates
        allCases+=n
    let ms=inNanoseconds(getMonoTime()-t).float/1e6
    let row = %*{"name":pos["name"],"moves":moves.len,"cases_per_method":allCases,"positive_logical_gates":original,"optimized_logical_gates":optimized,"elapsed_ms":ms}
    result.add(row)
    echo row
when isMainModule:
  let file=if paramCount()>0:paramStr(1) else:"positions.json"
  writeFile("nim_anf_" & splitFile(file).name & ".json", $benchmark(file))
