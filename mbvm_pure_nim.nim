import std/[streams, endians, tables, strutils, times]

type
  MbvmHeader* = object
    magic*: array[4, char]
    version*: array[2, uint8]
    flags*: uint16
    totalFiles*: uint32
    totalRawBytes*: int64
    totalSymbols*: uint32
    stringPoolCount*: uint32
    bytecodeLength*: uint32
    payloadCRC32*: uint32

  MbvmNimDB* = ref object
    header*: MbvmHeader
    strings*: seq[string]
    moveIndex*: Table[string, string]

proc readUint16BE(s: Stream): uint16 =
  var raw: uint16
  s.read(raw)
  bigEndian16(addr result, addr raw)

proc readUint32BE(s: Stream): uint32 =
  var raw: uint32
  s.read(raw)
  bigEndian32(addr result, addr raw)

proc readInt64BE(s: Stream): int64 =
  var raw: int64
  s.read(raw)
  bigEndian64(addr result, addr raw)

proc loadMbvmNim*(path: string): MbvmNimDB =
  let s = newFileStream(path, fmRead)
  if s == nil:
    raise newException(IOError, "Cannot open " & path)
  defer: s.close()

  result = MbvmNimDB(
    moveIndex: initTable[string, string](8192)
  )

  # 1. Read Header
  var magic: array[4, char]
  s.read(magic)
  result.header.magic = magic

  var ver: array[2, uint8]
  s.read(ver)
  result.header.version = ver

  result.header.flags = s.readUint16BE()
  result.header.totalFiles = s.readUint32BE()
  result.header.totalRawBytes = s.readInt64BE()
  result.header.totalSymbols = s.readUint32BE()
  result.header.stringPoolCount = s.readUint32BE()
  result.header.bytecodeLength = s.readUint32BE()
  result.header.payloadCRC32 = s.readUint32BE()

  # 2. String Pool
  let strCount = s.readUint32BE()
  result.strings = newSeq[string](strCount)
  for i in 0 ..< strCount:
    let sLen = s.readUint16BE()
    var strBuf = newString(sLen)
    if sLen > 0:
      let readBytes = s.readData(addr strBuf[0], int(sLen))
      if readBytes != int(sLen):
        break
    result.strings[i] = strBuf

  let strPool = result.strings

  # Helper to read string by ID
  proc readStr(): string =
    let id = s.readUint16BE()
    if int(id) < strPool.len:
      return strPool[id]
    return ""

  proc readStrSeq(): seq[string] =
    let count = int(s.readUint16BE())
    result = newSeq[string](count)
    for i in 0 ..< count:
      result[i] = readStr()

  # 3. Read Symbols
  let symCount = int(s.readUint32BE())
  for i in 0 ..< symCount:
    discard s.readUint16BE() # ID
    let kind = readStr()
    let pkg = readStr()
    let name = readStr()
    let receiver = readStr()
    let sig = readStr()
    discard s.readUint32BE() # bytecode offset
    discard s.readUint16BE() # bytecode len

    let fields = readStrSeq()
    let methods = readStrSeq()
    let outCalls = readStrSeq()
    let inCalls = readStrSeq()

    var moveSeq = ""
    var continuation = ""
    for f in fields:
      if f.startsWith("Move Sequence: "):
        moveSeq = f["Move Sequence: ".len .. ^1]
      elif f.startsWith("Continuations: "):
        continuation = f["Continuations: ".len .. ^1]

    if moveSeq.len > 0 and continuation.len > 0:
      let clean = moveSeq.toLowerAscii()
      let cleanSpaced = clean.replace("_", " ")
      var firstCont = continuation
      let cIdx = continuation.find(',')
      if cIdx >= 0:
        firstCont = continuation[0 ..< cIdx].strip()
      result.moveIndex[clean] = firstCont
      result.moveIndex[cleanSpaced] = firstCont
