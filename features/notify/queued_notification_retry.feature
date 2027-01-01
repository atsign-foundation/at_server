Feature: A notification queued for another atServer is retried until it is delivered or expires

  When an attempt to send it fails, this atServer asks the atDirectory for
  the recipient. Only two answers end the notification before it expires: the
  atDirectory's that the recipient is not found, and the recipient's atServer's
  that it refuses the notification with AT0033, AT0034 or AT0035. This atSign's
  own gate ends it too: it is asked before each attempt connects and again just
  before the notification is sent, and one it does not let reach the recipient
  ends as refused.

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
