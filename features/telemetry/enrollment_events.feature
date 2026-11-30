Feature: An atServer with telemetry on reports when an enrollment is approved, revoked or unrevoked

  The atServer sends enrollment.approved each time an enrollment becomes
  approved: enroll:approve of a pending request, a CRAM connection's
  enroll:request approved on the spot, a retrofit's successor, and primary
  minted from the atSign's flat legacy credential. It sends
  enrollment.revoked each time an approved enrollment becomes revoked:
  enroll:revoke of the enrollment it names, each enrollment that revoke
  takes by cascade, and a retrofit's predecessor superseded at its
  successor's first authentication. It sends enrollment.unrevoked each time
  a revoked enrollment becomes approved again: enroll:unrevoke, and a CRAM
  install of the legacy credential that reinstates a revoked primary. A
  legacy pkam that rotates a revoked primary onto the flat legacy credential
  leaves it revoked, so it sends nothing. A request that stays pending, a
  denial, a deletion and an expiry send nothing.

  Each event carries the enrollment's id (atsign.enrollment.id). It carries
  atsign.enrollment.by, the enrollment that acted, only when the connection
  that acted proved that enrollment with pkam (APKAM, or legacy pkam as
  primary); a CRAM connection, and an act with no connection behind it
  (minting primary), carry none. A revocation by cascade also carries
  atsign.enrollment.cascaded_from, the enrollment the revoke named; a
  superseded predecessor carries its successor as by. No event carries the
  enrollment's app name, device name or namespaces.

  Races: every event is sent after the record's state is written, inside
  the atSign's enrollment-mutation section, so a refused or failed act
  sends nothing, and an act that fails after the write still reports the
  state it wrote. A revoke writes its cascade first, so each cascaded
  enrollment is reported before the one the revoke named, and reports each
  one as its record is written, so a revoke that fails part-way through its
  cascade reports each enrollment it wrote, and running it again reports the
  rest. Sending never throws into the act: a failure is logged and the event
  dropped. primary minted at startup, before telemetry starts, is not
  reported.
  Replay: approving, revoking or unrevoking an enrollment already in that
  state is refused, so it sends nothing; installing the key an approved
  primary already holds writes nothing and sends nothing.
  DoS: one event per enrollment whose state changes; enrollment ids are
  UUIDs or primary that this atServer generated, so every attribute is
  bounded. Requests, denials, deletions and expiries are left out on
  purpose: enroll:request is the one enroll operation an unauthenticated
  connection may run, needing only an OTP or the reusable semi-permanent
  passcode, and denials, deletions and expiries mostly act on those
  requests, so an event for any of them would let whoever holds a passcode
  drive unbounded volume into the telemetry pipeline. Every event that is
  sent needs the atSign's own authority (CRAM, or an approved enrollment
  holding __manage) or a device it already approved.
  Forgery: atsign.enrollment.by is read off the acting connection, never
  off the request; cascaded_from is the enrollment the revoke named, which
  must exist to be revoked.
  Impersonation: a CRAM connection that ran enroll:request carries the new
  enrollment's id but is not that device; it is not reported as by.

  Scenario: A CRAM connection's enroll:request approved on the spot carries no by
    Given a CRAM connection
    When its enroll:request is approved on the spot as enrollment p
    Then enrollment.approved is {"atsign.enrollment.id": p}

  Scenario: An enrollment approved by APKAM names its approver
    Given a pending enrollment e1 and a fully privileged enrollment p
    When p approves e1 over APKAM
    Then enrollment.approved is {"atsign.enrollment.id": e1, "atsign.enrollment.by": p}

  Scenario: A CRAM connection that carries an enrollment id is not reported as by
    Given a pending enrollment e1 and a CRAM connection carrying the id of enrollment p
    When it approves e1
    Then enrollment.approved is {"atsign.enrollment.id": e1}

  Scenario: A CRAM connection's revoke and its cascade carry no by
    Given p approved e1, which holds __manage, e1 approved e2, and a CRAM connection carrying the id of enrollment p
    When it revokes e1
    Then enrollment.revoked is {"atsign.enrollment.id": e2, "atsign.enrollment.cascaded_from": e1}
    And then enrollment.revoked is {"atsign.enrollment.id": e1}

  Scenario: A CRAM connection's unrevoke carries no by
    Given p revoked e1, and a CRAM connection carrying the id of enrollment p
    When it unrevokes e1
    Then enrollment.unrevoked is {"atsign.enrollment.id": e1}

  Scenario: A revoke reports each enrollment its cascade takes, then the one it named
    Given p approved e1, which holds __manage, and e1 approved e2
    When p revokes e1
    Then enrollment.revoked is sent for e2 with by p and cascaded_from e1
    And then enrollment.revoked is sent for e1 with by p and no cascaded_from

  Scenario: A revoke that fails part-way through its cascade reports each enrollment it wrote
    Given p approved e1, which holds __manage, and e1 approved e2 and e3
    When p revokes e1, and the write of the second enrollment its cascade takes fails
    Then enrollment.revoked is sent for the first, with by p and cascaded_from e1, and for nothing else
    When p revokes e1 again
    Then enrollment.revoked is sent for the second, with by p and cascaded_from e1
    And then enrollment.revoked is sent for e1 with by p and no cascaded_from

  Scenario: An unrevoke names who unrevoked
    Given p revoked e1
    When p unrevokes e1
    Then enrollment.unrevoked is {"atsign.enrollment.id": e1, "atsign.enrollment.by": p}

  Scenario Outline: An act whose write fails sends nothing
    Given e1 is <state>
    When p <act> e1, and the write of e1's record fails
    Then no enrollment event is sent

    Examples:
      | state    | act       |
      | pending  | approves  |
      | approved | revokes   |
      | revoked  | unrevokes |

  Scenario Outline: Acting on an enrollment already in the state the act leaves it in sends nothing
    Given e1 is <state>
    When p <act> it
    Then the act is refused
    And no enrollment event is sent

    Examples:
      | state    | act       |
      | approved | approves  |
      | revoked  | revokes   |
      | approved | unrevokes |

  Scenario: A request and its denial send nothing
    Given a pending enrollment e1
    When p denies it
    Then no enrollment event is sent

  Scenario: A retrofit reports its successor approved and its predecessor revoked
    Given an approved enrollment e1 that holds only wavi
    When e1 retrofits itself as s, and s first authenticates
    Then enrollment.approved is {"atsign.enrollment.id": s, "atsign.enrollment.by": e1}
    And enrollment.revoked is {"atsign.enrollment.id": e1, "atsign.enrollment.by": s}

  Scenario: primary minted from the flat legacy credential carries no by
    Given a flat legacy credential and no primary
    When a legacy pkam mints primary from it
    Then enrollment.approved is {"atsign.enrollment.id": "primary"}

  Scenario Outline: A CRAM install that reinstates a revoked primary reports it unrevoked
    Given a revoked primary holding key K
    When a CRAM connection installs <key> as the legacy credential
    Then enrollment.unrevoked is {"atsign.enrollment.id": "primary"}

    Examples:
      | key |
      | K   |
      | K2  |

  Scenario Outline: A CRAM install into an approved primary sends nothing
    Given an approved primary holding key K
    When a CRAM connection installs <key> as the legacy credential
    Then no enrollment event is sent

    Examples:
      | key |
      | K2  |
      | K   |

  Scenario Outline: A CRAM install whose write of primary fails sends nothing
    Given <primary>
    When a CRAM connection installs <key> as the legacy credential, and the write of primary fails
    Then no enrollment event is sent

    Examples:
      | primary                         | key |
      | no primary                      | K   |
      | a revoked primary holding key K | K   |
      | a revoked primary holding key K | K2  |

  Scenario: A legacy pkam that rotates a revoked primary leaves it revoked and sends nothing
    Given a revoked primary holding key K, and the flat legacy credential K2
    When a legacy pkam absorbs the flat key into primary
    Then primary holds K2 and is still revoked
    And no enrollment event is sent

  Scenario Outline: Only a connection that proved an enrollment with pkam is reported as by
    Given a connection <connection>
    When it acts on an enrollment
    Then atsign.enrollment.by is <by>

    Examples:
      | connection                                                      | by        |
      | authenticated by APKAM as e1                                    | e1        |
      | authenticated by legacy pkam, as primary                        | primary   |
      | authenticated by CRAM and carrying e1 after enroll:request      | left out  |
      | that authenticated by APKAM as e1 and then failed a later pkam  | left out  |
      | authenticated by pol as @bob                                    | left out  |
      | authenticated by APKAM with an empty enrollment id              | left out  |

  Scenario: The atServer's enrollment manager reports through the atServer's telemetry
    Given the atServer's telemetry is on
    When the enrollment manager the atServer builds at start reports enrollment e1 approved
    Then enrollment.approved for e1 goes out through the atServer's telemetry

  Scenario: Nothing is sent while telemetry is off
    Given an atServer with telemetry off
    When enrollments are approved, revoked and unrevoked
    Then no event is sent
