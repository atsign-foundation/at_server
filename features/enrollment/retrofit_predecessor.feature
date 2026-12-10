Feature: A retrofit leaves the enrollment it replaced, and what it approved, where they were

  A retrofit is any enroll:request on a connection authenticated as an
  approved enrollment, the predecessor; an OTP sent with it is not read. The
  atServer approves a new enrollment, the successor, on the spot, holding
  exactly the predecessor's grants and expiring no later than it. The
  successor's first authentication changes nothing about the predecessor,
  whether it holds full privilege or not: the predecessor stays approved,
  keeps the enrollments it approved, and may be retrofitted again, by each
  copy of its keyfile in turn. It ends only by enroll:revoke, of it or of an
  enrollment above it by approval, or by its own expiry. A successor may not
  itself be retrofitted.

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
  it has nothing to race.
  Replay: no challenge, nonce or token is added; each successor carries a
  fresh keypair, and a keypair another enrollment holds is refused.
  DoS: one predecessor may have any number of successors. Only a connection
  authenticated as the predecessor can ask for one, which already holds the
  predecessor's credential, and enroll:request is rate-limited per
  connection.
  Forgery: nothing new: grants come from the predecessor's stored record and
  its expiry bounds the successor's; the request can shorten the term and
  names the app and device, nothing else that authorises.
  Impersonation: before this release a scoped predecessor's keyfile stopped
  working once its successor authenticated; now every copy, whenever
  obtained, acts as the predecessor and may mint successors until the
  predecessor is revoked, is revoked by cascade from its approver, or
  expires. A successor minted before the predecessor is revoked outlives
  that revoke, as it did before; a revoke of the approver they share takes
  both. A retrofit to a post-quantum key leaves the predecessor's RSA key
  valid until the predecessor is revoked or expires, so the RSA key's
  quantum exposure ends only when its owner retires it. The retirement above is the remedy.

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
