# Verification exceptions

These narrow exceptions preserve evidence; never rewrite commits or turn an old FAIL into PASS.
Record the relevant command output, commits and explicit user approval in the story log.
The ordinary stop rules remain in force until the user approves the specific exception.

## Static-check evidence

A fix for an observed failing static check needs no new test commit only when the log identifies
the exact command, failing diagnostic, fix commit and passing rerun. Limit the fix to that
diagnostic; production behavior changes still require a red test. Run the full test command
afterward. The verifier checks the actual evidence, not the log alone.

## Approved assertion correction

Stop before changing a committed test. Show the exact original assertion, why it is defective,
the proposed replacement and its coverage implications; obtain explicit approval for that change.
Preserve the original commits. Commit the correction separately, retain or improve the meaningful
coverage, and rerun the focused and full checks. Never alter a red test to make its paired code
commit green. The independent verifier checks the complete diff, approval, original and replacement
assertions, and coverage; missing evidence or weaker coverage is not PASS.

## Characterization test

A test for existing behavior may pass immediately. Label it characterization, record the passing
output and commit, and do not represent it as red evidence or use it to justify untested new code.
Tests for changed behavior still require the normal red-to-green cycle.

## Retrospective reassessment

For an in-progress story, obtain explicit user approval to apply these rules retrospectively. Keep
all previous verdicts, commits, failures and approvals as history; record their references and the
new review request. A fresh read-only verifier applies all criteria, security checks and these
exceptions to the actual evidence and reports its own verdict. Missing or ambiguous evidence means
NEEDS DECISION; an unresolved violation means FAIL. Approval never guarantees PASS or a merge.
