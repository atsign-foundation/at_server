Feature: A batch announces its writes to monitors

  An atServer writes a stats frame to its monitor connections after a write,
  carrying the latest commit id, so that other devices of the Atsign know to
  sync. A batch that writes is announced once, after it is answered. A
  command that is refused announces nothing.

  Threats.
  @dos: one frame for a batch however many entries it holds; a batch needs a login.
  @race: the frame carries the commit id of the batch's last write; a monitor treats any frame as a reason to read the log, so frames from writes that overlap need no order.
  @replay, @forgery, @impersonation: none arise; the frame is the atServer's own, written only to its monitor connections, and holds a commit id only.

  Scenario: A batch that writes is announced once
    Given a monitor connection to @alice's atServer
    When another connection sends a batch of two updates and a delete, and all succeed
    Then the batch is answered
    And then the monitor connection is written one stats frame
    And the frame carries the commit id of the batch's last write and that write's operation

  Scenario: A batch in which some writes fail is announced for those that succeeded
    Given a monitor connection to @alice's atServer
    When another connection sends a batch of an update that succeeds and an update that fails
    Then the monitor connection is written one stats frame
    And the frame carries the commit id of the update that succeeded

  Scenario: A batch that writes nothing is not announced
    Given a monitor connection to @alice's atServer
    When another connection sends a batch of lookups only, or a batch whose writes all fail
    Then no stats frame is written for that batch

  Scenario: A refused write is not announced
    Given a monitor connection to @alice's atServer
    And a connection whose enrollment is no longer approved
    When that connection sends an update
    Then it is answered with the refusal
    And no stats frame is written for that update
