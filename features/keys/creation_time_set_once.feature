Feature: A record's creation time is set by the write that creates it

  Races: a delete that lands between an update's read of the record and its write makes that update the
  creating write; it then stores the atServer's own time, not a stated one.
  Replay: a repeated update states nothing an existing record takes.
  DoS: none arises; the rule reads the record the update already reads.
  Forgery: a stated creation time is the claim of a client that may write the key, taken once, at creation.
  Impersonation: none arises.

  Scenario Outline: An update that creates a record stores the creation time it states
    Given @alice's atServer holds no record for the key
    When @alice's client sends <verb> for the key stating a creation time of 2020-01-01T00:00:00Z
    Then the record's creation time is 2020-01-01T00:00:00Z

    Examples:
      | verb        |
      | update      |
      | update:meta |
      | update:json |

  Scenario Outline: An update of a record the atServer holds keeps its creation time
    Given @alice's atServer holds a record for the key created at 2020-01-01T00:00:00Z
    When @alice's client sends <verb> for the key stating a creation time of 2024-06-01T00:00:00Z
    Then the update is answered as any other update is
    And the record's creation time is 2020-01-01T00:00:00Z

    Examples:
      | verb        |
      | update      |
      | update:meta |
      | update:json |

  Scenario Outline: After a record is gone, the next update creates it
    Given @alice's atServer held a record for the key created at 2020-01-01T00:00:00Z
    And the record has <gone>
    When @alice's client sends update for the key stating a creation time of 2024-06-01T00:00:00Z
    Then the record's creation time is 2024-06-01T00:00:00Z

    Examples:
      | gone         |
      | been deleted |
      | expired      |

  Scenario: A cached copy takes the creation time its owner states
    Given @alice's atServer holds a cached copy of @bob's record created at 2020-01-01T00:00:00Z
    When @bob's atServer notifies @alice's atServer of the record with a creation time of 2024-06-01T00:00:00Z
    Then the cached copy's creation time is 2024-06-01T00:00:00Z
