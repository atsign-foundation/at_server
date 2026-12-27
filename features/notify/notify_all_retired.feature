Feature: notify:all is retired

  An atServer no longer serves notify:all. notify:all, and anything that
  begins notify:all:, from a client that has authenticated, or from another
  atServer that has completed pol, is refused with AT0003, saying to send
  notify: to each recipient. Nothing is stored or sent, and the connection
  stays open. A connection that has not authenticated is answered as for any
  notify. A batch carrying one is refused whole. info and info:brief list
  notify.all as Retired.

  Races: the refusal reads only the command.
  Replay: nothing is stored or sent, so a resent one is refused again.
  DoS: a refused notify:all is not parsed and reaches no key or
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

  Scenario: notify:all before login is answered as any notify before login
    Given a connection to @alice's atServer that has not authenticated
    When it sends notify:all:@bob:phone.wavi@alice:v
    Then the answer is error:AT0401, as for notify:@bob:phone.wavi@alice:v
    And nothing is stored or sent
    And the connection stays open

  Scenario Outline: Only notify:all itself is retired
    Given a connection to @alice's atServer from @alice's authenticated client,
      or from @bob's atServer, which has completed pol
    When it sends <command>
    Then the answer is error:AT0003, <saying>
    And nothing is stored or sent
    And the connection stays open

    Examples:
      | command                            | saying                                   |
      | notify:all                         | saying to send notify: to each recipient |
      | notify:all:                        | saying to send notify: to each recipient |
      | notify:all:@bob:phone.wavi@alice:v | saying to send notify: to each recipient |
      | notify:allergies.wavi@alice:v      | giving the ordinary notify syntax error  |

  Scenario Outline: info lists notify.all as Retired
    When @alice's authenticated client sends <verb>
    Then its features list notify.all with status Retired

    Examples:
      | verb       |
      | info       |
      | info:brief |
