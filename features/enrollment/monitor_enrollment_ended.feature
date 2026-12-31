Feature: A monitor connection is closed once its enrollment is no longer approved

  Each time an atServer is about to write a notification or the stats frame
  to a connection in monitor mode, it asks whether the enrollment whose id
  the connection carries is still approved. If it has been revoked, has
  expired or is no longer on record, nothing is written and the connection
  is closed. A command on such a connection is still answered AT0027 or
  AT0028 and then closed.

  Threats.
  @race: an enrollment that ends while a frame is being written may see that
  frame; the next write closes the connection.
  @dos: the check is one read of the enrollment for each monitor connection
  for each write.
  @replay, @forgery, @impersonation: none arise; the check reads only the
  atServer's own record of the enrollment.

  Scenario: Stats frame after expiry
    Given a connection in monitor mode whose enrollment then expires
    When the next stats frame is due
    Then nothing is written to it
    And it is closed

  Scenario: Notification after expiry
    Given a connection in monitor mode whose enrollment then expires
    When a notification it would have received arrives
    Then the notification is not written to it
    And it is closed

  Scenario: Still approved
    Given a monitor whose enrollment is approved
    When a notification arrives and a stats frame is due
    Then both are written as before

  Scenario: Other connections
    Given two monitors of one atSign that carry different enrollment ids
    When one enrollment expires and a stats frame is due
    Then only that enrollment's monitor is closed

  Scenario: A command instead
    Given a connection whose enrollment has expired
    When it sends a command before any write is due
    Then it is answered AT0028
    And it is closed
