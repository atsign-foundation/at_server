Feature: A notification that has been removed stays removed

  While it delivers a notification to another atServer, this atServer
  records what became of it: delivered, errored or expired. It records that
  only on a notification it still holds, in memory or in its notification
  store. One that has gone, whether dropped from memory on expiry or
  removed with notify:remove, is not written back.

  Races: the in-memory check is exact; for a stored notification a removal
  between the check and the write remains possible.
  Replay, DoS, forgery and impersonation do not arise, because no outside
  party supplies anything here.

  Scenario: An ephemeral notification that expires before it is delivered is never stored
    Given @alice's atServer holds an ephemeral notification for @bob, whose atServer cannot be reached
    When the notification expires
    Then @alice's atServer's notification store does not hold it, then or later

  Scenario: A notification removed while it is still being delivered is not stored again
    Given @alice's atServer holds a notification for @bob, whose atServer cannot be reached
    And @alice's client has removed it with notify:remove
    When the notification expires
    Then @alice's atServer's notification store does not hold it
