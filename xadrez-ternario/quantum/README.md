# Ternary chess ANF on physical quantum hardware (Nim)

Experimental research, not production chess search. Pinned engine release v0.2.0, commit `3b693f343a47700d22ab7f9ca584e23ffd8cac88`. Model asset `pesos_4xG512.bin` from the [release](https://github.com/kbelludoo/bot-lichess-nim/releases/tag/v0.2.0), SHA-256 `45294c16c5739ca9876bfaa746025853112e9ed14a1f7be14641d4acc50914f1`. No weights or credentials are embedded here.

## Physical evidence: IBM Kingston, 156-qubit QPU

| Job | Qubits | Neurons | Shots | Exact joint results | Accuracy | Native CZ | Mapped gates* | Depth* |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| dcr6o58q40ec73fvcnjg | 3 | 1 | 256 | 242 | 94.53125% | 2 | 14 | — |
| dcr6rqgq40ec73fvcrbg | 6 | 1 | 512 | 450 | 87.890625% | 32 | 271 | 143 |
| same | 9 | 2 | 512 | 90 | 17.578125% | 260 | 1916 | 896 |
| same | 16 | 4 | 512 | 0 | 0% | 654 | 4766 | 1974 |

*Gate counts and depth of our submitted ISA QASM, not backend-internal postprocessing. Mapped gates exclude measurements; ladder depth includes final measurement layer. First and second jobs each report 3 QPU charge seconds (0.036145 and 0.042412 resource units). Not per-circuit or comparable to CPU latency. 6/9/16 output-register-only conditional bit agreements 95.8008%, 73.4049%, 54.9730%; full-word bit agreements 97.2005%, 82.2700%, 63.4155% include index bits as matching by construction; exact-word Wilson 95% intervals 84.78–90.44%, 14.53–21.11%, 0–0.745%. No measurement mitigation implemented by this code. Native independent complex-statevector checks of the exact QASM files passed for all expected output states with errors below 5e-14 for the ladder; raw shots independently rescored. The 3-qubit pilot used a selected linear XOR example; the ladder uses a harder, deterministic signed-delta fixture and a different output width. The curve is not an isolated causal experiment varying only qubit count. The joint-result metric becomes harder as more bits/neurons are measured.

## Native optimization

For the ladder, merge parity-phase terms across all ANF outputs, then traverse parity masks in Gray-code order. Initial per-monomial direct decomposition used 55/619/1863 CZ; merged decomposition 32/260/654 CZ at 6/9/16 qubits. Physical placement is a connected local graph, routing updates a logical-to-physical permutation; 80 deterministic layouts are evaluated. The prior manifest is preserved in `ladder_unmerged_manifest.json` as historical compiler output; the exact old baseline compiler path and original live coupling-map snapshot are not included and the old counts are not independently reproducible from this release. Only the optimized circuits were submitted. No claim that this is the globally optimal routing or an exact lower bound. All seven legal moves in the 9/16-qubit FEN and the padded invalid move are encoded. The 6-qubit case uses the first three moves and en passant. One neuron per included network was selected deterministically: first neuron with deltas of both signs in range, fallback first nonconstant. No hardware-result selection.

The earlier per-FEN native ANF verified 409,600 inputs per method across 2048 neurons, seven nonterminal FENs, including padded indices; 810,790 to 599,140 logical gates (-26.10%). Universal lookup verified 1,572,864 actual weights / 2,097,152 padded addresses by exact transforms; 2,095,036 to 1,374,869 logical gates (-34.37%). Logical gate counts are not physical ISA counts. No quantum speed advantage is established. Prior classical incremental 4-network evaluation approximately 191,759/s, measured separately; current hardware pilot does not perform equivalent full evaluations. The physical 16-qubit experiment yielded zero correct full outputs. The oracle is classically compiled from precomputed incremental deltas, not a coherent full NNUE, not quantum legal move generation, and not quantum minimax. The results support research into reducing gate count and connectivity overhead, not a practical quantum chess engine.

## Reproduce offline (Windows, Nim 2.4.2)

Run in this directory. No Python/Qiskit required. Recount existing raw measurements and independently simulate the exact published circuits:

```powershell
nim c -r -d:release --mm:orc audit_native.nim
nim c -r -d:release --mm:orc ladder_audit.nim
```

Rebuild per-position and universal logical tests from actual release weights: place verified `pesos_4xG512.bin` next to the programs. Generate the Windows-compatible core directly from the checked-in engine (only import list and standalone prefix, no engine algorithm edits):

```powershell
nim c -r -d:release --mm:orc prepare_core.nim
nim c -r -d:release --mm:orc position_export.nim
nim c -d:release --mm:orc position_export.nim
.\position_export.exe --out=custom_positions.json '1nbq1bnr/4p1p1/1p1k4/2p2prp/5P2/QppPP1PP/P5K1/RNB2BNR w - - 0 18'
nim c -r -d:release --mm:orc anf_native.nim
.\anf_native.exe custom_positions.json
nim c -r -d:release --mm:orc universal_native.nim
nim c -r -d:release --mm:orc search_benchmark.nim
```

For a NEW hardware run, use a separate scratch copy of this folder WITHOUT existing job record, so published QASM and evidence remain immutable. Create an IBM Open Plan instance; save API key JSON outside Git, path passed explicitly. Native HTTPS uses WinHTTP certificate validation, disables redirects, IAM token in memory, official Open Plan ID verified from both resource controller and Quantum service. No paid fallback. Check the open-plan instance and backend are available before submission:

```powershell
nim c -d:release --mm:orc ladder_native.nim
.\ladder_native.exe 'C:\private\apikey.json' preview
# Explicit new job, consumes Open Plan allowance:
.\ladder_native.exe 'C:\private\apikey.json' submit
# Only retrieve a pending job in the scratch directory (never submits):
.\ladder_native.exe 'C:\private\apikey.json' resume
```

Published completed result files are immutable: resume refuses to overwrite them. Use offline audit to verify the published files, or a separate scratch directory to retrieve a pending job. An atomic Windows CREATE_NEW lock reserves the experiment directory before API operations. An existing job record prevents a second submission; a stale lock or pending record requires inspecting IBM before manually clearing it. Do not clear an uncertain submission. Existing job IDs, expected signed deltas, physical qubit mapping, JSON raw samples, independent scoring, QASM, and usage fields are recorded next to the sources. SHA256SUMS.txt covers the published deliverables. No account IDs, service CRNs, bearer/API tokens or complete account status responses should be committed. The original bot is unchanged.
