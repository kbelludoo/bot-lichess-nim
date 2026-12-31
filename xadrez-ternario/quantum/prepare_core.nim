# Generate the Windows-compatible harness core from the checked-in engine.
# The experiment is pinned to v0.2.0; no chess logic is modified.
import std/[strutils, os]
const marker="# ------------------------------------------- livro dos mestres + cache"
const oldImport="import std/[algorithm, bitops, math, os, osproc, posix, sequtils, strformat,\n            sets, strutils, tables, times]"
const newImport="import std/[algorithm, bitops, os, sequtils,\n            sets, strutils, tables, times]"
let source=if paramCount()==1:paramStr(1) else:"../conjunto/motor_conjunto_livro.nim"
let text=readFile(source).replace("\r\n","\n")
let cut=text.find(marker)
doAssert cut>0 and text.count(oldImport)==1
let prefix=text[0..<cut].replace(oldImport,newImport)
doAssert "proc searchRoot" in prefix and "proc accDelta" in prefix
writeFile("core_windows.nim",prefix)
echo "Generated core_windows.nim from checked-in motor; verify against pinned release."
