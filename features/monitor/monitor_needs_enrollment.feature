Feature: monitor needs an enrollment

  An atServer starts a monitor only on a logged-in connection that carries an
  enrollment id. On one that carries none it answers AT0009 and leaves the
  connection open, as it does for enroll:listns and enroll:infons.

  Threats.
  @impersonation: a connection with no enrollment id has no enrollment whose
  grants could say which notifications it may read.
  @race, @replay, @dos, @forgery: none arise; the check reads only the
  connection's own state.

  Scenario: A connection that carries no enrollment id cannot start a monitor
    Given a logged-in connection that carries no enrollment id
    When it sends monitor
    Then the atServer answers AT0009
    And the connection stays open
    And no notification or stats frame is ever written to it

  Scenario: A connection that carries an enrollment id starts a monitor
    Given a logged-in connection that carries an enrollment id
    When it sends monitor
    Then it is in monitor mode, as before
