Feature: How long a command may be before login

  A command is at most 65,536 bytes until its connection has authenticated, by pkam or cram as a client or by
  pol as another atServer, and at most 10,240,000 bytes while its connection is authenticated. An enroll:request
  sent before login is held to 65,536 bytes like any other command. Another atServer that has completed pol has
  the same limit as a logged-in client, because a notify: it sends carries a value.

  The count is of the bytes buffered and not yet taken, so it includes the line end and anything sent behind the
  command without waiting for its answer. Over a WebSocket every frame counts, ping and pong frames included,
  until the next message ends, so a connection that sends only such frames reaches its limit; and a command is
  refused as soon as it passes the limit, whether or not its message has ended.

  A command over its limit is refused: the atServer writes AT0005 and closes the connection without reading the
  rest of the command, so a client that is still sending may see only the close. A client that logs in waits for
  the answer to the login before it sends a longer command.

  Races: a long command sent behind a login without waiting for its answer can arrive before the connection is
  authenticated, and is then held to the limit before login.
  Replay: none arises; the check reads only the bytes in hand and whether the connection has authenticated.
  DoS: a connection that has not authenticated has at most 65,536 bytes of command buffered for it, over TLS or a
  WebSocket; over a WebSocket, that is beside what one read brings after the end of a message.
  Forgery: none arises; the length check reads only the count of the bytes. The first bytes of a command are
  still checked for a verb the connection may send.
  Impersonation: the larger limit applies only to a connection the atServer has itself authenticated.

  Scenario: A command over 65,536 bytes is refused before login
    Given a connection to @alice's atServer that has not authenticated
    When it sends a pkam: command of 65,537 bytes with no line end
    Then the answer is error:AT0005
    And the atServer closes the connection

  Scenario: A command over 65,536 bytes is refused before login over a WebSocket
    Given a WebSocket connection to @alice's atServer that has not authenticated
    When it sends 65,537 bytes of a text message that has not ended
    Then the answer is error:AT0005
    And the atServer closes the connection

  Scenario: A post-quantum enroll:request with 200 namespaces is accepted before login
    Given a connection to @alice's atServer that has not authenticated
    When it sends an enroll:request of 27,638 bytes with a valid OTP
    Then the answer is data: with an enrollment id

  Scenario: A long command may follow the answer to a login
    Given a connection to @alice's atServer whose pkam: has been answered data:success
    When it sends an update: with a value of 1,000,000 bytes
    Then the answer is data: with a commit id

  Scenario: Another atServer may send a long command once it has completed pol
    Given a connection to @alice's atServer on which @bob's atServer has completed pol
    When it sends a notify: with a value of 1,000,000 bytes
    Then the answer is data:success

  Scenario: A command over 10,240,000 bytes is refused after login
    Given a connection to @alice's atServer whose pkam: has been answered data:success
    When it sends an update: command of 10,240,001 bytes with no line end
    Then the answer is error:AT0005
    And the atServer closes the connection
