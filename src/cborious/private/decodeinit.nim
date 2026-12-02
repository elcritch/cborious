include ../effects

# A non-null Nimony reference must be allocated before decoding its pointee.
when defined(nimony):
  type ManagedRef = (ref)

  template requiresReferent*[T](t: typedesc[T]): bool {.untyped.} =
    when T is ManagedRef:
      # Ref types accept nilability conversions. seq's invariant element type
      # distinguishes the exact destination type declared by the caller.
      not (seq[T] is seq[nil T])
    else:
      false
else:
  template requiresReferent*(T: typedesc): bool = false

template decodeInitialValue*[T](t: typedesc[T]): T {.cborTemplate.} =
  when requiresReferent(T):
    block:
      var referent: T
      new(referent)
      referent
  else:
    default(T)
