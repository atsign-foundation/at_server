Feature: A notified change is applied to the recipient's cached copy before it is acknowledged

  When @alice's atServer notifies @bob's atServer of a change to a record shared with @bob, @bob's atServer records
  the notification and passes it to @bob's clients, then writes or removes its cached copy, then answers.

  - @forgery / @impersonation: unchanged; a notification changes a copy only of a record owned by the atSign its connection proved.

  Scenario: A notification of a record whose name begins with "public" changes its cached copy
    Given @bob's atServer holds cached:@bob:publicity.wavi@alice with the value v1
    When @alice's atServer sends notify:update of @bob:publicity.wavi@alice with a ttr and the value v2
    Then @bob's atServer answers data:success
    And cached:@bob:publicity.wavi@alice holds the value v2
    And the copy is recorded as encrypted when the notification says so

  Scenario: A client's notification of a record whose name begins with "public" is queued with its recipient
    Given @alice's client has authenticated to @alice's atServer
    When it sends notify:update of @bob:publicity.wavi@alice
    Then @alice's atServer queues the notification for @bob with the key @bob:publicity.wavi@alice
    And the queued notification keeps the isEncrypted the client stated, or true when it stated none
