Feature: notify:status answers a logged-in client about a notification it may read

  notify:status:<id> answers what became of a notification. It needs a login.
  An enrollment that may not read the notification's key is refused with
  AT0009, in words that name the notification only by its id. An id that
  names no notification is answered data:null.

  Races: the notification is read once, and notify:status changes nothing.
  Replay: an id proves nothing; sending it again only reads the status again.
  DoS: before login it is refused without reading the notification store.
  Forgery: none arises; the status is the atServer's own record.
  Impersonation: the grants come from the login, and pol is not a login here.

  Scenario Outline: notify:status needs a login, whether or not the notification exists
    Given <connection> to @alice's atServer
    When it sends notify:status with <id>
    Then the atServer answers AT0401, then closes the connection

    Examples:
      | connection                                       | id                                   |
      | a connection that has not logged in              | the id of a notification @alice sent |
      | a connection that has not logged in              | an id that names no notification     |
      | another atServer's connection that completed pol | the id of a notification @alice sent |
      | another atServer's connection that completed pol | an id that names no notification     |

  Scenario: An enrollment that may not read a notification's key is refused in words that name the notification only by its id
    Given @alice has sent a notification of @bob:secret.buzz@alice
    And a connection authenticated as an enrollment holding only wavi
    When it sends notify:status with that notification's id
    Then the atServer answers AT0009, naming the notification only by its id
    And the connection stays open

  Scenario: An enrollment reads the status of a notification whose key it may read
    Given @alice has sent a notification of @bob:plan.wavi@alice that is still queued
    And a connection authenticated as an enrollment holding only wavi
    When it sends notify:status with that notification's id
    Then the atServer answers data:queued

  Scenario: An id that names no notification is answered null
    Given a connection authenticated as an enrollment holding only wavi
    When it sends notify:status with an id that names no notification
    Then the atServer answers data:null

  Scenario Outline: notify:fetch and notify:remove of a notification the enrollment may not read name it only by its id
    Given @alice has sent a notification of @bob:secret.buzz@alice
    And a connection authenticated as an enrollment holding only wavi
    When it sends <verb> with that notification's id
    Then the atServer answers AT0009, naming the notification only by its id

    Examples:
      | verb          |
      | notify:fetch  |
      | notify:remove |
