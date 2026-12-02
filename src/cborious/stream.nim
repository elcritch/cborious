import std/streams
import std/endians
import ./types
include ./effects

# CBORious stream implementation written in nim
#
# The code in this file mostly taken from msgpack4nim, which is:
# https://github.com/Araq/msgpack4nim
#
# The license is:
#
# MessagePack implementation written in nim
#
# Copyright (c) 2015-2019 Andri Lim
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in
# all copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
# THE SOFTWARE.
#
#
#-------------------------------------

export streams

type
  EncodingMode* = enum
    CborObjToArray
    CborObjToMap
    CborObjToStream
    CborCanonical
    CborEnumAsString
    CborCheckHoleyEnums
    CborSelfDescribe

  CborStream* = ref object of StringStreamObj
    encodingMode: set[EncodingMode]

const defaultCborEncodingMode*: set[EncodingMode] = {CborObjToArray, CborCheckHoleyEnums}

when defined(nimony):
  const littleEndianHost = not defined(bigEndian)
else:
  const littleEndianHost = system.cpuEndian == littleEndian

{.push gcsafe.}

template cborIO*(body: untyped): untyped {.cborTemplate.} =
  when defined(nimony):
    try:
      body
    except ErrorCode as error:
      failCbor(CborException, "CBOR stream I/O failed: " & $error)
  else:
    body

template readNumber(s: Stream, T: typedesc, nimReader: untyped): untyped {.cborTemplate.} =
  when defined(nimony):
    block:
      var number = default(T)
      let count = cborIO(s.readData(addr number, sizeof(T)))
      if count != sizeof(T):
        failCbor(CborEndOfBufferError, "truncated CBOR number")
      number
  else:
    nimReader

proc readExactChar*(s: Stream): char {.cborRaises.} =
  ## Read one byte and signal end of input if the stream is exhausted.
  when defined(nimony):
    result = '\0'
    if cborIO(s.readData(addr result, 1)) != 1:
      failCbor(CborEndOfBufferError, "unexpected end of CBOR input")
  else:
    when nimvm:
      var buf = " "
      if s.readDataStr(buf, 0 .. 0) != 1:
        raise newException(IOError, "unexpected end of CBOR input")
      result = buf[0]
    else:
      if s.readData(addr result, 1) != 1:
        raise newException(IOError, "unexpected end of CBOR input")

proc checkRemaining*(s: Stream, minimum: int) {.cborRaises.} =
  if s of StringStream and minimum > StringStream(s).data.len - cborIO(s.getPosition()):
    when defined(nimony):
      failCbor(CborEndOfBufferError, "truncated CBOR input")
    else:
      raise newException(IOError, "truncated CBOR input")

# Endianness-aware utility functions (following msgpack4nim pattern)
when littleEndianHost:
  proc store16*(s: Stream, val: uint16) {.cborRaises.} =
    var res = default(typeof(val))
    swapEndian16(addr(res), unsafeAddr(val))
    cborIO(s.write(res))

  proc store32*(s: Stream, val: uint32) {.cborRaises.} =
    var res = default(typeof(val))
    swapEndian32(addr(res), unsafeAddr(val))
    cborIO(s.write(res))

  proc store64*(s: Stream, val: uint64) {.cborRaises.} =
    var res = default(typeof(val))
    swapEndian64(addr(res), unsafeAddr(val))
    cborIO(s.write(res))

  proc unstore16*(s: Stream): uint16 {.cborRaises.} =
    var tmp: uint16 = cast[uint16](readNumber(s, int16, s.readInt16()))
    result = 0
    swapEndian16(addr(result), addr(tmp))

  proc unstore32*(s: Stream): uint32 {.cborRaises.} =
    var tmp: uint32 = cast[uint32](readNumber(s, int32, s.readInt32()))
    result = 0
    swapEndian32(addr(result), addr(tmp))

  proc unstore64*(s: Stream): uint64 {.cborRaises.} =
    var tmp: uint64 = cast[uint64](readNumber(s, int64, s.readInt64()))
    result = 0
    swapEndian64(addr(result), addr(tmp))
