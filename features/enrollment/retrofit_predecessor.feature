Feature: A retrofit leaves the enrollment it replaced, and what it approved, where they were

  A retrofit is an enroll:request on a connection authenticated as an
  approved enrollment, the predecessor; an OTP sent with it is not read. It
  exists so that an enrollment with a legacy key can move to a post-quantum
  one without an approver, so the predecessor's own client authentication
  signing key must be a legacy one and the key the request enrols must be a
  post-quantum one. The atServer approves a new enrollment, the successor, on
  the spot, holding exactly the predecessor's grants and expiring no later
  than it. The successor's first authentication changes nothing about the
  predecessor, whether it holds full privilege or not: the predecessor stays
  approved, keeps the enrollments it approved, and may be retrofitted again,
  by each copy of its keyfile in turn. It ends only by enroll:revoke, of it
  or of an enrollment above it by approval, or by its own expiry. A successor
  may not itself be retrofitted.

  An enrollment holds a legacy key when its record's signingAlgo is rsa2048
  or ecc_secp256r1, or its record names none. It is the key the enrollment
  holds now that counts: one moved to a post-quantum key with enroll:update
  may no longer be retrofitted. E1 below holds a legacy key unless a scenario
  says otherwise.

  enroll:revoke does not cross from a predecessor to its successors, nor from
  a successor to its predecessor or its siblings. A lost device is retired by
  revoking its successor and the predecessor, then every successor of that
  predecessor, listed by enroll:list with retrofitPredecessorEnrollmentId,
  whose enrollment id is not in a keyfile the owner still holds; the names
  shown for a successor are whatever its request said. Revoking the
  predecessor also revokes what it approved and stops copies of its keyfile
  that have not yet retrofitted; a fully privileged predecessor can be
  revoked only while another permanent fully privileged enrollment remains,
  unless the connection carries no enrollment id (a CRAM connection that has
  not enrolled).

  Races: a retrofit and a revoke of its predecessor run in the atSign's
  enrollment-mutation section, so a revoke that lands first refuses the
  retrofit and one that lands after it leaves the successor approved. The
  successor's first authentication writes nothing about the predecessor, so
  it has nothing to race. The predecessor's algorithm is read from its stored
  record in that same section, so a connection opened before an enroll:update
  changed the key is judged by the key as it is now.
  Replay: no challenge, nonce or token is added; each successor carries a
  fresh keypair, and a keypair another enrollment holds is refused.
  DoS: a predecessor with a legacy key may have any number of successors, and
  one with a post-quantum key is refused one. Only a connection authenticated
  as the predecessor can ask for one, which already holds the predecessor's
  credential, and enroll:request is rate-limited per connection.
  Forgery: nothing new: grants come from the predecessor's stored record and
  its expiry bounds the successor's; the request can shorten the term and
  names the app and device, nothing else that authorises. Which kind of key a
  predecessor holds is decided by its stored record, never by the request.
  Impersonation: every copy of a legacy predecessor's keyfile, whenever
  obtained, acts as the predecessor and may mint successors until the
  predecessor is revoked, is revoked by cascade from its approver, or
  expires. A successor minted before the predecessor is revoked outlives
  that revoke, as it did before; a revoke of the approver they share takes
  both. A retrofit to a post-quantum key leaves the predecessor's RSA key
  valid until the predecessor is revoked or expires, so the RSA key's
  quantum exposure ends only when its owner retires it. The retirement above
  is the remedy. An enrollment with a post-quantum key is refused a successor.

  Scenario: A scoped predecessor stays approved when its successor first authenticates
    Given an approved enrollment E1 holding "wavi:rw"
    And E1 has retrofitted itself as S
    When S first authenticates with pkam:
    Then E1 is approved, its expiry where it was
    And a new connection authenticates as E1 with pkam:

  Scenario: A connection authenticated as the predecessor keeps working
    Given a connection C authenticated as E1, holding "wavi:rw"
    And E1 has retrofitted itself as S
    When S first authenticates with pkam:, and C then sends llookup of a wavi record
    Then C's llookup is answered

  Scenario: Each copy of a scoped predecessor's keyfile retrofits into its own successor
    Given an approved enrollment E1 holding "sshnp:rw", its keyfile copied to devices A and B
    And A has retrofitted E1 as S1, and S1 has authenticated with pkam:
    When B, authenticated as E1, sends enroll:request with a fresh keypair
    Then the atServer approves a new enrollment S2 that replaces E1
    And E1, S1 and S2 are all approved

  Scenario: A successor may not itself be retrofitted
    Given S1 replaced E1
    When a connection authenticated as S1 sends enroll:request
    Then it is refused: "is itself a replacement, and a replacement may not be replaced without an approver"

  Scenario: The enrollments a predecessor approved stay with it
    Given E1 holds "*:rw" and "__manage:rw", never expires, and approved E3
    And E1 has retrofitted itself as S, which never expires
    When S first authenticates with pkam:
    Then E3's approver is still E1
    And when S revokes E1, E3 is revoked by cascade, as for any approver
    And S is still approved

  Scenario: Revoking a predecessor leaves its successors approved
    Given E1 has been retrofitted as S1 on device A and as S2 on device B
    When the owner revokes E1
    Then E1 is revoked, and S1 and S2 are still approved

  Scenario: Revoking a successor leaves its predecessor and its siblings approved
    Given E1 has been retrofitted as S1 on device A and as S2 on device B
    When the owner revokes S1
    Then S1 is revoked, and E1 and S2 are still approved

  Scenario: An owner restores a predecessor revoked as superseded
    Given E1 was revoked as superseded by an earlier atServer
    When the owner sends enroll:unrevoke for E1
    Then E1 is approved
    And a connection authenticated as E1 may retrofit it into a new successor

  Scenario Outline: An enrollment with a legacy key may be retrofitted
    Given an approved enrollment E1 holding "wavi:rw", its record's signingAlgo <recorded>
    When a connection authenticated as E1 sends enroll:request with a fresh ML-DSA-65 keypair
    Then the atServer approves a new enrollment S that replaces E1, holding "wavi:rw"
    And S authenticates with pkam:

    Examples:
      | recorded      |
      | rsa2048       |
      | ecc_secp256r1 |
      | absent        |

  Scenario: primary, minted from the atSign's legacy pkam key, may be retrofitted
    Given a connection authenticated with a legacy pkam:, carrying primary, whose key is RSA
    When it sends enroll:request with a fresh ML-DSA-65 keypair
    Then the atServer approves a new enrollment that replaces primary, holding "*:rw" and "__manage:rw"

  @impersonation
  Scenario Outline: An enrollment with a post-quantum key may not be retrofitted
    Given an approved enrollment E2 holding "wavi:rw", whose client authentication signing key is ML-DSA-65
    When a connection authenticated as E2 sends enroll:request with a fresh <requested> keypair, <otp>
    Then it is refused with AT0009: "authenticates with a post-quantum key, and only an enrollment with a legacy key may be replaced without an approver"
    And no enrollment is stored
    And E2 is approved, and the connection still answers it

    Examples:
      | requested | otp                 |
      | mldsa65   | and no OTP          |
      | rsa2048   | and no OTP          |
      | mldsa65   | and an unspent OTP  |

  @race
  Scenario: An enrollment moved to a post-quantum key may no longer be retrofitted, on a connection opened before the move too
    Given connections C and D authenticated as E1 with its legacy key
    And E1 has moved itself to an ML-DSA-65 key with enroll:update over D
    When C sends enroll:request
    Then it is refused with AT0009

  @impersonation
  Scenario Outline: A retrofit that asks for a legacy key is refused
    Given an approved enrollment E1 holding "wavi:rw", whose client authentication signing key is RSA
    When a connection authenticated as E1 sends enroll:request with a fresh <requested> keypair
    Then it is refused with AT0009: "a replacement without an approver must enrol a post-quantum key"
    And no enrollment is stored
    And E1 is approved, and the connection still answers it

    Examples:
      | requested                                           |
      | rsa2048                                             |
      | ecc_secp256r1                                       |
      | RSA, under a signingAlgo the atServer does not know |
