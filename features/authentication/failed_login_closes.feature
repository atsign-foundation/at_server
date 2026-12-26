Feature: A failed pkam or cram closes the connection

  Any pkam or cram the atServer answers with an error is followed by the
  close of that connection, once the error has been written. It makes no
  difference whether the connection had logged in before, nor why the login
  failed, with one exception: a pkam refused because the enrollment it names
  is pending leaves the connection as it was, so a client waiting for an
  approval can ask again on the same connection. A pkam or cram is any
  command that begins pkam: or cram:, well formed or not. A login that
  succeeds closes nothing, and other verbs are answered as before: one
  refused for want of a login leaves the connection open. A batch carrying
  cram or pkam is refused whole and attempts no login
  (features/batch/batch_verbs.feature), so it closes nothing either. The
  atServer does not wait for anything still unsent before it closes the
  connection, so an error queued behind answers or notifications the client
  has not taken is dropped with them; a client that needs the error waits
  for its earlier answers, and reads what it has been sent, before it sends
  its login.

  Races: a command the client sent behind the failed login is not run, since
  nothing is dispatched onto a closed connection. A push that meets the
  connection once it is closed is not written.
  Replay: each login answers a single-use challenge that only its own
  connection can use. A login refused at or after the check of its signature
  or digest has spent it. One refused before that check, such as for the
  state of the enrollment it names or as not well formed, leaves it unspent
  until it expires; that refusal closes the connection, which then takes no
  further login, except after a pending refusal, where the client can send
  the same pkam again.
  DoS: a failed login costs its sender a new connection for the next try, and
  the atServer keeps nothing for the closed one but its access log entries
  and an unspent challenge, which answers no other connection, stops being
  accepted after a minute and is removed with the other expired records. A
  pending refusal is the exception: it checks no signature, spends nothing
  and leaves the connection open, so anyone who can connect and names a
  pending enrollment's id can repeat it on one connection.
  Forgery and impersonation: a connection carries the one authentication it
  made. A failed attempt to make another ends the connection, so nothing
  survives from the earlier one; after a pending enrollment's refusal the
  connection is as it was before the attempt.

  Scenario Outline: A pkam the atServer refuses is answered and closes the connection
    Given a connection to @alice's atServer that <earlier>
    When it sends from:@alice and then a pkam that <fails because>
    Then the atServer answers <error>, then closes the connection

    Examples:
      | earlier                       | fails because                                | error  |
      | has not logged in             | carries a signature that does not verify     | AT0401 |
      | has not logged in             | names an enrollment the atServer has none of | AT0028 |
      | has not logged in             | names an enrollment that was denied          | AT0025 |
      | has not logged in             | names an enrollment that was revoked         | AT0027 |
      | has not logged in             | names an enrollment that has expired         | AT0028 |
      | has logged in with pkam as e1 | carries a signature that does not verify     | AT0401 |
      | has logged in with pkam as e1 | names an enrollment that was revoked         | AT0027 |
      | has logged in with cram       | carries a signature that does not verify     | AT0401 |

  Scenario: A pkam naming a pending enrollment is refused and leaves the connection open
    Given a connection to @alice's atServer that has not logged in
    When it sends from:@alice and then a pkam that names an enrollment that is pending
    Then the atServer answers AT0026
    And the connection stays open

  Scenario: A pkam sent with no challenge to answer is refused and closes the connection
    Given a connection to @alice's atServer that has sent no from:
    When it sends a pkam
    Then the atServer answers AT0401, then closes the connection

  Scenario Outline: A cram the atServer refuses is answered and closes the connection
    Given a connection to @alice's atServer that <earlier>
    When it sends from:@alice and then a cram that <fails because>
    Then the atServer answers <error>, then closes the connection

    Examples:
      | earlier                 | fails because                             | error  |
      | has not logged in       | carries the wrong digest                  | AT0401 |
      | has logged in with cram | carries the wrong digest                  | AT0401 |
      | has not logged in       | arrives when @alice's CRAM secret is gone | AT0015 |

  Scenario: A pkam or cram that is not well formed is answered and closes the connection, logged in or not
    Given a connection to @alice's atServer that has logged in with pkam
    When it sends pkam: with no signature
    Then the atServer answers AT0003, then closes the connection

  @race
  Scenario: A command sent behind a failed login is not run
    Given a connection to @alice's atServer that has logged in with pkam as e1, which may write wavi
    And public:phone.wavi@alice does not exist
    When it sends, without waiting for any answer, from:@alice, a pkam naming a revoked enrollment, and update:public:phone.wavi@alice 1
    Then the atServer answers the pkam AT0027, then closes the connection
    And public:phone.wavi@alice still does not exist

  Scenario: A login that succeeds leaves the connection open
    Given a connection to @alice's atServer that has not logged in
    When it sends from:@alice and then a valid pkam
    Then the atServer answers data:success
    And the connection stays open

  Scenario: A refusal of any other verb for want of a login leaves the connection open
    Given a connection to @alice's atServer that has not logged in
    When it sends update:public:phone.wavi@alice 1
    Then the atServer answers AT0401
    And the connection stays open

  Scenario Outline: A connection whose own enrollment is no longer approved is answered before it is closed
    Given a connection to @alice's atServer that has logged in with pkam as e1
    And e1 has since <ended>
    When it sends any command
    Then the atServer answers <error>, the error a pkam naming e1 would now get, then closes the connection

    Examples:
      | ended        | error  |
      | been revoked | AT0027 |
      | expired      | AT0028 |