else:
  proc store16*(s: Stream, val: uint16) {.cborRaises.} = cborIO(s.write(val))
  proc store32*(s: Stream, val: uint32) {.cborRaises.} = cborIO(s.write(val))
  proc store64*(s: Stream, val: uint64) {.cborRaises.} = cborIO(s.write(val))
  proc unstore16*(s: Stream): uint16 {.cborRaises.} = cast[uint16](readNumber(s, int16, s.readInt16()))
  proc unstore32*(s: Stream): uint32 {.cborRaises.} = cast[uint32](readNumber(s, int32, s.readInt32()))
  proc unstore64*(s: Stream): uint64 {.cborRaises.} = cast[uint64](readNumber(s, int64, s.readInt64()))

# Extended Endianness-aware utility functions
when littleEndianHost:
  proc storeBE*[T](s: Stream, val: T) {.cborRaises, cborTemplate.} =
    when sizeof(T) == 2:
      s.store16(cast[uint16](val))
    elif sizeof(T) == 4:
      s.store32(cast[uint32](val))
    elif sizeof(T) == 8:
      s.store64(cast[uint64](val))
    else: {.error: "unsupported size: " & $sizeof(T) & " for: " & $(T).}

  proc unstoreBE*[T](s: Stream, tp: typedesc[T]): T {.cborRaises, cborTemplate.} =
    when sizeof(T) == 2:
      cast[T](readNumber(s, int16, s.readInt16()))
    elif sizeof(T) == 4:
      cast[T](readNumber(s, int32, s.readInt32()))
    elif sizeof(T) == 8:
      cast[T](readNumber(s, int64, s.readInt64()))
    else:
      when defined(nimony):
        failCbor(CborInvalidArgError, "unsupported CBOR number size")
      else:
        {.error: "unsupported size: " & $(sizeof(T)).}
else:
  proc storeBE*[T](s: Stream, val: T) {.cborRaises, cborTemplate.} = cborIO(s.write(val))
  proc unstoreBE*[T](s: Stream, tp: typedesc[T]): T {.cborRaises, cborTemplate.} =
    when sizeof(T) == 2:
      cast[T](s.unstore16())
    elif sizeof(T) == 4:
      cast[T](s.unstore32())
    elif sizeof(T) == 8:
      cast[T](s.unstore64())
    else:
      when defined(nimony):
        failCbor(CborInvalidArgError, "unsupported CBOR number size")
      else:
        {.error: "unsupported size: " & $(sizeof(T)).}

when not littleEndianHost:
  proc storeLE*[T](s: Stream, val: T) {.cborRaises, cborTemplate.} =
    when sizeof(T) == 2:
      s.store16(cast[uint16](val))
    elif sizeof(T) == 4:
      s.store32(cast[uint32](val))
    elif sizeof(T) == 8:
      s.store64(cast[uint64](val))
    else:
      when defined(nimony):
        failCbor(CborInvalidArgError, "unsupported CBOR number size")
      else:
        {.error: "unsupported size: " & $(sizeof(T)).}

  proc unstoreLE*[T](s: Stream, tp: typedesc[T]): T {.cborRaises, cborTemplate.} =
    when sizeof(T) == 2:
      cast[T](s.unstore16())
    elif sizeof(T) == 4:
      cast[T](s.unstore32())
    elif sizeof(T) == 8:
      cast[T](s.unstore64())
    else:
      when defined(nimony):
        failCbor(CborInvalidArgError, "unsupported CBOR number size")
      else:
        {.error: "unsupported size: " & $(sizeof(T)).}
