Feature: A notification queued for another atServer is retried until it is delivered or expires

  When an attempt to send it fails, this atServer asks the atDirectory for
  the recipient. Only an answer that the recipient is not found ends the
  notification before it expires.

  Scenario: A notification a client issues itself still expires
    Given @bob's atServer cannot be reached
    And @alice's client has sent notify:update:ttr:-1:@bob:phone.wavi@alice:v2 and been answered with an id
    When the notification's lifetime has passed
    Then notify:status of that id answers expired
    And @bob's atServer does not receive it when it can next be reached

  Scenario: A notification a client issues itself is not ended when the atDirectory cannot be reached
    Given @alice's client has sent notify:update:@bob:phone.wavi@alice:v2 and been answered with an id
    And an attempt to send it failed, after which the atDirectory could not be reached
    When the atDirectory next answers with the address of @bob's atServer, within the notification's lifetime
    Then @bob's atServer receives that notification
