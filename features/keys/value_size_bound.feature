Feature: The size of a value an atServer stores

  An atServer accepts a command of at most 10,240,000 bytes, from a client and from another atServer alike.
  A value an update: stores is at most 10,230,000 bytes, which leaves 10,000 bytes for the record's name and
  metadata in the commands that carry it: the update: that stores it and the notify: that sends it to another
  atSign's atServer. A value over the bound is refused; sent as a command of its own the connection is closed,
  as for any command over its limit, and as an entry of a batch only that entry is refused.

  Threats.
  @dos: the bound is checked on the command the client has already sent, before anything is stored or noted
  as owed; it counts the bytes of a value only when the value is long enough to pass the bound, and adds no
  state.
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
    And the atServer closes the connection
    And the record is not stored
    And nothing is owed to @bob's atServer

  Scenario: The bound is the same for a record shared with nobody
    Given @alice's client is authenticated to @alice's atServer
    When it sends update: for big.wavi@alice with a value of 10,230,001 bytes
    Then the answer is error:AT0005
    And the atServer closes the connection
    And the record is not stored

  Scenario: A value over the bound in a batch refuses that entry only
    Given @alice's client is authenticated to @alice's atServer
    When it sends a batch whose first entry is update: for big.wavi@alice with a value of 10,230,001 bytes
    And whose second entry is update: for other.wavi@alice
    Then the first entry's answer is error AT0005
    And the second entry's answer is data: with a commit id
    And the atServer keeps the connection open
    And big.wavi@alice is not stored
