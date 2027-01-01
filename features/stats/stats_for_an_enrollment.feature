Feature: stats answers an enrollment without * only stats 3 and 7

  stats reports figures about the whole atSign. A CRAM connection, and an
  enrollment that holds *, may read every stat. Any other enrollment may read
  two: 3, the highest commit id among the entries sync:from would send it,
  and 7, the atServer's version. A request naming any other stat is refused
  whole with AT0009, and the connection stays open. stats with no id answers
  the stats the connection may read. An id that is not a stat answers AT0003
  on any connection that has logged in; 15 is one of those.

  A monitor connection's stats notifications are not answers to stats and are
  the same for every monitor connection (features/monitor/monitor_feed.feature).

  Races: the grants that decide a request are read once, before any stat is
  computed, and stats writes nothing.
  Replay: none arises; stats carries nothing that proves anything.
  DoS: a refused request computes no stat; stats:3 for an enrollment without *
  reads the commit log back from its newest entry until it finds one the
  enrollment may read, so its cost is bounded by the log.
  Forgery: none arises; every figure is the atServer's own.
  Impersonation: the grants are those of the enrollment the connection
  authenticated as, never taken from the request.

  Scenario Outline: An enrollment without * is refused a stat about the whole atSign
    Given a connection authenticated as an enrollment holding only wavi
    When it sends stats:<id>
    Then the atServer answers AT0009
    And the connection stays open

    Examples:
      | id |
      | 1  |
      | 2  |
      | 4  |
      | 5  |
      | 6  |
      | 8  |
      | 9  |
      | 10 |
      | 11 |
      | 12 |
      | 13 |
      | 14 |
      | 16 |
      | 17 |

  Scenario: A list naming a stat the enrollment may not read is refused whole
    Given a connection authenticated as an enrollment holding only wavi
    When it sends stats:3,11
    Then the atServer answers AT0009, with no entry for stat 3

  Scenario: An enrollment without * reads the highest commit id among the entries sync:from would send it
    Given @alice's atServer holds phone.wavi@alice, and then phone.buzz@alice written after it
    And a connection authenticated as an enrollment holding only wavi
    When it sends stats:3
    Then the value is the commit id of phone.wavi@alice

  Scenario: An enrollment without * reads the atServer's version
    Given a connection authenticated as an enrollment holding only wavi
    When it sends stats:7
    Then the value is the atServer's version

  Scenario Outline: stats with no id answers the stats the connection may read
    Given <connection>
    When it sends stats
    Then the answer has one entry for each of <ids>, and no other

    Examples:
      | connection                                               | ids                |
      | a connection authenticated as an enrollment holding wavi | 3 and 7            |
      | a connection authenticated as an enrollment holding *    | 1 to 14, 16 and 17 |
      | a CRAM connection                                        | 1 to 14, 16 and 17 |

  Scenario Outline: An enrollment holding * and a CRAM connection read any stat by its id
    Given <connection>
    When it sends stats:5,6,11,17
    Then the answer has one entry for each of 5, 6, 11 and 17

    Examples:
      | connection                                            |
      | a connection authenticated as an enrollment holding * |
      | a CRAM connection                                     |

  Scenario Outline: An id that is not a stat answers AT0003 on any connection that has logged in
    Given <connection>
    When it sends <command>
    Then the atServer answers AT0003
    And the connection stays open

    Examples:
      | connection                                               | command       |
      | a connection authenticated as an enrollment holding *    | stats:15      |
      | a connection authenticated as an enrollment holding *    | stats:15:wavi |
      | a connection authenticated as an enrollment holding *    | stats:3,15    |
      | a CRAM connection                                        | stats:15      |
      | a connection authenticated as an enrollment holding wavi | stats:15      |
      | a connection authenticated as an enrollment holding wavi | stats:18      |
