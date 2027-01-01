Feature: A refusal for want of a login closes the connection

  An atServer that answers AT0401 closes the connection once the error has
  been written. A verb that needs a login, sent on a connection that has not
  logged in, is refused with AT0401 without its syntax being judged, whether
  or not it is well formed; of enroll's operations only request needs no
  login. The same close follows every other AT0401, such as a refused pol or
  a scan naming another atSign, and an AT0401 that another atServer gave to a
  client's lookup, plookup or scan, which this atServer passes on to that
  client. An AT0401 that another atServer gave to one entry of a batch is
  carried inside the batch's answer and closes nothing. A connection that has
  logged in and lacks only an enrollment is refused with AT0009 and stays
  open. A failed pkam or cram has its own rules
  (features/authentication/failed_login_closes.feature).

  Races: a command the client sent behind the refused one is not run, since
  nothing is dispatched onto a closed connection.
  DoS: the refusal reads no more than the verb's name and its operation, and
  costs its sender the connection.
  Replay, forgery and impersonation: nothing is accepted that was refused
  before, and a closed connection carries no proof forward.

  Scenario Outline: A verb that needs a login is refused before its syntax is judged, and the connection closed
    Given a connection to @alice's atServer that has not logged in
    When it sends <command>
    Then the atServer answers AT0401 without judging its syntax, then closes the connection

    Examples:
      | command                             |
      | update:public:phone.wavi@alice 1    |
      | update:bad                          |
      | delete:bad                          |
      | sync:bad                            |
      | notify:bad                          |
      | notify:status:abc123                |
      | monitor:bad                         |
      | monitor bad bad bad                 |
      | otp:list                            |
      | llookup:bad                         |
      | plookup:bad                         |
      | config:bad                          |
      | stats:bad                           |
      | keys:bad                            |
      | batch:bad                           |
      | enroll:approve:{bad                 |
      | enroll:approve{bad                  |
      | enroll:approve{"enrollmentId":"e1"} |
      | enroll:deny:{bad                    |
      | enroll:revoke:{bad                  |
      | enroll:unrevoke:{bad                |
      | enroll:update:{bad                  |
      | enroll:delete:{bad                  |
      | enroll:fetch:{bad                   |
      | enroll:list:{bad                    |
      | enroll:link                         |
      | enroll:listns                       |
      | enroll:infons                       |
      | enroll:foobar                       |
      | enroll:status:{bad                  |

  Scenario: A login-only command from another atServer that has completed pol is refused and closes the connection
    Given another atServer's connection to @alice's atServer that has completed pol
    When it sends update:public:phone.wavi@alice 1
    Then the atServer answers AT0401, then closes the connection

  Scenario: A refused pol is answered and closes the connection
    Given a connection to @alice's atServer from which @bob's atServer has asked from:@bob
    When it sends pol, and the signature @bob's atServer holds for it does not verify
    Then the atServer answers AT0401, then closes the connection

  Scenario: A scan naming another atSign without a login is refused and closes the connection
    Given a connection to @alice's atServer that has not logged in
    When it sends scan:@bob
    Then the atServer answers AT0401, then closes the connection

  Scenario Outline: An enroll operation that needs an enrollment is refused on a connection that logged in without one, which stays open
    Given a connection to @alice's atServer that has logged in with cram
    When it sends <command>
    Then the atServer answers AT0009
    And the connection stays open

    Examples:
      | command            |
      | enroll:listns:wavi |
      | enroll:infons:wavi |

  @race
  Scenario Outline: A command sent behind a refused one is not run
    Given <connection>
    When it sends, in one write, <refused> and then <behind>
    Then the atServer answers AT0401, then closes the connection
    And <behind> is not run

    Examples:
      | connection                                       | refused                          | behind      |
      | a connection that has not logged in              | update:public:phone.wavi@alice 1 | from:@alice |
      | a connection that has not logged in              | scan:@bob                        | from:@alice |
      | another atServer's connection that completed pol | update:public:phone.wavi@alice 1 | a notify    |
