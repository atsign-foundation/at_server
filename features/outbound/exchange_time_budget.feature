Feature: The time an exchange with another atServer may take

  An exchange is one request an atServer sends another atServer and its answer. Every exchange has the same
  budget, the steps that open a connection included: 30 seconds in all, and 10 seconds in which nothing arrives.

  Threats.
  @dos: an atServer that stops answering holds a connection for the 10 seconds of the silence budget and no longer.
  @race, @replay, @forgery, @impersonation: none arise; the budget reads only the clock.

  Scenario: A remote atServer that goes quiet while a connection to it is opened is given up on as the same budget passes
    Given @bob's atServer answers nothing after it receives from:
    When @alice's atServer opens a connection to it for a lookup
    Then the lookup is answered with an error between 10 and 13 seconds later
    And the connection to @bob's atServer is closed
