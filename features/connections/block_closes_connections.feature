Feature: Blocking an atSign closes the connections its atServer holds

  A block says that the other atSign's atServer may not act on this
  atSign. It holds from the moment config:block:add is answered, for every
  connection, not only for the next from:. So a config:block:add that is
  answered data:success closes every inbound connection whose last answered
  from: named one of the atSigns it blocks, whether or not that connection
  went on to send pol. A connection that has since logged in as this
  atServer's own atSign is kept. The atServer writes nothing about the block
  to a connection it closes this way; a WebSocket connection is sent its
  close frame, after any answer already waiting to be sent. Unblocking and
  listing close nothing, a block removes nothing already stored, and this
  atServer's own connections out to the blocked atSign are left as they are.

  Races: the block is stored before any connection is closed, and pol
  reads the block list before it proves a connection. So a from: that
  overlaps the block is refused, or has its connection closed once it is
  answered, or is refused at its pol. A command of the blocked atSign's
  that is already running when the block is stored may still take effect,
  and may or may not be answered; nothing sent after it on that connection
  is run.
  Replay: a repeated config:block:add finds no connection to close and is
  answered as before.
  DoS: each successful config:block:add makes one pass over the inbound
  connections, and only a connection with authority over the atSign's
  whole keyspace can send it.
  Forgery: the atSigns whose connections close are those named in a
  command that passed the authority check config:block already makes.
  Impersonation: a connection's from: atSign is proved by certificate and
  pol, or only claimed when pol has not been sent; closing one that only
  claimed it closes nothing that atSign's atServer had proved.

  Background:
    Given @alice's atServer
    And a connection that may send config:block

  Scenario: A block closes the connection the blocked atSign's atServer has proved
    Given a connection that sent from:@bob and then a valid pol
    When config:block:add:@bob is answered data:success
    Then that connection is closed with nothing written on it

  Scenario: A connection that has sent from: and not yet pol is closed too
    Given a connection that sent from:@bob and has not sent pol
    When config:block:add:@bob is answered data:success
    Then that connection is closed with nothing written on it

  @race
  Scenario: A from: still running when the block is stored cannot complete pol
    Given a connection whose from:@bob has passed the block list and is not yet answered
    When config:block:add:@bob is answered data:success
    And the from: is then answered and the connection sends pol
    Then the pol is refused as a blocked atSign's from: is, and the connection is closed

  Scenario: The next from: naming the blocked atSign is refused
    Given config:block:add:@bob was answered data:success
    When a new connection sends from:@bob
    Then it is refused as a blocked atSign is

  Scenario: Connections of other atSigns, and the atSign's own, stay open
    Given a connection that sent from:@dave and then a valid pol
    And a connection that sent from:@bob and has since logged in as @alice
    When config:block:add:@bob is answered data:success
    Then both connections stay open, as does the one that sent the command

  Scenario: A command naming several atSigns closes the connections of each
    Given a connection that sent from:@bob and then a valid pol
    And a connection that sent from:@dave and then a valid pol
    When config:block:add:@bob @dave is answered data:success
    Then both connections are closed

  Scenario: A config:block:add that is refused closes nothing
    Given a connection that sent from:@bob and then a valid pol
    When a connection that may not send config:block sends config:block:add:@bob
    Then the command is refused
    And the connection from @bob stays open

  Scenario: Unblocking and listing close nothing
    Given a connection that sent from:@bob and then a valid pol
    When config:block:remove:@bob and config:block:show are answered
    Then the connection from @bob stays open

  Scenario: Notifications already received from the blocked atSign stay
    Given a notification from @bob that @alice's atServer has stored
    When config:block:add:@bob is answered data:success
    Then that notification is still stored

  Scenario: The atServer's own connections to the blocked atSign are left alone
    Given @alice's atServer holds a connection it opened to @bob's atServer
    When config:block:add:@bob is answered data:success
    Then that connection is not closed
