# Nim 2 infers effects. canRaise mirrors the Nimony compat2 pragma for
# standard stream callbacks, while the public codec raises typed CBOR errors.
when defined(nimony):
  {.pragma: canRaise, raises.}
  {.pragma: cborRaises, raises: CborException.}
  {.pragma: cborTemplate, untyped.}
else:
  {.pragma: canRaise.}
  {.pragma: cborRaises.}
  {.pragma: cborTemplate.}
