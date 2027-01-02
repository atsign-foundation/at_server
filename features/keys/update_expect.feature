Feature: An update that expects the version its sender read

  Each scenario is on one atServer, as an authenticated client of `@alice` with
  write access to the key, unless it says otherwise.

  Races: the feature; the three @race scenarios.
  Replay: the resend scenario. A captured command gains nothing on another
  connection: it needs that connection's authentication, and it is refused
  once the version has moved. A record removed and stored again starts at
  version 0, where a resent expect:0 is stored, as the scenario of that name
  specifies. A resent expect:none is stored once the record has been deleted
  or has expired.
  DoS: a conditional update costs one more read of the same record.
  Forgery: only the atServer sets a version, and the grammar has no token by
  which a client could assert one. A local or cached copy's count is not the
  atServer's.
  Impersonation: expect adds no access. A client that may not write the key is
  refused as an update without expect is, before the condition is looked at,
  so the refusal tells it nothing about the record (the outline for a client
  without write access).

  Scenario: expect none stores a record that does not exist
    Given no record is stored under phone.wavi@alice
    When the client sends update:expect:none:phone.wavi@alice 123
    Then the reply is data: with a commit id
    And llookup:all:phone.wavi@alice returns the value 123 at version 0

  Scenario: expect none is refused when a record exists
    Given phone.wavi@alice is stored with the value 123 at version 0
    When the client sends update:expect:none:phone.wavi@alice 456
    Then the reply is an error with code AT0036
    And the connection stays open
    And llookup:all:phone.wavi@alice returns the value 123 at version 0

  Scenario: expect a version stores the update when the record is at that version
    Given phone.wavi@alice is stored with the value 123 at version 0
    When the client sends update:expect:0:phone.wavi@alice 456
    Then the reply is data: with a commit id
    And llookup:all:phone.wavi@alice returns the value 456 at version 1

  Scenario: expect a version is refused when the record has moved on
    Given phone.wavi@alice is stored with the value 456 at version 1
    When the client sends update:expect:0:phone.wavi@alice 789
    Then the reply is an error with code AT0036
    And llookup:all:phone.wavi@alice returns the value 456 at version 1

  Scenario: expect a version is refused when no record exists
    Given no record is stored under phone.wavi@alice
    When the client sends update:expect:0:phone.wavi@alice 123
    Then the reply is an error with code AT0036
    And no record is stored under phone.wavi@alice

  Scenario: a refused update leaves nothing for a sync to fetch
    Given phone.wavi@alice is stored at version 1, and the client knows the latest commit id
    When the client sends update:expect:0:phone.wavi@alice 789
    Then the reply is an error with code AT0036
    And a sync from that commit id returns no entry for phone.wavi@alice

  Scenario: a change to the metadata alone moves the version
    Given phone.wavi@alice is stored with the value 123 at version 0
    And the client has sent update:meta:phone.wavi@alice:ttr:10
    When the client sends update:expect:0:phone.wavi@alice 456
    Then the reply is an error with code AT0036
    And llookup:all:phone.wavi@alice returns the value 123 at version 1

  Scenario: an update with expect takes the metadata an update without it takes
    Given public:__nskey.wavi@alice is stored at version 2
    When the client sends update:nc:expect:2:ttr:10:uAt:2026-12-01T00:00:00.000Z:public:__nskey.wavi@alice abc
    Then the reply is data:-1
    And llookup:all:public:__nskey.wavi@alice returns the value abc at version 3, with ttr 10 and updatedAt 2026-12-01T00:00:00.000Z

  Scenario: a record that is removed and stored again starts at version 0
    Given phone.wavi@alice was stored with the value 123 at version 0
    And it was deleted, and then stored again with the value 999
    When a client that read it before the delete sends update:expect:0:phone.wavi@alice 456
    Then the reply is data: with a commit id
    And llookup:all:phone.wavi@alice returns the value 456 at version 1

  Scenario: a record whose expiry has passed counts as no record
    Given lease.wavi@alice was stored with a ttl that has passed, and the atServer has not removed it yet
    When the client sends update:expect:none:ttl:30000:lease.wavi@alice bob
    Then the reply is data: with a commit id
    And llookup:all:lease.wavi@alice returns the value bob at version 0

  Scenario: a version is not expected of a record whose expiry has passed
    Given lease.wavi@alice was stored at version 0 with a ttl that has passed, and the atServer has not removed it yet
    When the client sends update:expect:0:ttl:30000:lease.wavi@alice carol
    Then the reply is an error with code AT0036

  Scenario: expect none takes nothing from a record it replaces
    Given phone.wavi@alice is stored with metadata, and passes its ttl after the atServer has read it for the update
    When the client sends update:expect:none:phone.wavi@alice 456
    Then the reply is data: with a commit id
    And llookup:all:phone.wavi@alice returns the value 456 at version 0, with none of that metadata

  Scenario: a record that is not yet available counts as a record
    Given phone.wavi@alice is stored with a ttb that has not passed
    When the client sends update:expect:none:phone.wavi@alice 456
    Then the reply is an error with code AT0036

  Scenario: expect none for a key that holds an immutable record is refused as any update of it is
    Given lock.wavi@alice is stored as an immutable record whose expiry has not passed
    When the client sends update:expect:none:lock.wavi@alice other
    Then the reply is an error with code AT0032

  Scenario Outline: an update refused for another reason is refused for that reason
    Given <state>
    When the client sends <command>
    Then the reply is the error that command without expect gets, with code <code>
    And the connection is left <connection>, as that command without expect leaves it

    Examples:
      | state                                                                      | command                                                                         | code   | connection                |
      | the client is an enrollment of @alice, with no _apsk record stored         | update:expect:0:<its _apsk key> {"keys":[{"kid":"k"}]}                          | AT0022 | open                      |
      | the client is an enrollment of @alice, with no _apsk record stored         | update:expect:0:<its _apsk key> <its authentication key, listed beside another> | AT0022 | open                      |
      | the client is an enrollment whose _apsk record has a link stored on it     | update:expect:7:<its _apsk key> <a value over the record limit>                 | AT0022 | open                      |
      | no record is stored under a key longer than a new key may be               | update:expect:0:<that key> 123                                                  | AT0016 | open                      |

  Scenario Outline: a client without write access to the key is refused as an update without expect is
    Given an enrollment of @alice with no write access to the wavi namespace
    And <state>
    When that client sends <command>
    Then the reply is the error an update without expect gets from that enrollment
    And the record under phone.wavi@alice is as it was

    Examples:
      | state                                       | command                                    |
      | no record is stored under phone.wavi@alice  | update:expect:none:phone.wavi@alice 123    |
      | phone.wavi@alice is stored at version 0     | update:expect:none:phone.wavi@alice 123    |
      | phone.wavi@alice is stored at version 0     | update:expect:0:phone.wavi@alice 123       |
      | phone.wavi@alice is stored at version 0     | update:expect:7:phone.wavi@alice 123       |

  Scenario: a refused update of a shared record notifies nobody
    Given @bob:phone.wavi@alice is stored at version 1
    When the client sends update:expect:0:@bob:phone.wavi@alice 789
    Then the reply is an error with code AT0036
    And no notification about @bob:phone.wavi@alice is sent to @bob

  @race
  Scenario: of two updates that expect the same version, one is stored
    Given phone.wavi@alice is stored with the value 123 at version 0
    When two clients send update:expect:0:phone.wavi@alice at the same time, one with the value A and one with the value B
    Then one reply is data: with a commit id and the other is an error with code AT0036
    And llookup:all:phone.wavi@alice returns the value of the update that was stored, at version 1

  @race
  Scenario: of two updates that expect none, one is stored
    Given no record is stored under phone.wavi@alice
    When two clients send update:expect:none:phone.wavi@alice at the same time, one with the value A and one with the value B
    Then one reply is data: with a commit id and the other is an error with code AT0036
    And llookup:all:phone.wavi@alice returns the value of the update that was stored, at version 0

  @race
  Scenario: an update that expects a version and a delete sent at the same time leave no record
    Given phone.wavi@alice is stored with the value 123 at version 0
    When a client sends update:expect:0:phone.wavi@alice 456 and another sends delete:phone.wavi@alice at the same time
    Then the delete is answered with data:
    And the update is answered either with data:, having been stored before the delete, or with an error with code AT0036
    And no record is stored under phone.wavi@alice afterwards

  @replay
  Scenario: an update sent again after it was stored is refused
    Given phone.wavi@alice is stored at version 0
    And the client has sent update:expect:0:phone.wavi@alice 456 and it was stored
    When the client sends update:expect:0:phone.wavi@alice 456 again
    Then the reply is an error with code AT0036
    And llookup:all:phone.wavi@alice returns the value 456 at version 1

  Scenario: a refused update is an error entry in a batch
    Given phone.wavi@alice is stored with the value 456 at version 1
    When the client sends batch:[{"id":1,"command":"update:expect:0:phone.wavi@alice 789"},{"id":2,"command":"llookup:phone.wavi@alice"}]
    Then entry 1 is an error with code AT0036
    And entry 2 is data:456

  Scenario: the atServer lists the capability
    When the client sends info
    Then the features list holds update.expect

  Scenario Outline: expect and none are read in either letter case
    Given no record is stored under phone.wavi@alice
    When the client sends <command>
    Then the reply is data: with a commit id

    Examples:
      | command                                   |
      | update:EXPECT:NONE:phone.wavi@alice 123   |
      | update:Expect:None:phone.wavi@alice 123   |

  Scenario Outline: an expect the grammar does not allow is a syntax error
    Given no record is stored under phone.wavi@alice
    When the client sends <command>
    Then the reply is an error with code AT0003
    And nothing is stored

    Examples:
      | command                                            | why                          |
      | update:expect:latest:phone.wavi@alice 123          | neither none nor a version   |
      | update:expect::phone.wavi@alice 123                | nothing expected             |
      | update:expect:-1:phone.wavi@alice 123              | a sign                       |
      | update:expect:1.5:phone.wavi@alice 123             | not a whole number           |
      | update:expect:01:phone.wavi@alice 123              | a leading zero               |
      | update:expect:1234567890123456:phone.wavi@alice 1  | 16 digits                    |
      | update:ttl:1000:expect:none:phone.wavi@alice 123   | expect after a metadata token |
      | update:expect:none:json:{"key":"phone.wavi"}       | expect with the JSON form    |
      | update:expect:none:privatekey:at_pkam_publickey abc | a key not stored under its own name |
