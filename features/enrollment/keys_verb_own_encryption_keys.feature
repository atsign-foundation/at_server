Feature: keys: answers only an enrollment's own two encryption keys

  enroll:approve stores two keys for the enrollment it approves, each
  encrypted with that enrollment's APKAM symmetric key:
  <E>.default_enc_private_key.__manage@<atSign> and
  <E>.default_self_enc_key.__manage@<atSign>. On a connection
  authenticated as E, keys:get:keyName: with either name answers the stored
  value. Key names are compared folded.

  Every other keys: request is refused before the handler reads or writes
  the store. A keys:get:keyName: naming any other key, another enrollment's
  included, is refused with AT0009. Any other form is a syntax error,
  AT0003: keys:put and keys:delete in every form, the keys:get:private,
  keys:get:self and keys:get:public listings, and a keys:get that carries
  anything beside keyName, such as a visibility or a namespace. A
  connection carrying no enrollment id is refused with
  "Keys verb cannot be accessed without an enrollmentId". A connection
  whose enrollment has no record is refused with AT0009 before the key is
  read. A legacy pkam: connection authenticates as the enrollment primary,
  which enroll:approve never approved, so it has neither key and its
  keys:get finds nothing.

  Races: keys: writes nothing. A keys:get that arrives while
  enroll:approve is storing the keys finds each key or is told it does not
  exist, and a repeated keys:get finds it once it is stored. Before any
  verb handler runs, the atServer reads the connection's enrollment record
  and closes a connection whose record is missing; keys: reads the record
  again, so a record removed after that check is refused with AT0009
  before the key is read.
  Replay: no challenge or nonce is involved, and a repeated keys:get
  answers the same value.
  DoS: a request of any other form is refused without reading or writing
  the store. A keys:get of either key reads the enrollment record, and an
  answered one reads one key.
  Forgery: keys: writes nothing, and answers only the two keys
  enroll:approve stored for the enrollment the connection is authenticated
  as.
  Impersonation: the two names are built from the enrollment the connection
  authenticated as, never from the request, and a keys:get naming another
  enrollment's key is refused before anything is read.

  Scenario Outline: An enrollment reads its own encryption key by keyName
    Given enrollment E was approved, and enroll:approve stored its <key>
    And a connection is authenticated as E
    When it sends keys:get:keyName:<E>.<name>.__manage@alice
    Then it gets the value enroll:approve stored

    Examples:
      | key                       | name                    |
      | encryption private key    | default_enc_private_key |
      | self encryption key       | default_self_enc_key    |

  @forgery @impersonation
  Scenario Outline: Every other keys: request is refused before the store is read or written
    Given enrollment E was approved, and enroll:approve stored its two keys
    And a connection is authenticated as E
    When it sends <request>
    Then it is refused with <code>
    And nothing is stored, deleted or listed

    Examples:
      | request                                                                                                                                 | code   |
      | keys:put:public:namespace:__global:keyType:rsa2048:keyName:encryption_<E> <value>                                                       | AT0003 |
      | keys:put:self:namespace:__global:appName:wavi:deviceName:pixel:keyType:aes256:encryptionKeyName:encryption_<E>:keyName:myAESkey <value> | AT0003 |
      | keys:put:private:namespace:__global:appName:wavi:deviceName:pixel:keyType:aes:encryptionKeyName:myAESkey:keyName:myPrivateKey <value>   | AT0003 |
      | keys:put:public:namespace:app:keyName:__nskey <value>                                                                                   | AT0003 |
      | keys:delete:keyName:<E>.default_enc_private_key.__manage@alice                                                                          | AT0003 |
      | keys:get:private                                                                                                                        | AT0003 |
      | keys:get:self                                                                                                                           | AT0003 |
      | keys:get:public                                                                                                                         | AT0003 |
      | keys:get:keyName:<F>.default_enc_private_key.__manage@alice, enrollment F's                                                             | AT0009 |
      | keys:get:keyName:privatekey:at_secret                                                                                                   | AT0009 |
      | keys:get:self:keyName:<E>.default_self_enc_key.__manage@alice                                                                           | AT0003 |
      | keys:get:namespace:__global:keyName:<E>.default_self_enc_key.__manage@alice                                                             | AT0003 |
      | keys:get:keyName:<E>.default_enc_private_key.__manage@alice <value>                                                                     | AT0003 |

  Scenario: A connection carrying no enrollment id is refused
    Given a CRAM connection that has not sent enroll:request
    When it sends keys:get:keyName:<E>.default_self_enc_key.__manage@alice
    Then it is refused with "Keys verb cannot be accessed without an enrollmentId"
    And nothing is stored, deleted or listed

  @race
  Scenario Outline: A connection whose enrollment record is missing is refused before the key is read
    Given enrollment E was approved, and enroll:approve stored its two keys
    And a connection is authenticated as E
    And E's enrollment record <record>
    When the keys: handler is given keys:get:keyName:<E>.default_self_enc_key.__manage@alice for E
    Then <outcome>

    Examples:
      | record                 | outcome                                              |
      | is present             | it gets the value enroll:approve stored              |
      | has since been removed | it is refused with AT0009, and the key is never read |

  Scenario: A legacy pkam: connection finds no encryption key
    Given a legacy pkam: connection, which authenticates as the enrollment primary
    When it sends keys:get:keyName:primary.default_enc_private_key.__manage@alice
    Then it is told the key does not exist

  @dos
  Scenario: A refused request from an enrollment that is not approved is refused for its form
    Given enrollment E is pending
    When the keys: handler is given keys:put:public:namespace:__global:keyType:rsa2048:keyName:encryption_<E> <value> for E
    Then it is refused with AT0003, before E's record is read