else:
  proc storeLE*[T](s: Stream, val: T) {.cborRaises, cborTemplate.} = cborIO(s.write(val))
  proc unstoreLE*[T](s: Stream, tp: typedesc[T]): T {.cborRaises, cborTemplate.} =
    when sizeof(T) == 2:
      cast[T](s.unstore16())
    elif sizeof(T) == 4:
      cast[T](s.unstore32())
    elif sizeof(T) == 8:
      cast[T](s.unstore64())
    else:
      when defined(nimony):
        failCbor(CborInvalidArgError, "unsupported CBOR number size")
      else:
        {.error: "unsupported size: " & $(sizeof(T)).}


when defined(nimony) or (not defined(js) and not defined(nimscript)):
  proc writeCborData(s: Stream, buffer: pointer, count: int) {.nimcall, canRaise, tags: [WriteIOEffect].} =
    if count <= 0: return
    when defined(nimony):
      if s == nil: raise IOError
    let stream = CborStream(s)
    let pos = stream.getPosition()
    when defined(nimony):
      if count > high(int) - pos: raise OutOfMemError
    let past = pos + count
    when defined(nimony):
      # beginStore sets the string length, including on an overwrite after a seek.
      let dest = beginStore(stream.data, max(stream.data.len, past), pos)
      if dest == nil: raise OutOfMemError
      copyMem(dest, buffer, count)
      endStore(stream.data)
    else:
      # An input string may point at a read-only literal on Nim 2.
      if past > stream.data.len: stream.data.setLen(past)
      else: prepareMutation(stream.data)
      copyMem(addr stream.data[pos], buffer, count)
    stream.setPosition(past)

proc init*(x: typedesc[CborStream], data: sink string, encodingMode = defaultCborEncodingMode): CborStream =
  ## Initialize a CborStream backed by the provided string buffer.
  result = CborStream(data: data)
  let ss = newStringStream()
  result.closeImpl = ss.closeImpl
  result.atEndImpl = ss.atEndImpl
  result.setPositionImpl = ss.setPositionImpl
  result.getPositionImpl = ss.getPositionImpl
  result.readDataStrImpl = ss.readDataStrImpl
  when defined(nimony):
    result.readDataImpl = ss.readDataImpl
    result.peekDataImpl = ss.peekDataImpl
    result.writeDataImpl = writeCborData
  else:
    when nimvm:
      discard
    else:
      result.readDataImpl = ss.readDataImpl
      result.peekDataImpl = ss.peekDataImpl
      when not defined(js) and not defined(nimscript):
        if result.data.len > 0: result.writeDataImpl = writeCborData
        else: result.writeDataImpl = ss.writeDataImpl
      else:
        result.writeDataImpl = ss.writeDataImpl
  result.encodingMode = {}

proc init*(x: typedesc[CborStream], cap: int = 0): CborStream =
  ## Initialize a CborStream with capacity.
  result = init(x, newStringOfCap(cap))

proc readExactStr*(s: Stream, length: int, str: var string) {.cborRaises.} =
  ## Reads exactly length bytes from a stream.
  when defined(nimony):
    if length < 0:
      failCbor(CborInvalidArgError, "negative CBOR string length")
  s.checkRemaining(length)
  when defined(nimony):
    # readDataStr synchronizes Nimony's cached prefix after writing heap strings.
    str.setLen(length)
    if length > 0 and cborIO(s.readDataStr(str, 0 ..< length)) != length:
      failCbor(CborEndOfBufferError, "truncated CBOR string")
  else:
    readStr(s, length, str)
    if str.len != length:
      raise newException(IOError, "string len mismatch")

proc readExactStr*(s: Stream, length: int): string {.cborRaises.} =
  result = ""
  s.readExactStr(length, result)

proc encodingMode*(s: CborStream): var set[EncodingMode] =
  s.encodingMode

when defined(nimony):
  proc `encodingMode=`*(s: CborStream, mode: set[EncodingMode]) =
    s.encodingMode = mode
