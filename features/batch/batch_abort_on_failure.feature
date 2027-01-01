Feature: A batch stops at its first failure when asked to

  batch:abortOnFailure:<json> runs its commands in order, as batch:<json>
  does, and stops after the first one whose answer is an error. That entry
  carries its error. Each entry after it carries "skipped": true and no
  response, and its command is not run. What ran before the failure stays
  done: a batch is not a transaction. Without the flag every command runs, as
  before. With or without it, the atServer checks every entry against the six
  verbs before it runs any. An atServer that honours the flag lists
  batch.abortOnFailure in the features of its info reply.

  Races: a batch's entries run one at a time, but commands on other
  connections can run between two of them, with or without the flag. The
  flag promises order and stopping, not isolation. A lock taken as the first
  entry excludes another taker because the atServer decides a second create
  of an immutable record under the per-key lock every update takes, alone or
  in a batch.
  Replay: the flag stores and consumes nothing, so a resent batch is run
  again, as any resent command is.
  DoS: the flag makes a batch do less, never more. A skipped entry costs one
  short entry in the reply.
  Forgery and impersonation: the flag changes which commands run, not who
  they run as. Each is authorized as it would be on its own over the same
  connection.

  Scenario: With abortOnFailure, the commands after the first failure are skipped
    Given a connection to @alice's atServer that has authenticated with pkam
    And public:<a>@alice, public:<b>@alice and public:<missing>@alice do not exist
    When it sends batch:abortOnFailure: of update:public:<a>@alice 1, llookup:public:<missing>@alice and update:public:<b>@alice 2
    Then the first entry carries the update's answer, the second carries AT0015, and the third is {"id":3,"skipped":true}
    And public:<a>@alice holds 1
    And public:<b>@alice does not exist

  Scenario: Without abortOnFailure, the commands after a failure still run
    Given a connection to @alice's atServer that has authenticated with pkam
    And public:<a>@alice, public:<b>@alice and public:<missing>@alice do not exist
    When it sends batch: of update:public:<a>@alice 1, llookup:public:<missing>@alice and update:public:<b>@alice 2
    Then the second entry carries AT0015, and the first and third carry their updates' answers
    And public:<b>@alice holds 2

  Scenario: With abortOnFailure, a batch in which nothing fails runs every command
    Given a connection to @alice's atServer that has authenticated with pkam
    And public:<a>@alice and public:<b>@alice do not exist
    When it sends batch:abortOnFailure: of update:public:<a>@alice 1 and update:public:<b>@alice 2
    Then both entries carry their updates' answers, and neither is skipped
    And public:<a>@alice holds 1 and public:<b>@alice holds 2

  Scenario: A lock taken first is followed by the write it guards, in one request
    Given a connection to @alice's atServer that has authenticated with pkam
    And <lock>@alice and public:<a>@alice do not exist
    When it sends batch:abortOnFailure: of update:ttl:30000:immutable:true:<lock>@alice mine and update:public:<a>@alice 1
    Then both entries carry their updates' answers
    And <lock>@alice holds mine and public:<a>@alice holds 1

  Scenario: A lock that is already held stops the write it guards
    Given a connection to @alice's atServer that has authenticated with pkam
    And <lock>@alice is an immutable record holding theirs
    And public:<a>@alice does not exist
    When it sends batch:abortOnFailure: of update:ttl:30000:immutable:true:<lock>@alice mine and update:public:<a>@alice 1
    Then the first entry carries AT0032, and the second is {"id":2,"skipped":true}
    And <lock>@alice still holds theirs
    And public:<a>@alice does not exist

  Scenario: With abortOnFailure, a batch carrying anything but the six is still refused whole
    Given a connection to @alice's atServer that has authenticated with pkam
    And public:<a>@alice does not exist
    When it sends batch:abortOnFailure: of update:public:<a>@alice 1 and monitor
    Then the atServer answers error:AT0003-Invalid syntax : a batch may carry only lookup, llookup, plookup, notify, update and delete; entry 2 is not one
    And public:<a>@alice does not exist

  Scenario Outline: Anything but abortOnFailure between batch: and the list is refused
    Given a connection to @alice's atServer that has authenticated with pkam
    And public:<a>@alice does not exist
    When it sends batch:<flag>:[{"id":1,"command":"update:public:<a>@alice 1"}]
    Then the atServer answers error:AT0003-Invalid syntax : a batch is a list of entries
    And public:<a>@alice does not exist

    Examples:
      | flag                           |
      | stopOnFailure                  |
      | abortOnFailure:abortOnFailure  |

  Scenario: The flag is read in any letter case
    Given a connection to @alice's atServer that has authenticated with pkam
    And public:<a>@alice and public:<missing>@alice do not exist
    When it sends batch:ABORTONFAILURE: of llookup:public:<missing>@alice and update:public:<a>@alice 1
    Then the first entry carries AT0015, and the second is {"id":2,"skipped":true}
    And public:<a>@alice does not exist

  Scenario: An atServer that honours abortOnFailure says so in info
    When a connection to @alice's atServer sends info
    Then the features in its reply include batch.abortOnFailure with status GA
