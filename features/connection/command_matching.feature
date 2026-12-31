Feature: How an atServer reads a command

  An atServer reads one command per line. A command is at most 65,536 bytes until its connection has
  authenticated, as a client or as another atServer, and at most 10,240,000 bytes after. A command that holds
  a carriage return or another line terminator inside it is a syntax error, except that another atServer's
  text notification is dropped whatever it holds, and one whose key is not a well-formed atKey is dropped
  whatever its key holds. Only a command that carries a value (update:, update:json:, notify:, batch:, enroll:
  with its parameters) may be longer than 262,144 characters, and then everything before its value fits within
  the first 262,144. What follows messageType:text: counts as a value. A verb, its
  sub-verb and the scopes public: and cached: are read exactly as written; every other word of a command is read
  in any letter case and means the same. Text that a command has no place for is a syntax
  error, never ignored. The time and memory an atServer spends recognising a command do not grow faster than
  the command's length.

  A record's value is at most 10,230,000 bytes (see keys/value_size_bound.feature).

  Threats.
  @dos: the byte limits are checked before a command is read, and before login where they apply; the 262,144
  limit is checked once the command has been read, which takes time in proportion to its length; none adds
  state.
  @forgery: a command is split from its value only where the verb's own syntax puts the value, so no part of a
  value is read as a field of the command or the reverse; a command with a line terminator inside it is
  refused or dropped, so one command is never read as two.
  @race, @replay, @impersonation: none arise; each check reads only the command in hand and whether its
  connection has authenticated.

  Scenario Outline: A long value is read whole
    Given @alice's client is authenticated to @alice's atServer
    When it sends <command> with a value of <size> characters
    Then the answer is not an error
    And the value stored or sent is the value given, character for character

    Examples:
      | command                           | size       |
      | update: for phone.wavi@alice      | 262,145    |
      | update: for phone.wavi@alice      | 10,230,000 |
      | update:json: for phone.wavi@alice | 5,000,000  |
      | notify: for @bob:phone.wavi@alice | 5,000,000  |

  Scenario Outline: A command that carries no value is at most 262,144 characters
    Given @alice's client is authenticated to @alice's atServer
    When it sends <command> made 2,000,000 characters long by its <part>
    Then the answer is error:AT0003
    And the connection stays open
    And info:brief on that connection is answered

    Examples:
      | command        | part  |
      | llookup:       | key   |
      | delete:        | key   |
      | scan           | regex |
      | update:meta:   | key   |
      | notify:status: | id    |

  Scenario: Everything before a long command's value fits within the first 262,144 characters
    Given @alice's client is authenticated to @alice's atServer
    When it sends update: whose key and metadata are 300,000 characters long, before a value
    Then the answer is error:AT0003

  Scenario Outline: A line terminator inside a command is a syntax error
    Given <who> on a connection to @alice's atServer
    When it sends <command> with a <terminator> inside it
    Then the answer is error:AT0003

    Examples:
      | who                                 | command        | terminator      |
      | a client that has not authenticated | pkam:          | carriage return |
      | @alice's authenticated client       | notify:        | carriage return |
      | @alice's authenticated client       | update:        | U+2028          |
      | @alice's authenticated client       | llookup:       | carriage return |
      | @alice's authenticated client       | notify:list:   | carriage return |
      | @alice's authenticated client       | notify:remove: | carriage return |
      | @alice's authenticated client       | enroll:listns: | U+2028          |

  Scenario: A line ended with a carriage return and a line feed is read
    Given @alice's client is authenticated to @alice's atServer
    When it sends update:phone.wavi@alice hello, ended with a carriage return and a line feed
    Then the answer is not an error
    And phone.wavi@alice holds hello, without the carriage return

  Scenario Outline: The scopes public: and cached: are read only as written
    Given @alice's client is authenticated to @alice's atServer
    When it sends <command>
    Then the answer is error:AT0003
    And nothing is stored, deleted or sent

    Examples:
      | command                                       |
      | update:PUBLIC:phone.wavi@alice v              |
      | update:meta:Public:phone.wavi@alice:ttl:60000 |
      | delete:CACHED:@bob:phone.wavi@alice           |
      | llookup:PUBLIC:phone.wavi@alice               |
      | lookup:PUBLIC:phone.wavi@bob                  |
      | notify:@bob:PUBLIC:phone.wavi@alice:v         |

  Scenario Outline: Any other word of a command means the same in any letter case
    Given @alice's client is authenticated to @alice's atServer
    When it sends <command>
    Then <outcome>

    Examples:
      | command                                | outcome                                               |
      | update:TTL:60000:phone.wavi@alice v    | phone.wavi@alice has a ttl of 60000                   |
      | scan:showHidden:TRUE                   | hidden keys are listed                                |
      | lookup:bypassCache:TRUE:phone.wavi@bob | @alice's atServer asks @bob's, whatever it has cached |

  Scenario Outline: A scope is read only where a scope can be
    Given @alice's atServer holds @republic:phone.wavi@alice
    When @alice's authenticated client sends <command>
    Then <outcome>

    Examples:
      | command                            | outcome                                                      |
      | llookup:@republic:phone.wavi@alice | it gets that record's value                                  |
      | delete:@republic:phone.wavi@alice  | @alice's atServer no longer holds @republic:phone.wavi@alice |
      | notify:@bob:publicity.wavi@alice:v | @bob is notified of @bob:publicity.wavi@alice                |

  Scenario Outline: A key's name may be one letter
    Given @alice's atServer holds @bob:x@alice
    When @alice's authenticated client sends <command>
    Then the answer is not an error

    Examples:
      | command                            |
      | update:@bob:x@alice v              |
      | update:meta:@bob:x@alice:ttl:60000 |
      | llookup:@bob:x@alice               |
      | notify:@bob:x@alice:v              |
      | delete:@bob:x@alice                |

  Scenario Outline: A key holds no blank
    Given @alice's client is authenticated to @alice's atServer
    When it sends <command>
    Then the answer is error:AT0003

    Examples:
      | command                                           |
      | llookup:my key.wavi@alice                         |
      | lookup:my key.wavi@bob                            |
      | delete:my key.wavi@alice                          |
      | update:meta:my key.wavi@alice:ttl:60000           |
      | update:my key.wavi@alice v                        |
      | plookup:my key.wavi@bob                           |
      | notify:@bob:my key.wavi@alice:v                   |
      | notify:@bob:my key.wavi@alice:v, its blank U+2009 |
      | llookup:  @alice, its key two spaces              |
      | notify:@bob:  @alice:v, its key two spaces        |

  Scenario Outline: A number has at most 18 digits
    Given @alice's client is authenticated to @alice's atServer
    When it sends <command> with the number 1000000000000000000, which has 19 digits
    Then the answer is error:AT0003
    And the connection stays open

    Examples:
      | command                                      |
      | update:ttl:<number>:phone.wavi@alice v       |
      | update:ttr:<number>:phone.wavi@alice v       |
      | notify:ttln:<number>:@bob:phone.wavi@alice:v |
      | sync:from:<number>                           |
      | monitor:<number>                             |
      | noop:<number>                                |
      | otp:get:ttl:<number>                         |

  Scenario: A number of 18 digits is read
    Given @alice's client is authenticated to @alice's atServer
    When it sends sync:from:999999999999999999
    Then the answer is not an error

  Scenario Outline: Text that a command has no place for is a syntax error
    Given @alice's client is authenticated to @alice's atServer
    When it sends <command>
    Then the answer is error:AT0003
    And nothing is listed, stored or removed

    Examples:
      | command               |
      | enroll:list:pending   |
      | enroll:list:          |
      | notify:list phone     |
      | notify:list:2026-foo  |
      | notify:remove:abc def |
      | sync:from:5:limit:x   |
      | scan:bogus:scan       |

  Scenario Outline: The colon before enroll's parameters may be left out
    Given @alice's client is authenticated to @alice's atServer
    When it sends <command>
    Then the answer is data: with the pending enrollments

    Examples:
      | command                                            |
      | enroll:list:{"enrollmentStatusFilter":["pending"]} |
      | enroll:list{"enrollmentStatusFilter":["pending"]}  |

  Scenario: A notify:list filter is everything after the dates
    Given @alice's atServer holds notifications of @alice:phone.wavi@bob and @alice:email.wavi@bob
    When @alice's client sends notify:list:@alice:phone
    Then only the notification of @alice:phone.wavi@bob is listed

  Scenario: keys: answers only keys:get:keyName:
    Given @alice's client is authenticated to @alice's atServer
    When it sends keys:put:self:namespace:wavi:keyName:myKey v
    Then the answer is error:AT0003

  Scenario Outline: An update: names the key's owner
    Given @alice's client is authenticated to @alice's atServer
    When it sends <command>
    Then the answer is error:AT0003
    And nothing is stored or sent

    Examples:
      | command                    |
      | update:phone.wavi v        |
      | update:public:phone.wavi v |
      | update:@bob:phone.wavi v   |
      | update:configkey v         |
      | update:_foo v              |

  Scenario Outline: A notify: carries a value only after the key's owner
    Given @alice's client is authenticated to @alice's atServer
    When it sends <command>
    Then the answer is error:AT0003
    And nothing is stored or sent

    Examples:
      | command                                  |
      | notify:@bob:phone.wavi:hello             |
      | notify:@bob:phone.wavi::hello            |
      | notify:@bob:phone.wavi:me@example.com hi |

  Scenario Outline: JSON that does not decode, or is not of the shape its verb takes, is a syntax error
    Given <who> on a connection to @alice's atServer
    When it sends <command>
    Then the answer is error:AT0003
    And nothing is stored or sent
    And the connection <connection>

    Examples:
      | who                                 | command                                                            | connection |
      | @alice's authenticated client       | update:json:{                                                      | stays open |
      | @alice's authenticated client       | update:json:{"atKey":1,"value":"v"}                                | stays open |
      | @alice's authenticated client       | update:json:{"atKey":"phone.wavi","sharedBy":"@alice","value":"v"} | stays open |
      | @alice's authenticated client       | update:json:{"atKey":"phone.wavi","value":"v","metadata":[]}       | stays open |
      | @alice's authenticated client       | batch:[1                                                           | stays open |
      | @alice's authenticated client       | batch:[1]                                                          | stays open |
      | @alice's authenticated client       | enroll:list:{                                                      | stays open |
      | @alice's authenticated client       | enroll:list:{"enrollmentStatusFilter":["unheard of"]}              | stays open |
      | @alice's authenticated client       | enroll:list:{"enrollmentStatusFilter":"pending"}                   | stays open |
      | @alice's authenticated client       | enroll:revoke:{"enrollmentId":5}                                   | stays open |
      | @alice's authenticated client       | enroll:request:{"appName":["wavi"]}                                | stays open |
      | @alice's authenticated client       | enroll:request:{"namespaces":{"wavi":1}}                           | stays open |
      | @alice's authenticated client       | from:@alice:clientConfig:{                                         | stays open |
      | @alice's authenticated client       | from:@alice:clientConfig:{"version":"3.0.0"}}                      | stays open |
      | a client that has not authenticated | enroll:request:{                                                   | closes     |
      | a client that has not authenticated | enroll:request:{"appName":1}                                       | closes     |
      | a client that has not authenticated | from:@alice:clientConfig:{                                         | closes     |
      | a client that has not authenticated | from:@alice:clientConfig:{"version":"3.0.0"}}                      | closes     |

  Scenario Outline: The key of an update:json: holds no white space
    Given @alice's client is authenticated to @alice's atServer
    When it sends an update:json: whose atKey is <what>
    Then the answer is error:AT0003
    And nothing is stored or sent
    And the connection stays open

    Examples:
      | what                                                     |
      | my key.wavi                                              |
      | two spaces                                               |
      | my\rkey.wavi, whose \r JSON decodes to a carriage return |

  Scenario Outline: JSON that holds a line terminator is a syntax error
    Given @alice's client is authenticated to @alice's atServer
    When it sends <command> with a <terminator> between two parts of its JSON
    Then the answer is error:AT0003
    And nothing is stored or sent
    And the connection stays open

    Examples:
      | command      | terminator      |
      | update:json: | carriage return |
      | batch:       | U+2028          |
      | enroll:list: | carriage return |

  Scenario: Another atServer's notification of a one-letter key is accepted
    Given @bob's atServer has completed pol on a connection to @alice's atServer
    When it sends notify:@alice:x@bob:v
    Then the answer is data:success
    And @alice's atServer stores the notification

  Scenario Outline: Another atServer's text notification is dropped, whatever it holds
    Given @bob's atServer has completed pol on a connection to @alice's atServer
    When it sends notify:id:n1:update:messageType:text: followed by <what follows>
    Then the answer is data:success
    And nothing is stored
    And @alice's atServer logs a warning naming @bob and the id n1, and no recipient
    And the connection stays open

    Examples:
      | what follows                                              |
      | @alice:hello                                              |
      | @alice:mail me@noon today                                 |
      | @alice:10::30                                             |
      | @alice: and two words with a carriage return between them |
      | @alice: and 5,000,000 characters                          |
      | hello, naming no recipient                                |

  Scenario Outline: Another atServer's notification whose key is not an atKey is dropped
    Given @bob's atServer has completed pol on a connection to @alice's atServer
    When it sends a notification to @alice of a key of @bob's that holds <what>
    Then the answer is data:success
    And nothing is stored
    And @alice's atServer logs a warning naming @bob

    Examples:
      | what                |
      | two colons together |
      | a carriage return   |
      | U+2028              |
      | a blank             |
      | only blanks         |

  Scenario Outline: A line terminator in the value of another atServer's notification is an error
    Given @bob's atServer has completed pol on a connection to @alice's atServer
    When it sends a notification to @alice of <key> of @bob's, with a carriage return in its value
    Then the answer is error:AT0003
    And nothing is stored
    And the connection stays open

    Examples:
      | key                         |
      | a well-formed key           |
      | a key that holds two colons |

  Scenario: Another atServer's notification that cannot be read is an error
    Given @bob's atServer has completed pol on a connection to @alice's atServer
    When it sends notify:unknown:5:@alice:phone.wavi@bob:v
    Then the answer is error:AT0003
    And the connection stays open

  Scenario: Recognising a command takes time in proportion to its length
    Given a connection to @alice's atServer that has not authenticated
    When it sends pkam: followed by 60,000 colons
    Then the answer is an error within 1 second
    And info:brief on another connection is answered within 1 second meanwhile

  Scenario: A passcode is read in time proportional to its length
    Given @alice's client is authenticated to @alice's atServer
    When it sends otp:put: followed by 60,000 letters and a colon
    Then the answer is error:AT0003 within 1 second
    And info:brief on another connection is answered within 1 second meanwhile
