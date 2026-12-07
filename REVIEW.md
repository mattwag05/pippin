# Review — pippin-6lmu

Intent: bead pippin-6lmu — `contacts search --email` (and the other client-side
walks) can finish inside the soft deadline having covered only part of the
store, serializing `status: ok, data: []` that is indistinguishable from "no
such card" (directly caused a duplicate contact). Done-check: "an incomplete
scan should never serialize as an indistinguishable `data: []`. The partial
field already exists for this in v4." Fix option 1 chosen: compare the
enumerated count against `store.unifiedContacts(matching:
NSPredicate(value: true))` and set timedOut/partial when the walk did not
cover the store.

Diff: 5 files (ContactsBridge.swift, ContactsBridgeSoftTimeoutTests.swift,
e2e-smoke.sh, docs/gotchas/swift.md, CHANGELOG.md), +101/-10.

| id | file:line | axis | bucket | finding | status |
| --- | --- | --- | --- | --- | --- |
| R1 | pippin/ContactsBridge/ContactsBridge.swift:19 | spec | noted | Recount basis chosen with evidence, not assumption: bead option 1 offered `unifiedContacts(matching: NSPredicate(value: true))` OR per-container totals. Live probe on a 611-card walk: TRUE-predicate recount = 611 (exact match to the walk's unified basis); per-container totals = 647 (double-counts linked cards) and would mark every walk partial. Correct variant picked; the alternative rejected for cause. | open |
| R2 | pippin/ContactsBridge/ContactsBridge.swift:21 | standards | noted | `try?` discards the recount error detail. Fail-closed to partial with the existing timedOutHint warning is the designed behavior (audit unavailable is never "complete"), and the walk path has no error channel to surface a specific error into; matches the existing `try?` idiom at StatusCommand.swift:313. | open |
| R3 | Tests/PippinTests/ContactsBridgeSoftTimeoutTests.swift:29 | tests | noted | The pure seam (`walkCoveredStore`) has 5 unit tests with expected values traced to the bead's incident store (643/312), seen red first (no member `walkCoveredStore`). The wiring (`auditedOutcome`, per-card `visited` counters) cannot be unit-tested without a real `CNContactStore`; it was verified by a temporary live probe (listWalk=611, emailHit=1, emailMiss=0, phone=0, all complete, miss authoritative) which is deleted from the tree. | open |
| R4 | pippin/ContactsBridge/ContactIndex.swift:128 | spec | noted | Same silent-truncation mechanism (Swift imports `enumerateContacts` as throws + Void) exists in `ContactIndex`'s walk. Deliberately out of scope: that walk is resume-by-offset with a persisted history token, so an audit would break its resume semantics; a contact added between runs is picked up via the token. | open |
| R5 | pippin/Commands/StatusCommand.swift:313 | spec | noted | Same mechanism in the diagnostic contacts count shown by `pippin status`/`doctor`. Out of scope: display-only count, no create/delete decision flows from it. | open |
| R6 | scripts/e2e-smoke.sh:91 | tests | noted | The 3 new e2e lines assert only the no-false-partial direction (healthy fully covered scan must have no `partial` flag). The partial-when-truncated direction cannot be injected into a real store from a shell script; it is covered by the unit seam (R3) and the live probe. The lines run against the installed binary, so they become the regression net once the fix ships in a release. | open |

Round 1 result: zero findings requiring author action. All rows are `noted`
with evidence; nothing blocks push. The historical truncation itself is not reproducible today (the
bead documents it on a 643-card store under load); the fix is verified
structurally (the Void return swallows the ObjC completion flag, so the count
is the only completion signal) and against a healthy store (no false partial).
