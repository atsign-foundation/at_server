Feature: A stored value that names another key is answered as it is

  A record's value may be text that names another key, as
  atsign://phone.wavi@alice does. An atServer answers that text, as it
  answers any other value, whichever verb and connection asks, and does not
  read the key the text names. To get that key's value, the asker looks that
  key up itself.

  Races: does not arise; the answer comes from the one record asked for.
  Replay: does not arise; the value asks the atServer to do nothing, so a
  resent lookup is answered with what is stored then.
  DoS: a lookup reads one record, whatever its value says.
  Forgery: a value names a key only as text, so writing one record never
  changes what a lookup answers from another.
  Impersonation: does not arise; whose records a connection may look up is
  decided from the key it names, never from a value.

  Scenario Outline: A stored value beginning atsign:// is answered as it is
    Given @alice's atServer holds <record> with the value atsign://phone.wavi@alice
    And phone.wavi@alice's public copy, and its copy shared with the asker, are <copies>
    When <asker> sends <command>
    Then it gets atsign://phone.wavi@alice

    Examples:
      | asker                                        | command                        | record                 | copies   |
      | a peer that has proved itself as @bob by pol | lookup:card.wavi@alice         | @bob:card.wavi@alice   | held     |
      | a peer that has proved itself as @bob by pol | lookup:card.wavi@alice         | @bob:card.wavi@alice   | not held |
      | a connection that has not authenticated      | lookup:card.wavi@alice         | public:card.wavi@alice | held     |
      | a connection that has not authenticated      | lookup:card.wavi@alice         | public:card.wavi@alice | not held |
      | @alice's authenticated client                | lookup:card.wavi@alice         | @alice:card.wavi@alice | held     |
      | @alice's authenticated client                | lookup:card.wavi@alice         | @alice:card.wavi@alice | not held |
      | @alice's authenticated client                | llookup:@alice:card.wavi@alice | @alice:card.wavi@alice | held     |
      | @alice's authenticated client                | llookup:@alice:card.wavi@alice | @alice:card.wavi@alice | not held |

  Scenario Outline: A plookup of another atSign's record gets a value beginning atsign:// as it is
    Given @bob's atServer holds public:card.wavi@bob with the value atsign://phone.wavi@bob
    And public:phone.wavi@bob is <copy>
    When @alice's authenticated client sends plookup:card.wavi@bob
    Then it gets atsign://phone.wavi@bob

    Examples:
      | copy     |
      | held     |
      | not held |

  Scenario: A value naming a key the client may not look up is answered as it is
    Given @alice's atServer holds @alice:card.wavi@alice with the value atsign://item.buzz@alice
    And it holds @alice:item.buzz@alice and public:item.buzz@alice
    And a client whose enrollment is approved for the wavi namespace only
    And that client's lookup:item.buzz@alice is refused with AT0009
    When it sends lookup:card.wavi@alice
    Then it gets atsign://item.buzz@alice
