# Universal, FEN-independent ternary weight lookup, with blockwise ANF.
include core_windows
import std/[json, monotimes]
import anf_native
proc signs(w:int):int =
  if w>0:1 elif w<0:2 else:0
proc inverseVerify(c, v:seq[int]) =
  # The binary Mobius transform is self-inverse.
  doAssert coefficients(c,0)==v
let nets=loadNets("pesos_4xG512.bin")
var cases, sampledCases, flatGates, blockGates=0
var sampleFlat, sampleBlock=0
let t=getMonoTime()
for k in 0..<4:
  for j in 0..<512:
    var values=newSeq[int](1024)
    for a in 0..<768:
      let w=int(nets[k].t1[a*512+j])
      doAssert w in -1..1
      values[a]=signs(w)
    let c=coefficients(values,0)
    inverseVerify(c,values)
    let fg=logicalGates(c,2)
    flatGates+=fg.len
    if j==0:
      verify(fg,values,0)
      sampleFlat+=fg.len
      sampledCases+=1024
    var total=0
    for blockIdx in 0..<12:
      var v=newSeq[int](64)
      for sq in 0..<64:v[sq]=values[blockIdx*64+sq]
      let opt=best(v)
      var shifted=newSeq[int](64)
      for i in 0..<64:shifted[i]=v[i xor opt.polarity]
      inverseVerify(opt.coeff,shifted)
      let g=logicalGates(opt.coeff,2)
      # Fixed 4-bit equality controls select the piece/color block.
      # Count one logical controlled-X per nonzero coefficient plus
      # two X per inverted square control and per inverted selector bit.
      let baseline=coefficients(v,0)
      let ordinary=logicalGates(baseline,2)
      let selectorCost=2*(4-countSetBits(blockIdx))
      let candidate=g.len+2*countSetBits(opt.polarity)
      total+=selectorCost+min(candidate,ordinary.len)
      if j==0:
        verify(g,v,opt.polarity)
    # Invalid addresses select no block and therefore emit 00.
    blockGates+=total
    if j==0:sampleBlock+=total
    cases+=1024
let row= %*{"weights":768*2048,"padded_addresses_checked":cases,"sampled_flat_gate_cases":sampledCases,"sampled_block_gate_cases_valid":4*768,"flat_logical_gates":flatGates,"blocked_logical_gates":blockGates,"sample_flat_logical_gates":sampleFlat,"sample_block_logical_gates":sampleBlock,"elapsed_ms":inNanoseconds(getMonoTime()-t).float/1e6}
writeFile("nim_universal_lookup.json",$row)
echo row
