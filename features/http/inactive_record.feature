Feature: An HTTP GET of a public record that is not active is answered as one of a record that is not stored

  A record is active once its ttb, when it has one, has passed, and until its
  ttl, when it has one, has passed. An HTTP GET of a public record whose ttb
  has not passed, or whose ttl has passed, is answered 404, whether or not
  the atServer has yet removed the expired record.

  Races: the HTTP answer and the answer to an unauthenticated lookup change
  at the same instant, the record's availableAt itself; a GET just before it
  is answered 404 and a retry is answered 200. The HTTP answer for an
  expired record does not depend on whether the atServer has removed it yet.
  Replay: a GET authenticates nothing, and a resent one gets the answer the
  record's state gives then.
  DoS: one comparison of the clock with a record already read.
  Forgery: nothing an HTTP caller sends sets a record's ttb or ttl.
  Impersonation: HTTP has no identity; every caller gets the same answer.

  Scenario Outline: A public record is asked for before its ttb has passed
    Given @alice's atServer holds public:soon@alice with the value 42 and a ttb that has not passed
    And public:absent@alice has never been stored
    When an HTTP client sends GET <path>
    Then it is answered 404 with body 404 Not Found
    And GET <absent> is answered the same

    Examples:
      | path             | absent             |
      | /soon            | /absent            |
      | /soon?at_rt=meta | /absent?at_rt=meta |
      | /soon?at_rt=all  | /absent?at_rt=all  |

  Scenario Outline: A public record is asked for after its ttl has passed
    Given @alice's atServer holds public:offer@alice, whose ttl has passed, and has not removed it
    And public:absent@alice has never been stored
    When an HTTP client sends GET <path>
    Then it is answered 404 with body 404 Not Found
    And GET <absent> is answered the same

    Examples:
      | path              | absent             |
      | /offer            | /absent            |
      | /offer?at_rt=meta | /absent?at_rt=meta |
      | /offer?at_rt=all  | /absent?at_rt=all  |

  Scenario: A binary public record is asked for before its ttb has passed
    Given @alice's atServer holds public:logo.png@alice, a binary record whose ttb has not passed
    When an HTTP client sends GET /logo.png
    Then it is answered 404 with body 404 Not Found

  Scenario: A public record is served from the instant its ttb ends
    Given @alice's atServer holds public:soon@alice with the value 42 and a ttb that has not passed
    And GET /soon is answered 404
    When @alice's client sends update:meta:public:soon@alice:ttb:0
    Then GET /soon is answered 200 with body 42

  Scenario: Setting a ttb on a record already served withholds it
    Given @alice's atServer holds public:page@alice, and GET /page is answered 200
    When @alice's client sends update:ttb:600000:public:page@alice new
    Then GET /page is answered 404 with body 404 Not Found
