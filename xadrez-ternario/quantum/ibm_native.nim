# Native HTTPS using Windows WinHTTP (TLS and certificate validation by Windows).
import std/[json, strutils, uri]
type H = pointer
const dll = "winhttp.dll"
proc WinHttpOpen(a: WideCString; b: uint32; c,d: WideCString; e: uint32): H {.stdcall, dynlib:dll, importc.}
proc WinHttpConnect(a:H; b:WideCString; c:uint16; d:uint32):H {.stdcall,dynlib:dll,importc.}
proc WinHttpOpenRequest(a:H; b,c,d,e:WideCString; f:pointer; g:uint32):H {.stdcall,dynlib:dll,importc.}
proc WinHttpSendRequest(a:H; b:WideCString; c:uint32; d:pointer; e,f:uint32; g:uint):int32 {.stdcall,dynlib:dll,importc.}
proc WinHttpReceiveResponse(a:H; b:pointer):int32 {.stdcall,dynlib:dll,importc.}
proc WinHttpQueryHeaders(a:H; b:uint32; c:WideCString; d:pointer; e,f:ptr uint32):int32 {.stdcall,dynlib:dll,importc.}
proc WinHttpReadData(a:H; b:pointer; c:uint32; d:ptr uint32):int32 {.stdcall,dynlib:dll,importc.}
proc WinHttpCloseHandle(a:H):int32 {.stdcall,dynlib:dll,importc.}
proc WinHttpSetTimeouts(a:H; b,c,d,e:int32):int32 {.stdcall,dynlib:dll,importc.}
proc WinHttpSetOption(a:H; b:uint32; c:pointer; d:uint32):int32 {.stdcall,dynlib:dll,importc.}
proc require(ok:bool; stage:string) =
  if not ok: raise newException(IOError,"WinHTTP failed: " & stage)
proc request*(host,path,verb,headers:string; body=""): JsonNode =
  let session=WinHttpOpen(newWideCString("NimQuantum/1"),0,nil,nil,0)
  require(session!=nil,"session")
  defer: discard WinHttpCloseHandle(session)
  require(WinHttpSetTimeouts(session,15000,15000,30000,30000)!=0,"timeouts")
  let conn=WinHttpConnect(session,newWideCString(host),443,0)
  require(conn!=nil,"connect")
  defer: discard WinHttpCloseHandle(conn)
  let req=WinHttpOpenRequest(conn,newWideCString(verb),newWideCString(path),nil,nil,nil,0x00800000'u32)
  require(req!=nil,"request")
  defer: discard WinHttpCloseHandle(req)
  # Disable redirects so secrets cannot be forwarded to a different host.
  var redirectPolicy=0'u32
  require(WinHttpSetOption(req,88,addr redirectPolicy,4)!=0,"redirect policy")
  let data=if body.len>0: cast[pointer](unsafeAddr body[0]) else:nil
  require(WinHttpSendRequest(req,newWideCString(headers),uint32.high,data,body.len.uint32,body.len.uint32,0)!=0,"send")
  require(WinHttpReceiveResponse(req,nil)!=0,"receive")
  var status=0'u32
  var size=4'u32
  require(WinHttpQueryHeaders(req,19'u32 or 0x20000000'u32,nil,addr status,addr size,nil)!=0,"status")
  var raw=""
  var buf:array[16384,char]
  while true:
    var n=0'u32
    require(WinHttpReadData(req,addr buf[0],buf.len.uint32,addr n)!=0,"read")
    if n==0:break
    if raw.len+int(n)>32*1024*1024:raise newException(IOError,"response too large")
    let off=raw.len
    raw.setLen(off+int(n))
    copyMem(addr raw[off],addr buf[0],int(n))
  if status notin 200'u32..299'u32:
    raise newException(IOError,"HTTP " & $status & " from " & host)
  if raw.len==0:return newJNull()
  result=parseJson(raw)
const openPlan* = "850b21a7-71de-4e53-9441-1abdd202f35d"
type IBM* = object
  token*,crn*,host*:string
proc login*(keyPath:string):IBM =
  let key=parseFile(keyPath)["apikey"].getStr()
  require(key.len>20,"API key format")
  let auth=request("iam.cloud.ibm.com","/identity/token","POST","Content-Type: application/x-www-form-urlencoded\r\nAccept: application/json\r\n",
    "grant_type=urn%3Aibm%3Aparams%3Aoauth%3Agrant-type%3Aapikey&apikey=" & encodeUrl(key))
  result.token=auth["access_token"].getStr()
  require(result.token.len>0,"IAM token")
  let h="Authorization: Bearer " & result.token & "\r\nAccept: application/json\r\n"
  echo "IAM_AUTHENTICATED"
  let instances=request("resource-controller.cloud.ibm.com","/v2/resource_instances?resource_id=b6049020-80f4-11eb-a0f7-e35ec9b4054f&resource_plan_id=" & openPlan,"GET",h)
  for i in instances["resources"]:
    if i["resource_plan_id"].getStr()!=openPlan or i["state"].getStr()!="active":continue
    let crn=i["crn"].getStr()
    if ":us-east:" in crn:
      result.crn=crn
      result.host="quantum.cloud.ibm.com"
      break
    elif ":eu-de:" in crn:
      result.crn=crn
      result.host="eu-de.quantum.cloud.ibm.com"
  require(result.crn.len>0,"no active Open Plan instance; create one at IBM Quantum")
  echo "OPEN_PLAN_VERIFIED"
proc api*(ibm:IBM; path:string; verb="GET"; body=""):JsonNode =
  request(ibm.host,"/api/v1" & path,verb,"Authorization: Bearer " & ibm.token & "\r\nService-CRN: " & ibm.crn & "\r\nIBM-API-Version: 2026-04-15\r\nContent-Type: application/json\r\nAccept: application/json\r\n",body)
when isMainModule:
  import std/os
  try:
    if paramCount()!=1:quit("Usage: ibm_native.exe <local-key.json>",1)
    let ibm=login(paramStr(1))
    let instance=ibm.api("/instance")
    doAssert instance["plan_id"].getStr()==openPlan
    echo "IBM OPEN PLAN CONNECTED"
    for d in ibm.api("/backends")["devices"]: echo d["name"], " qubits=", d["qubits"], " queue=", d["queue_length"]
  except CatchableError:
    # Do not print exception bodies, JSON values, headers or credentials.
    echo "Connection failed: ",getCurrentException().name
    quit(1)

# Atomic reservation: CREATE_NEW fails if another process holds the file.
proc reserveHandle(path:WideCString; access,share:uint32; security:pointer;
                   disposition,flags:uint32; templateFile:pointer):pointer
  {.stdcall,dynlib:"kernel32.dll",importc:"CreateFileW".}
proc closeReservation(h:pointer):int32
  {.stdcall,dynlib:"kernel32.dll",importc:"CloseHandle".}
proc reserveRun*(path:string) =
  let handle=reserveHandle(newWideCString(path),0x40000000'u32,0,nil,1,0x80,nil)
  if handle==cast[pointer](uint.high):
    raise newException(IOError,"Run is reserved; inspect existing job/lock before retry.")
  if closeReservation(handle)==0:
    raise newException(IOError,"Cannot close reservation; inspect lock.")
