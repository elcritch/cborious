import cborious
import std/[hashes, tables]

when defined(nimony):
  import std/[assertions, syncio]

  template checkCase(name: string, body: untyped) {.untyped.} =
    block:
      proc runCase() {.raises: CborException.} = body
      try:
        runCase()
        echo "[OK] ", name
      except CborException as error:
        quit name & ": " & error.msg, 1

  template expectCodecError(kind, body: untyped) {.untyped.} =
    block:
      var caught = false
      try:
        body
      except kind as error:
        assert error.msg.len > 0
        caught = true
      assert caught
else:
  import std/unittest

  template checkCase(name: string, body: untyped) =
    test name:
      body

  template expectCodecError(kind, body: untyped) =
    expect kind:
      body

type
  WindowPlacement = object
    window: uint64
    x, y: int
    width, height: int

  WindowMetadata = object
    appId: string
    providerIdentifier: string

  WindowInventory = object
    version: uint32
    windows: seq[WindowMetadata]

type Node = ref object
  value: int
when defined(nimony):
  type MaybeNode = nil Node
else:
  type MaybeNode = Node
type Box = object
  child: MaybeNode

let placement = WindowPlacement(window: 23, x: -1, y: 1, width: 640, height: 480)
const placementBytes = "\x85\x17\x20\x01\x19\x02\x80\x19\x01\xe0"

