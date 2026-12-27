Feature: The size of a value an atServer stores

  An atServer accepts a command of at most 10,240,000 bytes, from a client and from another atServer alike.
  A record's value is at most 10,230,000 bytes, which leaves room for the record's name and metadata in the
  commands that carry it: the update: that stores it and the notify: that sends it to another atSign's
  atServer. The bound is the same for every record.

  Threats.
  @dos: the bound is checked on the command the client has already sent, before anything is stored or noted
  as owed; it adds no work and no state.
  @race, @replay, @forgery, @impersonation: none arise; the check reads only the command in hand.

  Scenario: A value of 10,230,000 bytes is stored
    Given @alice's client is authenticated to @alice's atServer
    When it sends update: for @bob:big.wavi@alice with a value of 10,230,000 bytes
    Then the answer is data: with a commit id
    And @bob's atServer is owed the record's state

  Scenario: A value of 10,230,001 bytes is refused
    Given @alice's client is authenticated to @alice's atServer
    When it sends update: for @bob:big.wavi@alice with a value of 10,230,001 bytes
    Then the answer is error:AT0005
    And the record is not stored
    And nothing is owed to @bob's atServer

  Scenario: The bound is the same for a record shared with nobody
    Given @alice's client is authenticated to @alice's atServer
    When it sends update: for big.wavi@alice with a value of 10,230,001 bytes
    Then the answer is error:AT0005
    And the record is not stored
