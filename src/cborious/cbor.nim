import ./types
import ./private/decodeinit
include ./effects
import ./stream
import std/tables
import std/algorithm
import std/math
import std/typetraits
when not defined(nimony):
  import std/enumutils

import ./utils

# ---- CBOR core encode/decode (ints, bools) ----

template writeInitial*(s: Stream, major: CborMajor, ai: uint8) =
  cborIO(s.write(char(((uint8(major) shl 5) or (ai and 0x1f)))))

# Encode unsigned integer (major type 0)
proc cborPackInt*(s: Stream, v: uint64, maj: CborMajor) {.cborRaises.} =
  if v <= 23'u64:
    s.writeInitial(maj, uint8(v))
  elif v <= 0xff'u64:
    s.writeInitial(maj, 24'u8)
    cborIO(s.write(char(uint8(v))))
  elif v <= 0xffff'u64:
    s.writeInitial(maj, 25'u8)
    s.store16(uint16(v))
  elif v <= 0xffff_ffff'u64:
    s.writeInitial(maj, 26'u8)
    s.store32(uint32(v))
  else:
    s.writeInitial(maj, 27'u8)
    s.store64(v)

# Public cborPack overloads
proc cborPack*(s: Stream, val: bool) {.cborRaises.} =
  writeInitial(s, CborMajor.Simple, uint8(val) + 20'u8)

proc cborPackNull*(s: Stream) {.cborRaises.} =
  ## Pack CBOR null (simple value 22).
  writeInitial(s, CborMajor.Simple, 22'u8)

proc cborPackUndefined*(s: Stream) {.cborRaises.} =
  ## Pack CBOR undefined (simple value 23).
  writeInitial(s, CborMajor.Simple, 23'u8)

proc cborPack*(s: Stream, val: uint64) {.cborRaises.} = cborPackInt(s, val, CborMajor.Unsigned)
proc cborPack*(s: Stream, val: uint32) {.cborRaises.} = cborPackInt(s, uint64(val), CborMajor.Unsigned)
proc cborPack*(s: Stream, val: uint16) {.cborRaises.} = cborPackInt(s, uint64(val), CborMajor.Unsigned)
proc cborPack*(s: Stream, val: uint8)  {.cborRaises.} = cborPackInt(s, uint64(val), CborMajor.Unsigned)
when not defined(nimony):
  proc cborPack*(s: Stream, val: uint)   {.cborRaises.} = cborPackInt(s, uint64(val), CborMajor.Unsigned)

proc cborPack*(s: Stream, val: int64) {.cborRaises.} =
  if val >= 0:
    cborPackInt(s, uint64(val), CborMajor.Unsigned)
  else:
    cborPackInt(s, uint64(-1'i64 - val), CborMajor.Negative)

proc cborPack*(s: Stream, val: int32) {.cborRaises.} = cborPack(s, int64(val))
proc cborPack*(s: Stream, val: int16) {.cborRaises.} = cborPack(s, int64(val))
proc cborPack*(s: Stream, val: int8)  {.cborRaises.} = cborPack(s, int64(val))
when not defined(nimony):
  proc cborPack*(s: Stream, val: int)   {.cborRaises.} = cborPack(s, int64(val))


# ---- Floats (major type 7, AI 26/27) ----

template writeFloatHeader(s: Stream, ai: uint8) =
  ## Writes the initial byte for a floating-point number.
  s.writeInitial(CborMajor.Simple, ai)

proc cborPack*(s: Stream, val: float32) {.cborRaises.} =
  ## Encode using minimal-size canonical: try half, else single.
  if isNaN(val):
    s.writeFloatHeader(25'u8)
    s.store16(0x7e00'u16)
    return
  if val == Inf or val == -Inf:
    s.writeFloatHeader(25'u8)
    s.store16(if val == -Inf: 0xfc00'u16 else: 0x7c00'u16)
    return
  let h = float32ToHalfBits(val)
  let back = halfToFloat32(h)
  if back == val:
    s.writeFloatHeader(25'u8)
    s.store16(h)
  else:
    s.writeFloatHeader(26'u8)
    s.store32(cast[uint32](val))

proc cborPack*(s: Stream, val: float64) {.cborRaises.} =
  ## Encode using minimal-size canonical: try half, then single, else double.
  if isNaN(val):
    s.writeFloatHeader(25'u8)
    s.store16(0x7e00'u16)
    return
  if val == Inf or val == -Inf:
    s.writeFloatHeader(25'u8)
    s.store16(if val == -Inf: 0xfc00'u16 else: 0x7c00'u16)
    return
  let v32 = float32(val)
  if float64(v32) == val:
    let h = float32ToHalfBits(v32)
    if float64(halfToFloat32(h)) == val:
      s.writeFloatHeader(25'u8)
      s.store16(h)
    else:
      s.writeFloatHeader(26'u8)
      s.store32(cast[uint32](v32))
  else:
    s.writeFloatHeader(27'u8)
    s.store64(cast[uint64](val))



# ---- Decoding ----

proc readInitial*(s: Stream): tuple[major: CborMajor, ai: uint8] {.cborRaises.} =
  let b = uint8(ord(s.readExactChar()))
  result = (CborMajor(b shr 5), b and 0x1f)

proc readAddInfo*(s: Stream, ai: uint8): uint64 {.cborRaises.} =
  ## Decode the additional info for integers (0..27), return value.
  if ai < 24'u8:
    result = uint64(ai)
  elif ai == 24'u8:
    result = uint64(uint8(s.readExactChar()))
  elif ai == 25'u8:
    result = uint64(s.unstore16())
  elif ai == 26'u8:
    result = uint64(s.unstore32())
  elif ai == 27'u8:
    result = s.unstore64()
  else:
    failCbor(CborInvalidHeaderError, "invalid integer additional info")

proc readLength*(s: Stream, ai: uint8): int {.inline, cborRaises.} =
  let length = s.readAddInfo(ai)
  if length > uint64(high(int)):
    failCbor(CborOverflowError, "CBOR length does not fit int")
  int(length)

proc readInitialSkippingTags*(s: Stream): tuple[major: CborMajor, ai: uint8] {.cborRaises.} =
  ## Reads the next initial byte, skipping one or more leading tag items.
  while true:
    let (m, ai) = s.readInitial()
    if m != CborMajor.Tag:
      return (m, ai)
    discard s.readAddInfo(ai)

proc cborUnpack*(s: Stream, val: var bool) {.cborRaises.} =
  let (major, ai) = s.readInitialSkippingTags()
  if major != CborMajor.Simple:
    failCbor(CborInvalidHeaderError, "expected simple value")
  case ai
  of 20'u8: val = false
  of 21'u8: val = true
  else:
    failCbor(CborInvalidHeaderError, "expected CBOR bool")

proc cborUnpack*(s: Stream, val: var uint64) {.cborRaises.} =
  let (major, ai) = s.readInitialSkippingTags()
  if major != CborMajor.Unsigned:
    failCbor(CborInvalidHeaderError, "expected unsigned integer")
  val = s.readAddInfo(ai)

proc cborUnpack*(s: Stream, val: var int64) {.cborRaises.} =
  let (major, ai) = s.readInitialSkippingTags()
  case major
  of CborMajor.Unsigned:
    let u = s.readAddInfo(ai)
    if u > uint64(high(int64)):
      failCbor(CborOverflowError, "uint does not fit int64")
    val = int64(u)
  of CborMajor.Negative:
    let n = s.readAddInfo(ai)
    if n > uint64(high(int64)):
      failCbor(CborOverflowError, "negative integer overflow")
    val = -1'i64 - int64(n)
  else:
    failCbor(CborInvalidHeaderError, "expected integer (major 0 or 1)")

proc cborUnpack*(s: Stream, val: var int32) {.cborRaises.} =
  var x = default(int64)
  s.cborUnpack(x)
  if x < low(int32) or x > high(int32):
    failCbor(CborOverflowError, "int32 overflow")
  val = int32(x)

proc cborUnpack*(s: Stream, val: var int16) {.cborRaises.} =
  var x = default(int64)
  s.cborUnpack(x)
  if x < low(int16) or x > high(int16):
    failCbor(CborOverflowError, "int16 overflow")
  val = int16(x)

proc cborUnpack*(s: Stream, val: var int8) {.cborRaises.} =
  var x = default(int64)
  s.cborUnpack(x)
  if x < low(int8) or x > high(int8):
    failCbor(CborOverflowError, "int8 overflow")
  val = int8(x)

when not defined(nimony):
  proc cborUnpack*(s: Stream, val: var int) {.cborRaises.} =
    when sizeof(int) == 8:
      var x64 = default(int64)
      s.cborUnpack(x64)
      val = int(x64)
    else:
      var x32 = default(int32)
      s.cborUnpack(x32)
      val = int(x32)

# ---- Float decoding ----

 

proc cborUnpack*(s: Stream, val: var float32) {.cborRaises.} =
  let (major, ai) = s.readInitialSkippingTags()
  if major != CborMajor.Simple:
    failCbor(CborInvalidHeaderError, "expected simple/float value")
  case ai
  of 26'u8:
    let bits = s.unstore32()
    val = cast[float32](bits)
  of 27'u8:
    let bits = s.unstore64()
    val = float32(cast[float64](bits))
  of 25'u8:
    let bits = s.unstore16()
    val = halfToFloat32(uint16(bits))
  else:
    failCbor(CborInvalidHeaderError, "expected CBOR float (ai 25/26/27)")

proc cborUnpack*(s: Stream, val: var float64) {.cborRaises.} =
  let (major, ai) = s.readInitialSkippingTags()
  if major != CborMajor.Simple:
    failCbor(CborInvalidHeaderError, "expected simple/float value")
  case ai
  of 27'u8:
    let bits = s.unstore64()
    val = cast[float64](bits)
  of 26'u8:
    let bits = s.unstore32()
    val = float64(cast[float32](bits))
  of 25'u8:
    let bits = s.unstore16()
    val = float64(halfToFloat32(uint16(bits)))
  else:
    failCbor(CborInvalidHeaderError, "expected CBOR float (ai 25/26/27)")


proc cborUnpack*(s: Stream, val: var uint32) {.cborRaises.} =
  var x = default(uint64)
  s.cborUnpack(x)
  if x > uint64(high(uint32)):
    failCbor(CborOverflowError, "uint32 overflow")
  val = uint32(x)

proc cborUnpack*(s: Stream, val: var uint16) {.cborRaises.} =
  var x = default(uint64)
  s.cborUnpack(x)
  if x > uint64(high(uint16)):
    failCbor(CborOverflowError, "uint16 overflow")
  val = uint16(x)

proc cborUnpack*(s: Stream, val: var uint8) {.cborRaises.} =
  var x = default(uint64)
  s.cborUnpack(x)
  if x > uint64(high(uint8)):
    failCbor(CborOverflowError, "uint8 overflow")
  val = uint8(x)

when not defined(nimony):
  proc cborUnpack*(s: Stream, val: var uint) {.cborRaises.} =
    when sizeof(uint) == 8:
      var x64 = default(uint64)
      s.cborUnpack(x64)
      val = uint(x64)
    else:
      var x32 = default(uint32)
      s.cborUnpack(x32)
      val = uint(x32)


# ---- Binary (byte string), Text (UTF-8 string), and Arrays ----

proc packLen(s: Stream, len: int, maj: CborMajor) {.inline, cborRaises.} =
  if len < 0: failCbor(CborInvalidArgError, "negative length")
  cborPackInt(s, uint64(len), maj)

# Binary (major type 2): seq/array of uint8
proc cborPack*(s: Stream, val: openArray[uint8]) {.cborRaises.} =
  s.packLen(val.len, CborMajor.Binary)
  if val.len > 0:
    var i = 0
    while i < val.len:
      cborIO(s.write(char(val[i])))
      inc i

proc cborPack*(s: Stream, val: seq[uint8]) {.cborRaises.} = s.cborPack(val.toOpenArray(0, val.high))

# Text string (major type 3)
proc cborPack*(s: Stream, val: string) {.cborRaises.} =
  # Strings in Nim are not typically nil in practice; encode length 0 as empty string.
  s.packLen(val.len, CborMajor.String)
  if val.len > 0:
    for ch in val:
      cborIO(s.write(ch))

# Array (major type 4)
proc cborPack*[T](s: Stream, val: openArray[T]) {.cborRaises, cborTemplate.} =
  s.packLen(val.len, CborMajor.Array)
  for it in val:
    s.cborPack(it)

proc cborPack*[T](s: Stream, val: seq[T]) {.cborRaises, cborTemplate.} = s.cborPack(val.toOpenArray(0, val.high))

# ---- Tags (major type 6) generic helpers ----

proc cborPackTag*(s: Stream, tag: CborTag) {.cborRaises.} =
  ## Writes a CBOR tag header with the given tag value.
  cborPackInt(s, tag.uint64, CborMajor.Tag)

proc cborPackSelfDescribe*(s: Stream) {.cborRaises.} =
  ## Writes the RFC 8949 §3.4.6 Self-Described CBOR tag (0xD9D9F7).
  cborPackTag(s, CborTag(SelfDescribeTagId))


# Map (major type 5)
proc cborPack*[K, V](s: Stream, val: Table[K, V]) {.cborRaises, cborTemplate.} =
  # Canonical only when using CborStream and canonicalMode is enabled
  if s of CborStream and CborStream(s).encodingMode().contains(CborCanonical):
    type EncodedItem = tuple[keyEnc: string, k: K, v: V]
    var items: seq[EncodedItem] = @[]
    items.setLen(0)
    for k, v in val.pairs:
      var ks = CborStream.init()
      ks.cborPack(k)
      items.add((move ks.data, k, v))
    items.sort(proc(a, b: EncodedItem): int = cmp(a.keyEnc, b.keyEnc))
    s.packLen(items.len, CborMajor.Map)
    for it in items:
      for ch in it.keyEnc: cborIO(s.write(ch))
      s.cborPack(it.v)
  else:
    s.packLen(val.len, CborMajor.Map)
    for k, v in val.pairs:
      s.cborPack(k)
      s.cborPack(v)

proc cborPack*[K, V](s: Stream, val: OrderedTable[K, V]) {.cborRaises, cborTemplate.} =
  if s of CborStream and CborStream(s).encodingMode().contains(CborCanonical):
    type EncodedItem = tuple[keyEnc: string, k: K, v: V]
    var items: seq[EncodedItem] = @[]
    items.setLen(0)
    for k, v in val.pairs:
      var ks = CborStream.init()
      ks.cborPack(k)
      items.add((move ks.data, k, v))
    items.sort(proc(a, b: EncodedItem): int = cmp(a.keyEnc, b.keyEnc))
    s.packLen(items.len, CborMajor.Map)
    for it in items:
      for ch in it.keyEnc: cborIO(s.write(ch))
      s.cborPack(it.v)
  else:
    s.packLen(val.len, CborMajor.Map)
    for k, v in val.pairs:
      s.cborPack(k)
      s.cborPack(v)


# ---- Decoding helpers ----

proc readChunk(s: Stream, majExpected: CborMajor, ai: uint8): string {.cborRaises.} =
  ## Reads binary/text data handling definite and indefinite lengths.
  if ai == AiIndef:
    # Indefinite-length: concatenate definite-length chunks until break 0xff
    var acc = ""
    while true:
      let pos = cborIO(s.getPosition())
      let b = s.readExactChar()
      if uint8(ord(b)) == 0xff'u8: # break
        break
      cborIO(s.setPosition(pos))
      let (m2, ai2) = s.readInitial()
      if m2 != majExpected or ai2 == AiIndef:
        failCbor(CborInvalidHeaderError, "invalid chunk in indefinite string")
      let n = s.readLength(ai2)
      let part = s.readExactStr(n)
      acc.add(part)
    return acc
  else:
    let n = s.readLength(ai)
    return s.readExactStr(n)

# ---- Decoding for new types ----

proc cborUnpack*(s: Stream, val: var seq[byte]) {.cborRaises.} =
  let (major, ai) = s.readInitialSkippingTags()
  if major == CborMajor.Simple and (ai == 22'u8 or ai == 23'u8):
    # null or undefined -> nil sequence
    when compiles(isNil(val)):
      val = nil
      return
    else:
      # Fall back to empty when nil is not supported on target
      val.setLen(0)
      return
  if major != CborMajor.Binary:
    failCbor(CborInvalidHeaderError, "expected binary string")
  let data = s.readChunk(CborMajor.Binary, ai)
  val.setLen(data.len)
  var i = 0
  for ch in data:
    val[i] = uint8(ord(ch))
    inc i

proc cborUnpack*(s: Stream, val: var string) {.cborRaises.} =
  let (major, ai) = s.readInitialSkippingTags()
  if major == CborMajor.Simple and (ai == 22'u8 or ai == 23'u8):
    # Treat null/undefined string as empty string (no nil string type)
    val.setLen(0)
    return
  if major != CborMajor.String:
    failCbor(CborInvalidHeaderError, "expected text string")
  val = s.readChunk(CborMajor.String, ai)

proc cborUnpack*[T](s: Stream, val: var seq[T]) {.cborRaises, cborTemplate.} =
  let (major, ai) = s.readInitialSkippingTags()
  if major == CborMajor.Simple and (ai == 22'u8 or ai == 23'u8):
    # null or undefined -> nil sequence
    when compiles(isNil(val)):
      val = nil
      return
    else:
      val = @[]
      return
  if major != CborMajor.Array:
    failCbor(CborInvalidHeaderError, "expected array")
  if ai == AiIndef:
    # Grow until break
    when defined(nimony): val.shrink(0)
    else: val.setLen(0)
    while true:
      let pos = cborIO(s.getPosition())
      let b = s.readExactChar()
      if uint8(ord(b)) == 0xff'u8: break
      cborIO(s.setPosition(pos))
      var item = decodeInitialValue(T)
      s.cborUnpack(item)
      val.add(item)
  else:
    let n = s.readLength(ai)
    s.checkRemaining(n)
    when requiresReferent(T):
      val.shrink(min(val.len, n))
      while val.len < n: val.add(decodeInitialValue(T))
    else:
      val.setLen(n)
    var i = 0
    while i < n:
      s.cborUnpack(val[i])
      inc i

proc unpackMap[K, V; M: Table[K, V] | OrderedTable[K, V]](
    s: Stream, val: var M
) {.cborRaises, cborTemplate.} =
  let (major, ai) = s.readInitialSkippingTags()
  if major == CborMajor.Simple and (ai == 22'u8 or ai == 23'u8):
    # CBOR null/undefined -> treat as empty map
    val.clear()
    return
  if major != CborMajor.Map:
    failCbor(CborInvalidHeaderError, "expected map")
  val.clear()
  if ai == AiIndef:
    while true:
      let pos = cborIO(s.getPosition())
      let b = s.readExactChar()
      if uint8(ord(b)) == 0xff'u8: break
      cborIO(s.setPosition(pos))
      var k = decodeInitialValue(K)
      var v = decodeInitialValue(V)
      s.cborUnpack(k)
      s.cborUnpack(v)
      val[k] = v
  else:
    let n = s.readLength(ai)
    var i = 0
    while i < n:
      var k = decodeInitialValue(K)
      var v = decodeInitialValue(V)
      s.cborUnpack(k)
      s.cborUnpack(v)
      val[k] = v
      inc i

proc cborUnpackImpl*[K, V](s: Stream, val: var Table[K, V]) {.cborRaises, cborTemplate.} =
  unpackMap[K, V, typeof(val)](s, val)

proc cborUnpackImpl*[K, V](s: Stream, val: var OrderedTable[K, V]) {.cborRaises, cborTemplate.} =
  unpackMap[K, V, typeof(val)](s, val)

proc cborUnpack*[K, V](s: Stream, val: var Table[K, V]) {.cborRaises, cborTemplate.} =
  s.cborUnpackImpl(val)

proc cborUnpack*[K, V](s: Stream, val: var OrderedTable[K, V]) {.cborRaises, cborTemplate.} =
  s.cborUnpackImpl(val)


# ---- Skipping values (like msgpack4nim's skipCborMsg) ----

proc skipIndefChunks(s: Stream, majExpected: CborMajor) {.cborRaises.} =
  ## Skip chunks of an indefinite-length byte/text string until break (0xff).
  while true:
    let pos = cborIO(s.getPosition())
    let b = s.readExactChar()
    if uint8(ord(b)) == 0xff'u8:
      break
    cborIO(s.setPosition(pos))
    let (m2, ai2) = s.readInitial()
    if m2 != majExpected or ai2 == AiIndef:
      failCbor(CborInvalidHeaderError, "invalid chunk in indefinite item")
    let n = s.readLength(ai2)
    discard s.readExactStr(n)

proc skipCborMsg*(s: Stream) {.cborRaises.} =
  ## Skips over the next CBOR item, including nested arrays/maps and tags.
  let (major, ai) = s.readInitial()
  case major
  of CborMajor.Unsigned, CborMajor.Negative:
    discard s.readAddInfo(ai)
  of CborMajor.Binary, CborMajor.String:
    if ai == AiIndef:
      s.skipIndefChunks(major)
    else:
      let n = s.readLength(ai)
      discard s.readExactStr(n)
  of CborMajor.Array:
    if ai == AiIndef:
      while true:
        let pos = cborIO(s.getPosition())
        let b = s.readExactChar()
        if uint8(ord(b)) == 0xff'u8: break
        cborIO(s.setPosition(pos))
        s.skipCborMsg()
    else:
      let n = s.readLength(ai)
      var i = 0
      while i < n:
        s.skipCborMsg()
        inc i
  of CborMajor.Map:
    if ai == AiIndef:
      while true:
        let pos = cborIO(s.getPosition())
        let b = s.readExactChar()
        if uint8(ord(b)) == 0xff'u8: break
        cborIO(s.setPosition(pos))
        s.skipCborMsg() # key
        s.skipCborMsg() # value
    else:
      let n = s.readLength(ai)
      var i = 0
      while i < n:
        s.skipCborMsg() # key
        s.skipCborMsg() # value
        inc i
  of CborMajor.Tag:
    discard s.readAddInfo(ai) # tag value
    s.skipCborMsg()              # skip tagged item
  of CborMajor.Simple:
    case ai
    of 24'u8: discard s.readExactChar()
    of 25'u8: discard s.unstore16()
    of 26'u8: discard s.unstore32()
    of 27'u8: discard s.unstore64()
    of AiIndef:
      failCbor(CborInvalidHeaderError, "unexpected break code outside indefinite")
    else:
      discard


# ---- Enums ----

when defined(nimony):
  type EnumOrdinal = int64
else:
  type EnumOrdinal = SomeInteger
  {.warning[HoleEnumConv]:off.}

proc toEnum*[T: enum](val: EnumOrdinal): T {.cborTemplate.} =
  T(val)

proc allEnumValues*[T: enum](): set[T] {.cborTemplate.} =
  result = {}
  when defined(nimony):
    for value in T.low .. T.high:
      result.incl(value)
  else:
    for value in T.items():
      result.incl(value)

proc toEnumChecked*[T: enum](val: EnumOrdinal): T {.cborRaises, cborTemplate.} =
  result = T(val)
  when not defined(nimony):
    when T is HoleyEnum:
      const anyVal = allEnumValues[T]()
      if result notin anyVal:
        failCbor(CborInvalidArgError, "invalid enum value: " & $val)

when not defined(nimony):
  {.warning[HoleEnumConv]:on.}

proc cborPack*[T: enum](s: Stream, val: T) {.cborRaises, cborTemplate.} =
  ## Pack Nim enums; optionally as string when CborEnumAsString is enabled.
  if s of CborStream and CborEnumAsString in CborStream(s).encodingMode:
    s.cborPack($val)
  else:
    s.cborPack(int64(ord(val)))

proc cborUnpack*[T: enum](s: Stream, val: var T) {.cborRaises, cborTemplate.} =
  ## Unpack a Nim enum from either integer (ordinal) or text (name).
  let (major, ai) = s.readInitialSkippingTags()
  case major
  of CborMajor.String:
    var name = default(string)
    # We've already consumed the initial, so read the rest of the string
    # by delegating to readChunk.
    name = s.readChunk(CborMajor.String, ai)
    var found = false
    var i = int(ord(low(T)))
    let hi = int(ord(high(T)))
    while i <= hi:
      let e =
        if s of CborStream and CborStream(s).encodingMode().contains(CborCheckHoleyEnums):
          toEnumChecked[T](i)
        else:
          toEnum[T](i)
      if $e == name:
        val = e
        found = true
        break
      inc i
    if not found:
      failCbor(CborInvalidHeaderError, "unknown enum name: " & name)
  of CborMajor.Unsigned, CborMajor.Negative:
    var tmp = default(int64)
    # Re-interpret the current major/ai as integer additional info
    # We already consumed the initial byte above, so read the add-info value.
    block:
      var n = s.readAddInfo(ai)
      if major == CborMajor.Negative:
        if n == uint64(high(uint64)):
          failCbor(CborOverflowError, "negative integer overflow")
        tmp = - (int64(n) + 1'i64)
      else:
        tmp = int64(n)
    val = if s of CborStream and CborStream(s).encodingMode().contains(CborCheckHoleyEnums):
          toEnumChecked[T](tmp)
        else:
          toEnum[T](tmp)
  else:
    failCbor(CborInvalidHeaderError, "expected enum encoded as int or string")


# ---- Sets ----

proc cborPack*[T](s: Stream, val: set[T]) {.cborRaises, cborTemplate.} =
  ## Encode Nim sets as CBOR arrays of elements in ascending order.
  let count = val.card()
  s.packLen(count, CborMajor.Array)
  for x in items(val):
    if x in val:
      s.cborPack(x)

proc cborUnpack*[T](s: Stream, val: var set[T]) {.cborRaises, cborTemplate.} =
  ## Decode a CBOR array into a Nim set by including each element.
  let (major, ai) = s.readInitialSkippingTags()
  if major != CborMajor.Array:
    failCbor(CborInvalidHeaderError, "expected array for set")
  val = {} # clear
  if ai == AiIndef:
    while true:
      let pos = cborIO(s.getPosition())
      let b = s.readExactChar()
      if uint8(ord(b)) == 0xff'u8: break
      cborIO(s.setPosition(pos))
      var x = default(T)
      s.cborUnpack(x)
      val.incl(x)
  else:
    let n = s.readLength(ai)
    var i = 0
    while i < n:
      var x = default(T)
      s.cborUnpack(x)
      val.incl(x)
      inc i
