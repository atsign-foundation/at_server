Feature: An atServer continues its handshake with another atServer only when the answer to from: carries a session name of the issued form

  When one atServer dials another it sends from:<its own Atsign>, and the answer carries a session name and a
  challenge. The dialling atServer signs the challenge and keeps the proof for 60 seconds under the session name,
  where the dialled atServer reads it. A session name is an underscore, a UUID in lower case, and the dialling
  atServer's own Atsign.

  Forgery and impersonation: the answer to from: is written by whoever answers at the dialled address. These
  scenarios answer for the session name; the challenge is answered by the challenge that names its verifier.
  Replay: a session name of the issued form sent again names only a 60-second proof record of the same form.
  Races: none; the check reads only the answer and the atServer's own Atsign.
  DoS: a refusal does less work than an acceptance (no signature, no store write).

  Scenario: A session name of the issued form is accepted
    Given @alice's atServer has dialled @bob's atServer and sent from:@alice
    When the answer is proof:_<a UUID>@alice:<a challenge>
    Then @alice's atServer signs the challenge
    And keeps the proof for 60 seconds as public:_<that UUID>@alice
    And sends pol

  Scenario Outline: An answer whose session name is not of the issued form ends the handshake
    Given @alice's atServer has dialled @bob's atServer and sent from:@alice
    When the answer is proof:<session name>:<a challenge>
    Then the handshake fails as it does when no answer arrives
    And nothing is signed and pol is not sent
    And @alice's atServer's records are as they were

    Examples:
      | session name                |
      | session1@alice              |
      | _<a UUID>@bob               |
      | _<a UUID>                   |
      | x_<a UUID>@alice            |
      | _<a UUID>@alice.wavi        |
      | __<a UUID>@alice            |
      | _<a UUID in capitals>@alice |
      | (empty)                     |

  Scenario: An answer that carries no session name ends the handshake
    Given @alice's atServer has dialled @bob's atServer and sent from:@alice
    When the answer is proof:<a challenge>
    Then the handshake fails as it does when no answer arrives
    And nothing is signed and pol is not sent
