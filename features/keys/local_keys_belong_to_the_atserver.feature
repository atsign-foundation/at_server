Feature: A key whose name begins local: is the atServer's own

  No client verb reads, writes, deletes or lists a key whose name begins
  local:, on any connection, whatever its enrollment holds. A name is
  compared in the store's own folded form, so case and padding make no
  difference.

  Races: does not arise; the answer comes from the name in the command.
  Replay: does not arise; a command sent again is refused again.
  DoS: the check folds and compares one name from a command whose length is
  already bounded.
  Forgery: no client writes a key of the atServer's own under any spelling of
  its name.
  Impersonation: does not arise; no connection is served one, whoever it has
  proved itself to be.

  Scenario Outline: A command that names a local: key is refused
    Given @alice's atServer holds local:rule.chat@alice
    And a client whose enrollment holds every namespace
    When it sends <command>
    Then it is refused with AT0009, saying "local: keys belong to the atServer and no verb reaches them"
    And local:rule.chat@alice is the only local: key, with its value unchanged

    Examples:
      | command                                                                        |
      | llookup:local:rule.chat@alice                                                  |
      | llookup:all:local:rule.chat@alice                                              |
      | llookup:meta:local:rule.chat@alice                                             |
      | llookup:LOCAL:rule.chat@alice                                                  |
      | lookup:local:rule.chat@alice                                                   |
      | update:json with the atKey local:rule.chat@alice                               |
      | update:json with the atKey local:shared_key.bob@alice                          |
      | update:json with the atKey local:shared_key.bob@alice after a U+0085 character |

  Scenario Outline: The refusal is the same whatever the client logged in with
    Given @alice's atServer holds local:rule.chat@alice
    And a client that has logged in with <login>
    When it sends llookup:local:rule.chat@alice
    Then it is refused with AT0009, saying "local: keys belong to the atServer and no verb reaches them"

    Examples:
      | login                                         |
      | CRAM                                          |
      | an enrollment holding the chat namespace      |
      | an enrollment holding the wavi namespace only |

  Scenario: A batch entry that names a local: key is refused
    Given @alice's atServer holds local:rule.chat@alice
    And a client whose enrollment holds every namespace
    When it sends a batch of llookup:, lookup: and update:json, each naming that key
    Then each entry is answered with AT0009
    And local:rule.chat@alice is the only local: key, with its value unchanged

  Scenario Outline: A scan lists no local: key
    Given @alice's atServer holds local:rule.chat@alice
    And a client whose enrollment holds every namespace
    When it sends <scan>
    Then the answer does not list local:rule.chat@alice

    Examples:
      | scan                 |
      | scan                 |
      | scan:showhidden:true |
      | scan ^local:         |

  Scenario Outline: A key with local: after its beginning is not the atServer's own
    Given @alice's atServer holds @mylocal:phone.chat@alice
    And a client whose enrollment holds every namespace
    When it sends <command>
    Then the atServer <outcome>

    Examples:
      | command                                              | outcome                  |
      | llookup:@mylocal:phone.chat@alice                    | answers its value        |
      | scan                                                 | lists that key           |
      | update:json with the atKey @mylocal:phone.chat@alice | stores the new value     |
      | notify:@mylocal:phone.chat@alice                     | accepts the notification |