checkCase "shortest integer encodings and signed boundaries":
  assert toCbor(23'u64) == "\x17"
  assert toCbor(24'u64) == "\x18\x18"
  assert toCbor(256'u64) == "\x19\x01\x00"
  assert toCbor(65_536'u64) == "\x1a\x00\x01\x00\x00"
  assert toCbor(4_294_967_296'u64) == "\x1b\x00\x00\x00\x01\x00\x00\x00\x00"
  assert toCbor(-24'i64) == "\x37"
  assert toCbor(-25'i64) == "\x38\x18"
  let encodedMin = "\x3b\x7f\xff\xff\xff\xff\xff\xff\xff"
  assert toCbor(low(int64)) == encodedMin
  assert fromCbor(encodedMin, int64) == low(int64)
  assert fromCbor("\x1b\xff\xff\xff\xff\xff\xff\xff\xff", uint64) == high(uint64)
  assert fromCbor("\x18\x00", int) == 0
  expectCodecError CborOverflowError:
    discard fromCbor("\x19\x01\x00", uint8)
  expectCodecError CborOverflowError:
    discard fromCbor("\x3b\x80\x00\x00\x00\x00\x00\x00\x00", int64)

checkCase "text, byte strings, booleans and definite and indefinite sequences":
  assert toCbor("café\0") == "\x66caf\xc3\xa9\0"
  assert fromCbor("\x66caf\xc3\xa9\0", string) == "café\0"
  assert toCbor(@[0'u8, 255]) == "\x42\x00\xff"
  assert fromCbor("\x42\x00\xff", seq[byte]) == @[0'u8, 255]
  assert toCbor(false) == "\xf4"
  assert toCbor(true) == "\xf5"
  assert fromCbor("\xf5", bool)
  assert toCbor(@[0, -1, 24]) == "\x83\x00\x20\x18\x18"
  assert fromCbor("\x9f\x00\x20\x18\x18\xff", seq[int]) == @[0, -1, 24]
  assert toCbor(default(seq[int])) == "\x80"
  assert fromCbor("\x80", seq[int]).len == 0

checkCase "public round-trip and canonical object array and map bytes":
  assert toCbor(placement) == placementBytes
  assert fromCbor(placementBytes, WindowPlacement) == placement
  var destination = default(WindowPlacement)
  fromCbor(placementBytes, destination)
  assert destination == placement
  let canonical = "\xa5\x61x\x20\x61y\x01\x65width\x19\x02\x80" &
    "\x66height\x19\x01\xe0\x66window\x17"
  assert toCbor(placement, {CborObjToMap, CborCanonical}) == canonical
  assert fromCbor(canonical, WindowPlacement) == placement
  assert toCbor(@[placement]) == "\x81" & placementBytes
  assert fromCbor("\x81" & placementBytes, seq[WindowPlacement]) == @[placement]

checkCase "heap strings retain equality and hashing in nested canonical objects":
  let app = "org.codeberg.dnkl.foot"
  let bytes = "\x76org.codeberg.dnkl.foot"
  let decodedApp = fromCbor(bytes, string)
  assert decodedApp == app
  assert hash(decodedApp) == hash(app)
  assert toCbor(decodedApp) == bytes
  let inventory = WindowInventory(version: 1, windows: @[
    WindowMetadata(appId: app, providerIdentifier: "acme.display.integration"),
  ])
  let encoding = toCbor(inventory, {CborObjToMap, CborCanonical})
  let expected = "\xa2\x67version\x01\x67windows\x81\xa2\x65appId" & bytes &
    "\x72providerIdentifier\x78\x18acme.display.integration"
  assert encoding == expected
  assert fromCbor(encoding, WindowInventory) == inventory

checkCase "streaming preserves boundaries between successive values":
  let stream = CborStream.init()
  stream.pack(placement)
  stream.pack(true)
  assert stream.data == placementBytes & "\xf5"
  when defined(nimony):
    try:
      stream.setPosition(0)
    except ErrorCode as error:
      quit $error, 1
  else:
    stream.setPosition(0)
  assert stream.unpack(WindowPlacement) == placement
  var flag = false
  stream.unpack(flag)
  assert flag

checkCase "seeking and overwriting preserves the following messages":
  let s = CborStream.init()
  s.pack(true)
  s.pack("a heap-backed string with a long suffix")
  let original = s.data
  cborIO(s.setPosition(0))
  s.pack(false)
  let afterBool = cborIO(s.getPosition())
  assert afterBool == 1
  assert s.data == "\xf4" & original[1 .. ^1]
  assert original[0] == '\xf5'
  assert s.unpack(string) == "a heap-backed string with a long suffix"

  # Overwrite in the middle and extend past the old end in the same write.
  let short = CborStream.init("abcd")
  cborIO(short.setPosition(1))
  cborIO(short.write("XY"))
  assert short.data == "aXYd"
  cborIO(short.write("123"))
  assert short.data == "aXY123"
  let afterWrite = cborIO(short.getPosition())
  assert afterWrite == 6

checkCase "reference objects round-trip, retain aliases and accept nullable fields":
  let n = Node(value: 13)
  assert toCbor(n) == "\x81\x0d"
  assert fromCbor("\x81\x0d", Node).value == 13
  var child: MaybeNode = nil
  assert toCbor(child) == "\xf6"
  fromCbor("\x81\x0d", child)
  let alias = child
  fromCbor("\x81\x0e", child)
  assert alias != nil and alias.value == 14
  fromCbor("\xf6", child)
  assert child == nil
  assert fromCbor("\xf7", MaybeNode) == nil
  let nested = fromCbor(toCbor(Box(child: n)), Box).child
  assert nested != nil and nested.value == 13
  for bytes in ["\x81\x81\x0d", "\x9f\x81\x0d\xff"]:
    let nodes = fromCbor(bytes, seq[Node])
    assert nodes.len == 1 and nodes[0].value == 13
  let byName = fromCbor("\xa1\x61n\x81\x0d", Table[string, Node])
  assert byName.hasKey("n") and byName.getOrDefault("n", Node(value: 0)).value == 13
  when defined(nimony):
    var destination = Node(value: 17)
    for bytes in ["\xf6", "\xf7"]:
      expectCodecError CborInvalidHeaderError:
        fromCbor(bytes, destination)
      assert destination.value == 17
      expectCodecError CborInvalidHeaderError:
        discard fromCbor(bytes, Node)

checkCase "container sizes are checked before narrowing, including skipped fields":
  # One past the largest signed 64-bit length, also out of range on 32-bit.
  const large = "\x80\x00\x00\x00\x00\x00\x00\x00"
  for header in ["\x9b", "\xbb"]:
    expectCodecError CborOverflowError:
      discard fromCbor(header & large, WindowPlacement)
  expectCodecError CborOverflowError:
    discard fromCbor("\xbb" & large, Table[string, int])
  expectCodecError CborOverflowError:
    discard fromCbor("\x9b" & large, set[uint8])
  for header in ["\x9b", "\xbb", "\x5b", "\x7b", "\x5f\x5b", "\x7f\x7b"]:
    expectCodecError CborOverflowError:
      discard fromCbor("\xa1\x61z" & header & large, WindowPlacement)

checkCase "a caller can recover from a codec error and continue reading":
  let stream = CborStream.init("\x00\xf5")
  expectCodecError CborInvalidHeaderError:
    discard stream.unpack(bool)
  assert stream.unpack(bool)

checkCase "malformed items report decoder errors":
  expectCodecError CborInvalidHeaderError:
    discard fromCbor("\x00", bool)
  expectCodecError CborInvalidHeaderError:
    discard fromCbor("\x1c", int)
  expectCodecError CborInvalidHeaderError:
    discard fromCbor("\x81\x00", WindowPlacement)
  expectCodecError CborOverflowError:
    discard fromCbor("\x9b\xff\xff\xff\xff\xff\xff\xff\xff", seq[int])

when defined(nimony):
  checkCase "truncated input reports a CBOR end-of-buffer error":
    for input in ["", "\x18", "\x19\x01", "\x1a\x00", "\x1b\x00"]:
      expectCodecError CborEndOfBufferError:
        discard fromCbor(input, uint64)
    expectCodecError CborEndOfBufferError:
      discard fromCbor("\x64ab", string)
    expectCodecError CborEndOfBufferError:
      discard fromCbor("\x9f\x01", seq[int])
    expectCodecError CborEndOfBufferError:
      discard fromCbor("\x9a\xff\xff\xff\xff", seq[int])
    expectCodecError CborEndOfBufferError:
      discard fromCbor(placementBytes[0 .. ^2], WindowPlacement)
