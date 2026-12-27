Feature: notify:all is retired

  An atServer no longer serves notify:all. A notify:all from a client that
  has authenticated, or from another atServer that has completed pol, is
  refused with AT0003, saying to send notify: to each recipient, whatever
  follows it. Nothing is stored or sent, and the connection stays open. A
  batch carrying one is refused whole. info and info:brief list notify.all
  as Retired.

  Races: the refusal reads only the command.
  Replay: nothing is stored or sent, so a resent one is refused again.
  Load: a refused notify:all is not parsed and reaches no key or
  notification, however long it is.
  Forgery: whatever recipients or sender it names, nothing is stored or sent.
  Impersonation: a client and another atServer are refused the same way.

  Scenario Outline: notify:all is retired
    Given <who> on a connection to @alice's atServer
    When it sends notify:all:@alice,@carol:phone.wavi<owner>:v
    Then the answer is error:AT0003, saying to send notify: to each recipient
    And nothing is stored or sent
    And the connection stays open

    Examples:
      | who                                      | owner  |
      | @alice's authenticated client            | @alice |
      | @bob's atServer, which has completed pol | @bob   |

  Scenario Outline: info lists notify.all as Retired
    When @alice's authenticated client sends <verb>
    Then its features list notify.all with status Retired

    Examples:
      | verb       |
      | info       |
      | info:brief |
