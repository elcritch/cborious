# This is just an example to get you started. A typical library package
# exports the main API in this file. Note that you cannot rename this file
# but you can remove it if you wish.

## Public re-exports and msgpack4nim-style API for CBOR encode/decode
import cborious/[types, stream, cbor, objects]
import cborious/private/decodeinit
include cborious/effects

export stream, types, cbor, objects


proc unpack*[T](s: CborStream, val: var T) {.cborRaises, cborTemplate.} = s.cborUnpack(val)

proc unpack*[T](s: CborStream, val: typedesc[T]): T {.inline, cborRaises, cborTemplate.} =
  result = decodeInitialValue(T)
  unpack(s, result)

# # Generic pack wrapper matching msgpack4nim patterns
proc pack*[T](s: CborStream, val: T) {.cborRaises, cborTemplate.} =
  # Optionally emit a Self-Described CBOR tag at the start.
  if CborSelfDescribe in s.encodingMode:
    s.cborPackSelfDescribe()
  s.cborPack(val)

proc toCbor*[T](val: T, encodingMode: set[EncodingMode] = {CborObjToArray}): string {.cborRaises, cborTemplate.} =
  var s = CborStream.init(sizeof(T))
  s.encodingMode = encodingMode
  s.cborPack(val)
  result = move s.data

proc fromCbor*[T](data: sink string, val: var T, encodingMode = defaultCborEncodingMode) {.cborRaises, cborTemplate.} =
  var s = CborStream.init(data)
  s.encodingMode = encodingMode
  cborIO(s.setPosition(0))
  s.unpack(val)

proc fromCbor*[T](data: sink string, val: typedesc[T], encodingMode = defaultCborEncodingMode): T {.cborRaises, cborTemplate.} =
  var s = CborStream.init(data)
  s.encodingMode = encodingMode
  cborIO(s.setPosition(0))
  result = s.unpack(val)
