Feature: Changes to one record take turns

  An update:, an update:meta: and a delete: of the same record are each carried out whole, one after
  another, however the record's key is spelled. Changes to different
  records do not wait for each other.

  - @race: the scenarios below.
  - @replay, @forgery, @impersonation: unchanged; each command is authorised as before, and waits only for its turn.
  - @dos: a turn is kept in memory only while a command holds it or waits for it, so the cost is bounded by the commands in hand.

  Scenario: A delete that arrives while an update of the same record is under way follows it
    Given @alice's atServer holds @bob:phone.wavi@alice
    And an update: of @bob:PHONE.wavi@alice has read the record and not yet stored it
    When @alice's client sends delete:@bob:phone.wavi@alice on another connection
    Then both commands are answered data:
    And @alice's atServer does not hold @bob:phone.wavi@alice

  Scenario: A delete that arrives while an update:meta of the same record is under way follows it
    Given @alice's atServer holds @bob:phone.wavi@alice
    And an update:meta: of @bob:phone.wavi@alice has read the record and not yet stored it
    When @alice's client sends delete:@bob:phone.wavi@alice on another connection
    Then both commands are answered data:
    And @alice's atServer does not hold @bob:phone.wavi@alice

  Scenario: An update that arrives while a delete of the same record is under way follows it
    Given @alice's atServer holds @bob:phone.wavi@alice with a ttr
    And a delete: of @bob:phone.wavi@alice has not yet removed the record
    When @alice's client sends update:@bob:phone.wavi@alice v2 on another connection
    Then both commands are answered data:
    And @alice's atServer holds @bob:phone.wavi@alice with the value v2 and no ttr

  Scenario: A delete of another record does not wait for an update that is under way
    Given @alice's atServer holds @bob:phone.wavi@alice and @bob:email.wavi@alice
    And an update: of @bob:phone.wavi@alice has read the record and not yet stored it
    When @alice's client sends delete:@bob:email.wavi@alice on another connection
    Then the delete is answered data: before the update is
    And @alice's atServer does not hold @bob:email.wavi@alice
