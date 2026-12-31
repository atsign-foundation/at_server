Feature: The atDirectory's Redis connections hold their most and close one that failed

  An atDirectory reads its records from Redis through a pool of connections
  that never holds more than its most, 15. A lookup that finds every
  connection busy waits, in arrival order, for one to come free. A
  connection whose Redis command failed, other than with an error reply from
  Redis, is closed and never given to another lookup. A lookup's Redis work
  has 5 seconds in all, after which it is failed and the connection it held
  is closed; when one connection fails, the idle ones are closed with it.

  Threats.
  @dos: a lookup's Redis work has 5 seconds in all, so lookups waiting for a connection cannot pile up
  for longer than that; the pool never holds more than its most.
  @race: lookups that arrive together are counted before any connection is opened for them.
  @replay, @forgery, @impersonation: none arise; nothing a client sends reaches the pool's settings.

  Scenario: The most holds when lookups arrive together
    Given an atDirectory whose most is 15 and no connection is free
    When 40 lookups arrive at the same moment
    Then it never holds more than 15 Redis connections
    And each of the 40 is answered, the later ones as connections come free

  Scenario: A lookup whose Redis command fails does not use up a connection
    Given an atDirectory whose most is 15
    When 15 lookups in turn fail because their Redis command threw
    Then a 16th lookup is given a connection

  Scenario: A connection whose command failed is not used again
    Given a connection whose Redis command has failed with no reply from Redis
    When the lookup that used it ends
    Then the connection is closed and no later lookup is given it
    And the next lookup is served on a new connection

  Scenario: A lookup that cannot be served in 5 seconds is failed
    Given an atDirectory whose Redis has stopped answering
    When a lookup arrives
    Then it is failed 5 seconds later
    And the connection it held, if any, is closed and not used again

  Scenario: When one connection fails, the idle ones go with it
    Given an atDirectory holding idle connections to a Redis that has restarted
    When a lookup's Redis command fails with no reply from Redis
    Then the idle connections are closed
    And the next lookup is served on a new connection

  Scenario: An error reply from Redis keeps the connection
    Given an atDirectory holding connections to a Redis that answers a lookup with an error
    When that lookup's Redis command fails with the error reply
    Then the lookup is failed with that error
    And its connection and the idle ones stay open, and the next lookup is served on one of them
