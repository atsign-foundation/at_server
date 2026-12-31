Feature: A from: naming another atSign proves its certificate before the block list is read

  Where an atServer requires a client certificate, a from: naming another atSign has the connection's
  certificate checked against the host the atDirectory gives for that atSign's atServer, and only then is
  the block list read. Where it requires none, the block list is read with no certificate check.

  Threats.
  @impersonation: a from: naming another atSign is answered about that atSign's block-list entry only after
  the connection has presented a certificate for the host of that atSign's atServer.
  @race: none arises; each check reads only the connection's own certificate, the atDirectory's answer and
  the block list, and no record is stored before either refusal.
  @replay: none arises; each connection proves its certificate in its own TLS handshake, and no challenge is
  issued before either refusal.
  @dos: the atServer address of the named atSign is looked up before the block list is read, listed or not;
  an address found is cached for an hour, a lookup is bounded in time, either refusal closes the connection,
  and the number of inbound connections is limited. A lookup that fails is answered with its own error,
  listed or not, and the connection is kept.
  @forgery: none arises; the certificate is the one the TLS handshake received and the host is the one the
  atDirectory gives, and the command supplies only the atSign.

  Scenario: A from: with no acceptable certificate is answered the same, blocked or not
    Given @alice's atServer, which requires a client certificate and has @bob on its block list
    When a connection whose certificate is not that of @bob's atServer sends from:@bob
    Then it is answered AT0401, as it would be were @bob not on the list

  Scenario: A blocked atSign that proves its certificate is refused as blocked
    Given @alice's atServer, which requires a client certificate and has @bob on its block list
    When @bob's atServer, presenting its certificate, sends from:@bob
    Then it is answered AT0013
