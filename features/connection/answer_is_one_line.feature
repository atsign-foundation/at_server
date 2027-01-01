Feature: An answer is one line

  Every answer an atServer writes to a connection, a client's or another atServer's, is one line: it holds no
  line feed and no carriage return before the line feed that ends it. The prompt follows that line feed. Two
  verbs have no such line when they succeed: pol is answered with the prompt alone, and monitor with its feed,
  each notification of which is one line.

  The plain form of lookup, llookup and plookup answers a record's value as it is, so it answers only a value
  that is one line, whether the record is this atServer's own, a cached copy, or one just looked up at another
  atServer. For any other value the answer is error:AT0011 and the connection stays open. JSON writes a line end
  as an escape, so an answer that is JSON, such as that of the all: form or of a batch, carries any value whole.
  The atServer's refresh job leaves a copy cached with ttr -1 as it is, so such a copy that is not one line stays
  until it is deleted or written again, for instance by lookup:bypassCache:true.

  An error answer keeps its code. Written as plain text, each run of line ends in its text becomes one space;
  written as JSON, they are escapes. U+2028 and U+2029 are not line ends here. An HTTP answer is not made of
  lines, and this does not apply to it.

  What an atServer takes as the answer it reads from another atServer is in
  outbound/answer_from_another_atserver.feature, and so is the scenario for the text of a request that fails,
  "An error answer is one line".

  Races: none arises; the check reads the text that is about to be written, in the step that writes it.
  Replay: none arises; the check keeps nothing from one answer to the next.
  DoS: the check takes time in proportion to the length of the answer, and a refused answer adds one warning,
  which does not hold the answer.
  Forgery: an answer the atServer writes is one line, so a client reads exactly one answer per command.
  Impersonation: none arises; the check does not change which atSign a connection acts for.

  Scenario Outline: A value that is not one line is refused in the plain form
    Given <record> whose value is "first line", a <line end> and "second line"
    When <client> sends "<command>"
    Then the answer is one line, error:AT0011 with the text "the answer to <verb> is not one line"
    And the connection stays open, and its next command gets its own answer

    Examples:
      | record                                | line end        | client                          | command                              | verb    |
      | a record @bob's atServer answers with | line feed       | @alice's client                 | lookup:phone.wavi@bob                | lookup  |
      | a record @bob's atServer answers with | carriage return | @alice's client                 | lookup:phone.wavi@bob                | lookup  |
      | a record @bob's atServer answers with | line feed       | @alice's client                 | plookup:phone.wavi@bob               | plookup |
      | a cached copy of @bob's record        | line feed       | @alice's client                 | lookup:phone.wavi@bob                | lookup  |
      | a cached copy of @bob's record        | line feed       | @alice's client                 | llookup:cached:@alice:phone.wavi@bob | llookup |
      | @alice's own record                   | line feed       | @alice's client                 | llookup:phone.wavi@alice             | llookup |
      | @alice's own record                   | carriage return | @alice's client                 | llookup:phone.wavi@alice             | llookup |
      | @alice's own public record            | line feed       | a client that has not logged in | lookup:phone.wavi@alice              | lookup  |

  Scenario Outline: A value that is not one line is answered whole as JSON
    Given <record> whose value is "first line", a line feed and "second line"
    When @alice's client sends "<command>"
    Then the answer is one line of JSON, in which the value is whole

    Examples:
      | record                                | command                                               |
      | a record @bob's atServer answers with | lookup:all:phone.wavi@bob                             |
      | a record @bob's atServer answers with | plookup:all:phone.wavi@bob                            |
      | a cached copy of @bob's record        | llookup:all:cached:@alice:phone.wavi@bob              |
      | @alice's own record                   | llookup:all:phone.wavi@alice                          |
      | @alice's own record                   | batch:[{"id":1,"command":"llookup:phone.wavi@alice"}] |

  Scenario Outline: A value of one line is answered as it is stored
    Given @alice's own record whose value is <value>
    When @alice's client sends "llookup:phone.wavi@alice"
    Then the value in the answer is the stored value, unchanged

    Examples:
      | value                               |
      | "one line"                          |
      | empty                               |
      | "first part", U+2028, "second part" |

  Scenario: A cached copy that is not one line is read whole by the all: form and refused by the plain form
    Given @alice's atServer has cached, with ttr -1, @bob's record holding "first line", a line feed and "second line"
    And @bob's record now holds "one line"
    When @alice's client sends lookup:phone.wavi@bob or llookup:cached:@alice:phone.wavi@bob, and sends it again
    Then each answer is error:AT0011
    And lookup:all: and llookup:all:cached: answer the copy, its value whole
    And lookup:meta: and llookup:meta:cached: answer its metadata
    And @bob's atServer is not asked
    When it sends lookup:bypassCache:true:phone.wavi@bob
    Then @bob's atServer is asked again, and the answer is data:one line
    And llookup:cached:@alice:phone.wavi@bob answers data:one line
    When, of another such copy, it sends delete:cached:@alice:phone.wavi@bob
    Then the copy is removed
    And lookup:phone.wavi@bob is answered data:one line

  Scenario: A scan answer that is not one line is refused
    Given @bob's atServer answers a scan with a list that holds a carriage return
    When @alice's client sends "scan:@bob"
    Then the answer is one line, error:AT0011 with the text "the answer to scan is not one line"

  Scenario: An error answer keeps its code and is one line
    Given no enrollment of @alice's has the id "first", a carriage return, a line feed and "second"
    When @alice's client sends an enroll:approve naming that id
    Then the answer is one line, error:AT0028 with the text "enrollment_id: first second is expired or invalid"

  Scenario Outline: An apskLegacy that is not one line is refused
    Given <sender>
    When it sends <command> with an apskLegacy that holds a <line end>
    Then the answer is error:AT0022 with the text "apskLegacy must be one line"
    And nothing is stored

    Examples:
      | sender                                      | command         | line end        |
      | a new device holding an OTP for @alice      | enroll:request: | line feed       |
      | a new device holding an OTP for @alice      | enroll:request: | carriage return |
      | an approved enrollment, logged in as itself | enroll:update:  | line feed       |
      | an approved enrollment, logged in as itself | enroll:update:  | carriage return |
      | an approved enrollment, logged in as itself | enroll:link:    | line feed       |
      | an approved enrollment, logged in as itself | enroll:link:    | carriage return |

  Scenario: A refused answer is logged once, without its text
    Given @alice's own record whose value is "first line", a line feed and "second line"
    When @alice's client sends "llookup:phone.wavi@alice"
    Then one warning names llookup, the session, @alice and the number of characters in the answer
    And it does not hold the text of the answer
    And nothing is logged as severe
