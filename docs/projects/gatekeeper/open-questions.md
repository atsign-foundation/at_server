# Gatekeeper: open questions

A question moves to [decisions.md](decisions.md) once it is settled. The Q
numbers there name the questions those rulings answered.

## Next

The spec ([features/](features/)) and the [design](design.md) are agreed; a
later amendment is recorded in the ruling it changes. The implementation is
being built on trunk as a series of pull requests.

Still undecided:

- whether a notification the atServer drops on arrival, such as one whose key
  is not a well-formed atKey or is in a reserved namespace, counts toward D7's
  window;
- whether an admission can be narrowed by key name (D34).
