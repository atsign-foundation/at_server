Feature: An answer from another atServer

  For each request an atServer sends to another atServer (to:, from:, pol, lookup, scan, info:brief, notify),
  it takes one line as the answer and keeps nothing else the other atServer sends. The answer is the text up to
  the first line end, without a prompt in front of it or white space around it. What arrives after that line
  end, or between requests, is dropped as it arrives.

  The answer to pol is the one answer with no line end: it is the prompt naming this atServer, and is complete
  as soon as that text has arrived. An error: answer to pol is a line like any other.

  Races: the other atServer chooses when its bytes arrive. Text it sends after an answer is dropped if it
  arrives before the next request is sent, and is read as its answer to that request if it arrives after. It
  could give that answer anyway, so it gains nothing. An atServer of an earlier version can answer with an
  error of several lines; it writes them at once, and if they still arrive apart, with the next request already
  sent, that request fails and the connection is closed.
  Replay: an answer sent again can only be read as that atServer's answer to a later request on its own
  connection.
  DoS: an atServer holds at most one line of 10,240,000 bytes for a connection to another atServer, and nothing
  between requests.
  Forgery: text after the first line end reaches no client and no error message.
  Impersonation: none arises; which atServer an answer comes from is settled by the connection it arrives on.

  Scenario Outline: An answer from another atServer is its first line
    Given @bob's atServer answers a lookup with "<first>", a line end, "second line", a line end and its prompt
    When @alice's atServer looks up a key at @bob's atServer
    Then the result is that of "<first>" alone
    And the next lookup on that connection gets its own answer

    Examples:
      | first                  |
      | data:value             |
      | error:AT0015-not found |

  Scenario: An answer is read as soon as its line end arrives
    Given @bob's atServer answers a lookup with "data:value" and a line end, and sends no prompt
    When @alice's atServer reads the answer
    Then the result is "value" without waiting

  Scenario: An answer is the same however its bytes arrive
    Given @bob's atServer answers two lookups, each with a data: line and its prompt
    When the bytes are split at any point, including the first prompt arriving after the second lookup is sent
    Then each lookup gets its own answer

  Scenario: The answer to pol is the prompt naming this atServer
    Given @bob's atServer answers pol with "@alice@", split at any point
    When @alice's atServer reads the answer
    Then the handshake is complete

  Scenario: An answer to pol that is not this atServer's prompt fails the handshake
    Given @bob's atServer answers pol with "@carol@"
    When @alice's atServer reads the answer
    Then the handshake fails and the connection to @bob's atServer is closed

  Scenario: What another atServer sends between requests is not kept
    Given @bob's atServer has answered a lookup
    When it sends 20,000,000 more characters before the next lookup
    Then @alice's atServer holds none of them
    And the next lookup gets its own answer

  Scenario: An answer that is not data: or error: fails the request
    Given @bob's atServer answers a lookup with a blank line, or with "hello" and a line end
    When @alice's atServer reads the answer
    Then the lookup fails and the connection to @bob's atServer is closed

  Scenario: An answer longer than the bound fails the request
    Given @bob's atServer answers a lookup with more than 10,240,000 bytes and no line end
    When @alice's atServer reads the answer
    Then the lookup fails and the connection to @bob's atServer is closed

  Scenario: An error answer is one line
    Given a request that fails with an error whose text has several lines
    When the atServer answers it
    Then the answer is one error: line and the prompt
