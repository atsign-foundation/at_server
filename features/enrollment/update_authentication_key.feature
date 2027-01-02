Feature: An enrollment replaces its own authentication key, and never goes back to a legacy one

  An approved enrollment replaces its client authentication signing key with
  enroll:update, on a connection authenticated as itself, naming the new
  apkamPublicKey, its signingAlgo, and a signature by the new key. A legacy
  key may be replaced by a legacy or a post-quantum one, and a post-quantum
  key only by a post-quantum one. An enrollment holds a legacy key when its
  record's signingAlgo is rsa2048 or ecc_secp256r1, or its record names none;
  a signingAlgo the atServer does not know is verified as rsa2048, so it is
  legacy.

  Races: the stored algorithm is read, compared and replaced in the atSign's
  enrollment-mutation section, which a second enroll:update also takes.
  Replay: the signature names the enrollment, the new key and its algorithm,
  and no challenge. A resent enroll:update is honoured only on a connection
  authenticated as that enrollment, and is then judged like any other: one
  that would move a post-quantum key to a legacy one is refused.
  DoS: the comparison reads one field of a record already read, before any
  signature is verified.
  Forgery: the kind of key held comes from the atServer's record; the kind
  asked for is the one the signature by the new key is verified under.
  Impersonation: only the enrollment itself may send it.

  Scenario Outline: An enrollment may not move from a post-quantum key to a legacy one
    Given an approved enrollment E whose client authentication signing key is ML-DSA-65
    When E sends enroll:update with a new <key> key, signingAlgo <signingAlgo> and a valid apkamPublicKeySignature
    Then it is refused with AT0022: "enroll:update cannot change a post-quantum apkamPublicKey to a legacy one"
    And E's record still holds its ML-DSA-65 key, which authenticates

    Examples:
      | key     | signingAlgo                       |
      | RSA     | rsa2048                           |
      | ECC     | ecc_secp256r1                     |
      | RSA     | a token the atServer does not know |

  Scenario Outline: An enrollment may replace its key with one of the same kind or a stronger kind
    Given an approved enrollment E whose client authentication signing key is <held>
    When E sends enroll:update with a new <new> key and a valid apkamPublicKeySignature
    Then E authenticates with the new key, and not with the old one

    Examples:
      | held    | new     |
      | RSA     | RSA     |
      | RSA     | ML-DSA-65 |
      | ML-DSA-65 | ML-DSA-65 |
