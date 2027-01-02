Feature: A scan of another atSign lists the names the client may look up

  scan:@bob, sent by @alice's client, asks @bob's atServer for the names of
  the keys @bob shares with @alice. @alice's atServer answers with the names
  the connection is authorised to look up, in the order @bob's atServer gave
  them. Each name is judged as lookup judges it: as a key shared with @alice,
  by the connection's own grants. A name with no namespace is listed only
  where lookup allows it. A pattern in the scan is passed on to @bob's
  atServer as it is. A data: answer that is not a JSON list of names is an
  error to the client, AT0011, whatever the connection, and none of it is
  quoted to the client. An answer that does not start data:, an error: answer
  among them, is an error too, and that error may quote or relay it.

  Races: the enrollment's grants are read once @bob's atServer has answered,
  so an enrollment that stops being approved meanwhile is listed nothing.
  Replay: none arises; the scan carries nothing that proves anything.
  DoS: @bob's atServer chooses the answer, which is at most 10,240,000 bytes.
  Judging it takes time in proportion to its length. The grants are read once
  for all its names, and no name costs a read of the store.
  Forgery: the names are as @bob's atServer gave them, and a listed name is
  only a name: reading its record is a lookup of its own.
  Impersonation: the grants are those of the enrollment the connection
  authenticated as, never taken from the request or from the answer.

  Scenario Outline: A client is listed the names it may look up
    Given <connection>
    And @bob's atServer answers a scan with plan.wavi@bob, msg.chat.wavi@bob, plan.buzz@bob, phone@bob and shared_key@bob
    When the connection sends scan:@bob
    Then it is answered <names>

    Examples:
      | connection                                                        | names                                                                         |
      | a connection authenticated as an enrollment holding wavi, rw      | plan.wavi@bob, msg.chat.wavi@bob and shared_key@bob                           |
      | a connection authenticated as an enrollment holding wavi, r       | plan.wavi@bob, msg.chat.wavi@bob and shared_key@bob                           |
      | a connection authenticated as an enrollment holding chat.wavi, rw | msg.chat.wavi@bob and shared_key@bob                                          |
      | a connection authenticated as an enrollment holding *, rw         | plan.wavi@bob, msg.chat.wavi@bob, plan.buzz@bob, phone@bob and shared_key@bob |
      | a CRAM connection                                                 | plan.wavi@bob, msg.chat.wavi@bob, plan.buzz@bob, phone@bob and shared_key@bob |

  Scenario: A scan that finds no name the client may look up answers an empty list
    Given a connection authenticated as an enrollment holding only wavi
    And @bob's atServer answers a scan with plan.buzz@bob
    When the connection sends scan:@bob
    Then it is answered data:[]

  Scenario: A pattern is passed on to the other atSign's atServer as it is
    Given a connection authenticated as an enrollment holding only wavi
    When it sends "scan:@bob ^plan.*"
    Then @alice's atServer sends "scan ^plan.*" to @bob's atServer

  @forgery
  Scenario Outline: An answer that is not a list of names is an error to the client
    Given <connection>
    And @bob's atServer answers a scan with data:<answer>
    When the connection sends scan:@bob
    Then it is answered AT0011, in words that quote nothing of that answer
    And the connection stays open

    Examples:
      | connection                                                    | answer              |
      | a connection authenticated as an enrollment holding only wavi | hello               |
      | a connection authenticated as an enrollment holding only wavi | {"a":1}             |
      | a connection authenticated as an enrollment holding only wavi | null                |
      | a connection authenticated as an enrollment holding only wavi | ["plan.wavi@bob",1] |
      | a CRAM connection                                             | hello               |
      | a CRAM connection                                             | {"a":1}             |
      | a CRAM connection                                             | ["plan.wavi@bob",1] |
