Feature: A lookup of a record whose ttl has passed is answered as a lookup of a record that is not stored

  A record whose ttl has passed is answered AT0015 by llookup and lookup, to
  a connection that may read it, whatever its ttb and whether or not the
  atServer has removed it yet. A peer's connection stays open after that
  answer, as it does after any other AT0015.

  Races: in the millisecond a record expires, a lookup of it, still stored, is
  answered as before it expired; from the next millisecond it is answered
  AT0015, whether or not the atServer has removed the record, and a lookup
  never answers AT0015 for a record the removal of expired records would leave.
  Replay: a lookup authenticates nothing, and a resent one gets the answer the
  record's state gives then. A lookup does not remove any of this feature's
  records for having passed its ttl. A lookup of an expired enrollment's own
  data does remove that enrollment, as
  features/enrollment/expired_enrollment_data.feature says.
  DoS: a comparison of the clock with a record already read.
  Forgery: a record past its ttl is only withheld, so nothing another party
  wrote is answered in its place.
  Impersonation: who may read which record is decided before the record is
  read, and does not depend on its ttl.

  Background:
    Given @alice's atServer holds public:offer@alice, @alice:note@alice, @bob:gift@alice and cached:@alice:tip@bob
    And the ttl of each has passed
    And the atServer has not yet removed them

  Scenario Outline: The owner's client looks up an expired record on its atServer
    Given @alice's client has authenticated
    When it sends <command>
    Then it is answered with AT0015: <key> does not exist in keystore
    And the connection stays open

    Examples:
      | command                         | key                   |
      | llookup:public:offer@alice      | public:offer@alice    |
      | llookup:meta:public:offer@alice | public:offer@alice    |
      | llookup:all:public:offer@alice  | public:offer@alice    |
      | llookup:cached:@alice:tip@bob   | cached:@alice:tip@bob |
      | lookup:note@alice               | @alice:note@alice     |
      | lookup:meta:note@alice          | @alice:note@alice     |
      | lookup:all:note@alice           | @alice:note@alice     |

  Scenario: A peer that has proved itself by pol looks up an expired record shared with it
    Given a peer that has proved itself as @bob by pol
    When it sends lookup:gift@alice
    Then it is answered with AT0015: @bob:gift@alice does not exist in keystore
    And the connection stays open

  Scenario: A connection that has not authenticated looks up an expired public record
    Given a connection that has not authenticated
    When it sends lookup:offer@alice
    Then it is answered with AT0015: public:offer@alice does not exist in keystore
    And the connection stays open

  Scenario Outline: Another Atsign's client looks up an expired record through its own atServer
    Given @bob's client has authenticated to @bob's atServer
    When it sends <command>
    Then it is answered with AT0015

    Examples:
      | command             |
      | lookup:gift@alice   |
      | plookup:offer@alice |

  @race
  Scenario: The answer is the same before and after the atServer removes the expired record
    Given @alice's client has authenticated
    And its llookup:public:offer@alice is answered with AT0015: public:offer@alice does not exist in keystore
    When the atServer removes its expired records
    Then llookup:public:offer@alice is answered the same

  Scenario Outline: A record whose ttl has passed and whose ttb has not is answered as one that is not stored
    Given <connection>
    And @alice's atServer holds public:unborn@alice and @bob:unborn@alice, each with a ttl that has passed and a ttb that has not
    When it sends <command>
    Then it is answered with AT0015: <key> does not exist in keystore

    Examples:
      | connection                                   | command                     | key                 |
      | @alice's client has authenticated            | llookup:public:unborn@alice | public:unborn@alice |
      | @alice's client has authenticated            | lookup:public:unborn@alice  | public:unborn@alice |
      | a peer that has proved itself as @bob by pol | lookup:unborn@alice         | @bob:unborn@alice   |
      | a connection that has not authenticated      | lookup:unborn@alice         | public:unborn@alice |

  Scenario Outline: An llookup, or a lookup by anyone but the owner, of a record whose ttb has not passed is answered data:null
    Given <connection>
    And @alice's atServer holds public:soon@alice and @bob:soon@alice, each with the value 42, a ttb that has not passed and no ttl
    When it sends <command>
    Then it is answered data:null

    Examples:
      | connection                                   | command                   |
      | @alice's client has authenticated            | llookup:public:soon@alice |
      | a peer that has proved itself as @bob by pol | lookup:soon@alice         |
      | a connection that has not authenticated      | lookup:soon@alice         |
