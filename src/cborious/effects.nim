# Included where CBOR errors are propagated. Nim 2 infers the effects.
when defined(nimony):
  {.pragma: cborRaises, raises: CborException.}
  {.pragma: cborTemplate, untyped.}
else:
  {.pragma: cborRaises.}
  {.pragma: cborTemplate.}
