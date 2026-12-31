import std/[os, times]
import ibm_native
proc test() =
  let path="reservation-" & $getCurrentProcessId() & "-" & $getTime().toUnix() & ".lock"
  reserveRun(path)
  defer:removeFile(path)
  var rejected=false
  try:reserveRun(path)
  except IOError:rejected=true
  doAssert rejected and fileExists(path)
  echo "EXCLUSIVE RESERVATION PASS"
test()
