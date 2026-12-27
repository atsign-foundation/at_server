Feature: How long a command may be before login

  A command is at most 65,536 bytes until its connection has authenticated, by pkam or cram as a client or by
  pol as another atServer, and at most 10,240,000 bytes after. The count is of the bytes buffered and not yet
  taken, so it includes the line end and anything sent behind the command without waiting for its answer. Over a
  WebSocket the count includes the frames that carry the command, and a command is refused as soon as it passes
  the limit, whether or not its message has ended. A command over its limit is answered AT0005 and the connection
  is closed. A client that logs in waits for the answer to the login before it sends a longer command.

  Races: a long command sent behind a login without waiting for its answer can arrive before the connection is
  authenticated, and is then held to the limit before login.
  Replay: none arises; the check reads only the bytes in hand and whether the connection has authenticated.
  DoS: a connection that has not authenticated has at most 65,536 bytes of command buffered for it, over TLS or a
  WebSocket; over a WebSocket, that is beside what one read brings after the end of a message.
  Forgery: none arises; the bytes are counted as they arrive, whatever they say.
  Impersonation: the larger limit applies only to a connection the atServer has itself authenticated.

  Scenario: A command over 65,536 bytes is refused before login
    Given a connection to @alice's atServer that has not authenticated
    When it sends 65,537 bytes with no line end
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
