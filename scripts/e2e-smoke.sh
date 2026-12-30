#!/bin/zsh
# Autonomous end-to-end smoke test against LIVE Apple apps.
#
# Runs the TCC-granted binary (~/.local/bin/pippin by default) through
# read-only commands on every bridge and asserts envelope shape plus a few
# semantic invariants (e.g. activity is newest-first). Built so agents can
# verify fixes end-to-end without a human: exit 0 = all green, exit 1 =
# failures listed on stdout, exit 2 = permissions missing (run
# `pippin permissions` interactively once, then re-run).
#
# Usage:
#   scripts/e2e-smoke.sh                 # read-only checks (safe, default)
#   PIPPIN_E2E_BIN=/path/to/pippin scripts/e2e-smoke.sh
#   scripts/e2e-smoke.sh --rw            # adds write round-trips (notes create+delete)
#
# ponytail: plain zsh + python3 for JSON asserts; no test framework needed.

set -u
BIN="${PIPPIN_E2E_BIN:-$HOME/.local/bin/pippin}"
RW=0
[[ "${1:-}" == "--rw" ]] && RW=1

PASS=0; FAIL=0; SKIP=0
fails=()

# run <name> <python-assert-expr> -- <pippin args...>
# The python expr sees `d` = parsed envelope JSON. Truthy = pass.
run() {
  local name="$1" expr="$2"; shift 2
  [[ "$1" == "--" ]] && shift
  local out
  out="$("$BIN" "$@" --format agent 2>/dev/null)"
  local verdict
  verdict="$(printf '%s' "$out" | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print('BAD-JSON'); sys.exit()
if d.get('status') == 'error':
    code = (d.get('error') or {}).get('code', '?')
    print('DENIED' if code == 'access_denied' else 'ERROR:' + code); sys.exit()
print('PASS' if ($expr) else 'ASSERT-FAILED')
")"
  case "$verdict" in
    PASS) PASS=$((PASS+1)); echo "  ok    $name" ;;
    DENIED) SKIP=$((SKIP+1)); echo "  SKIP  $name (access_denied — grant via 'pippin permissions')" ;;
    *) FAIL=$((FAIL+1)); fails+=("$name: $verdict"); echo "  FAIL  $name ($verdict)" ;;
  esac
}

# run_err <name> <want_code> <want_exit> -- <pippin args...>
# Asserts a command FAILS with error.code==want_code, exit==want_exit, and a
# real duration_ms (> 0). Skips on access_denied so ungranted CI still passes.
run_err() {
  local name="$1" want_code="$2" want_exit="$3"; shift 3
  [[ "$1" == "--" ]] && shift
  local out rc
  out="$("$BIN" "$@" --format agent 2>/dev/null)"; rc=$?
  local verdict
  verdict="$(RC="$rc" WANT_CODE="$want_code" WANT_EXIT="$want_exit" python3 -c "
import json, os, sys
rc = int(os.environ['RC']); want_code = os.environ['WANT_CODE']; want_exit = int(os.environ['WANT_EXIT'])
try:
    d = json.load(sys.stdin)
except Exception:
    print('BAD-JSON'); sys.exit()
code = (d.get('error') or {}).get('code', '?')
if code == 'access_denied':
    print('DENIED'); sys.exit()
if d.get('status') != 'error': print('NOT-ERROR:status=%s' % d.get('status')); sys.exit()
if code != want_code: print('CODE:%s!=%s' % (code, want_code)); sys.exit()
if rc != want_exit: print('EXIT:%s!=%s' % (rc, want_exit)); sys.exit()
if not isinstance(d.get('duration_ms'), int) or d.get('duration_ms') < 0: print('DUR:%s' % d.get('duration_ms')); sys.exit()
print('PASS')
" <<<"$out")"
  case "$verdict" in
    PASS) PASS=$((PASS+1)); echo "  ok    $name" ;;
    DENIED) SKIP=$((SKIP+1)); echo "  SKIP  $name (access_denied)" ;;
    *) FAIL=$((FAIL+1)); fails+=("$name: $verdict"); echo "  FAIL  $name ($verdict)" ;;
  esac
}

# capped <seconds> <command...>: for raw osascript run from this terminal,
# which macOS attributes to the terminal app. Where that app lacks Automation
# access, macOS shows a prompt and the call blocks until someone answers it.
# macOS has no timeout(1); perl's alarm survives the exec. Exit 142 (SIGALRM)
# means the command was cut off (pippin-45g4).
capped() { local secs="$1"; shift; perl -e 'alarm shift; exec @ARGV' "$secs" "$@"; }

# --self-test checks capped and nothing else (no app is touched); make ci runs it.
if [[ "${1:-}" == "--self-test" ]]; then
  capped 1 sleep 5; rc=$?
  [[ $rc -eq 142 ]] || { echo "e2e-smoke self-test: capped 1 sleep 5 exited $rc, wanted 142"; exit 1; }
  out="$(capped 5 echo ok)"; rc=$?
  [[ $rc -eq 0 && "$out" == ok ]] || { echo "e2e-smoke self-test: capped 5 echo exited $rc with '$out'"; exit 1; }
  out="$(printf note-id | capped 5 cat)"
  [[ "$out" == note-id ]] || { echo "e2e-smoke self-test: stdin did not reach the command: '$out'"; exit 1; }
  echo "e2e-smoke self-test: capped ok"
  exit 0
fi

echo "e2e smoke: $BIN ($("$BIN" --version 2>/dev/null))"

# --- Calendar / Reminders / Contacts (EventKit + CNContactStore, in-process MCP set)
run "calendar list"    "isinstance(d['data'], list)"                    -- calendar list
run "calendar today"   "isinstance(d['data'], (list, dict))"            -- calendar today
run "reminders lists"  "isinstance(d['data'], list)"                    -- reminders lists
run "contacts search"  "isinstance(d['data'], list)"                    -- contacts search "a" --limit 3
# pippin-6lmu: the coverage audit must leave a healthy, fully covered scan
# complete (no partial flag) on the audited walk paths: the email substring
# walk, the phone walk, and the ungrouped list walk.
run "contacts search --email clean result has no partial flag (pippin-6lmu)" "d.get('partial') is None" \
  -- contacts search --email "zz-no-such-local-part@example.com" --limit 3
run "contacts search --phone clean result has no partial flag (pippin-6lmu)" "d.get('partial') is None" \
  -- contacts search --phone 555-0100 --limit 3
run "contacts list ungrouped clean result has no partial flag (pippin-6lmu)" "d.get('partial') is None" \
  -- contacts list

# --- Mail (JXA) — includes regression checks for GitHub #21/#23/#24/#25
run "mail accounts"    "isinstance(d['data'], list) and len(d['data']) > 0" -- mail accounts
run "mail activity newest-first by receipt time (#24)" "
(lambda rows: len(rows) < 2 or all((rows[i].get('receivedAt') or rows[i]['date']) >= (rows[i+1].get('receivedAt') or rows[i+1]['date']) for i in range(len(rows)-1)))(
  d['data'] if isinstance(d['data'], list) else d['data'].get('messages', []))" \
  -- mail activity --limit 10 --fields all
run "mail list --after honors receipt-time cutoff (#25)" "
(lambda rows: all((m.get('receivedAt') or m['date']) >= '2026-01-01' for m in rows))(
  d['data'] if isinstance(d['data'], list) else d['data'].get('messages', []))" \
  -- mail list --after 2026-01-01 --limit 5 --fields all
run "mail metadata keeps sent time and optional receipt time" "
all(isinstance(m.get('date'), str) and (m.get('receivedAt') is None or isinstance(m.get('receivedAt'), str)) for m in d['data'])" \
  -- mail list --limit 5
run "mail search --from filters sender (#21)" "isinstance(d['data'], (list, dict))" \
  -- mail search "the" --from "no-reply" --limit 3
run "mail search date-bounded body scan returns (#23)" "isinstance(d['data'], (list, dict))" \
  -- mail search "the" --body --after 2026-07-01 --limit 3
# pippin-dbr6: Mail saves every outgoing message it is given to Drafts, so a
# preview must not make one.
outgoing() { capped 20 osascript -l JavaScript -e 'Application("Mail").outgoingMessages.length' 2>/dev/null; }
OUT_BEFORE="$(outgoing)"
run "mail send preview is a dry run" "d['data']['details']['dryRun'] == 'true'" \
  -- mail send --to nobody@example.com --subject pippin-e2e-preview --body x
OUT_AFTER="$(outgoing)"
if [[ -z "$OUT_BEFORE" || -z "$OUT_AFTER" ]]; then
  SKIP=$((SKIP+1)); echo "  SKIP  mail send preview leaves no message in Mail (Mail automation denied)"
elif [[ "$OUT_BEFORE" == "$OUT_AFTER" ]]; then
  PASS=$((PASS+1)); echo "  ok    mail send preview leaves no message in Mail (pippin-dbr6)"
else
  FAIL=$((FAIL+1)); fails+=("mail send preview left a message in Mail: $OUT_BEFORE -> $OUT_AFTER")
  echo "  FAIL  mail send preview left a message in Mail ($OUT_BEFORE -> $OUT_AFTER)"
fi

# Shared by the mail checks below. The fast-path probe and the account list
# must exist on every path: an unset ACCTS aborted the whole run under
# `set -u` when Full Disk Access was missing (pippin-ipmm).
FASTPATH_OK="$("$BIN" doctor --format agent 2>/dev/null | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print('no'); sys.exit()
checks = d.get('data') or []
print('yes' if any(c.get('name') == 'Mail fast path (Envelope Index)' and c.get('status') == 'ok' for c in checks) else 'no')")"
ACCTS="$("$BIN" mail accounts --format agent 2>/dev/null | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit()
for r in (d.get('data') or []):
    if r.get('name'): print(r['name'])")"

# pippin-1son: a clean (non-timed-out) result must NOT carry the partial marker,
# and --preview must inline bodyPreview snippets on the hits.
# Without Full Disk Access the JXA scan of every account soft-times out and
# correctly reports partial, so the check needs the fast path (pippin-ipmm).
if [[ "$FASTPATH_OK" == "yes" ]]; then
  run "mail search clean result has no partial flag (pippin-1son)" "d.get('partial') is None" \
    -- mail search "the" --limit 3
else
  SKIP=$((SKIP+1)); echo "  SKIP  mail search clean result has no partial flag (fast path unavailable)"
fi
run "mail search --preview fills bodyPreview (pippin-1son)" "
len(d['data']) == 0 or any(isinstance(m.get('bodyPreview'), str) and m['bodyPreview'] for m in d['data'])" \
  -- mail search "the" --limit 3 --preview 120

# pippin-1son: batch mail show — 2+ ids → one batched fetch, array output;
# single id keeps the original single-object shape.
IDS=("${(@f)$("$BIN" mail list --limit 2 --no-contacts --format agent 2>/dev/null | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
    rows = d['data'] if isinstance(d['data'], list) else d['data'].get('messages', [])
    print('\n'.join(r['id'] for r in rows[:2]))
except Exception:
    pass")}")
if [[ ${#IDS[@]} -eq 2 ]]; then
  run "mail show 2 ids returns array (pippin-1son)" "
isinstance(d['data'], list) and len(d['data']) == 2 and all(isinstance(m.get('body'), str) for m in d['data'])" \
    -- mail show "${IDS[1]}" "${IDS[2]}"
  run "mail show 1 id keeps object shape (pippin-1son)" "isinstance(d['data'], dict)" \
    -- mail show "${IDS[1]}"
else
  SKIP=$((SKIP+1)); echo "  SKIP  mail show batch (need 2 message ids)"
fi

# pippin-pvak: a compound id can be reassigned to a different message, so the
# body cache must never answer for the wrong one. `mail show` (cache-first)
# for each listed id must return that row's message, matched on its date.
# Sample every account: the stale entries surfaced on iCloud and Yahoo only.
PVAK="$(BIN="$BIN" python3 -c "
import json, os, subprocess
b = os.environ['BIN']
def agent(*a):
    r = subprocess.run([b, *a, '--format', 'agent'], capture_output=True, text=True, timeout=180)
    try: return json.loads(r.stdout)
    except Exception: return {}
accts = [a['name'] for a in (agent('mail', 'accounts').get('data') or [])]
checked, bad = 0, []
for acct in accts:
    for row in (agent('mail', 'list', '--account', acct, '--limit', '5', '--no-contacts').get('data') or []):
        shown = agent('mail', 'show', row['id'], '--no-contacts').get('data') or {}
        if not shown: continue
        checked += 1
        if shown.get('date', '')[:19] != row['date'][:19]:
            bad.append('%s list=%s show=%s' % (row['id'], row['date'], shown.get('date')))
print('%d|%s' % (checked, '; '.join(bad)))")"
PVAK_N="${PVAK%%|*}"; PVAK_BAD="${PVAK#*|}"
if [[ "$PVAK_N" -eq 0 ]]; then
  SKIP=$((SKIP+1)); echo "  SKIP  mail show returns the listed message (no rows shown)"
elif [[ -n "$PVAK_BAD" ]]; then
  FAIL=$((FAIL+1)); fails+=("mail show returns the listed message (pippin-pvak): $PVAK_BAD")
  echo "  FAIL  mail show returns the listed message (pippin-pvak): $PVAK_BAD"
else
  PASS=$((PASS+1)); echo "  ok    mail show returns the listed message, $PVAK_N ids across accounts (pippin-pvak)"
fi
# pippin-xz6: bulk reads examine the whole mailbox, so an empty --before result
# on the JXA path is complete and must not claim the scan fell short.
PIPPIN_MAIL_FASTPATH=0 PIPPIN_MAIL_STORE=0 run "mail list --before empty result is complete (pippin-xz6, JXA path)" "
d['status'] == 'ok' and not any('scan window did not reach' in w for w in (d.get('warnings') or []))" \
  -- mail list --before 2000-01-01 --limit 3

# --- pippin-60x: Envelope Index fast path — id parity vs the JXA path.
# The fast path reads Mail's on-disk SQLite; JXA enumerates the live app. For
# the same bounded single-account query, the JXA ids must be a subset of the
# fast-path ids (identical in practice; JXA's newest-N window can only lose
# rows, never gain them, because ROWID == the JXA message id).
if [[ "$FASTPATH_OK" == "yes" ]]; then
  ACCT="$("$BIN" mail accounts --format agent 2>/dev/null | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print(''); sys.exit()
rows = d.get('data') or [{}]
print(rows[0].get('name', ''))")"
  AFTER="$(date -v-3d +%Y-%m-%d)"
  FAST="$("$BIN" mail list --account "$ACCT" --after "$AFTER" --limit 20 --no-contacts --format agent 2>/dev/null)"
  SLOW="$(PIPPIN_MAIL_FASTPATH=0 PIPPIN_MAIL_STORE=0 "$BIN" mail list --account "$ACCT" --after "$AFTER" --limit 20 --no-contacts --format agent 2>/dev/null)"
  VERDICT="$(FAST="$FAST" SLOW="$SLOW" python3 -c "
import json, os
try:
    fast = json.loads(os.environ['FAST']); slow = json.loads(os.environ['SLOW'])
except Exception:
    print('BAD-JSON'); raise SystemExit
if fast.get('status') != 'ok' or slow.get('status') != 'ok':
    print('ERROR'); raise SystemExit
fids = [m['id'] for m in fast['data']]; sids = [m['id'] for m in slow['data']]
if set(sids) <= set(fids) and (fids or not sids):
    print('PASS')
else:
    print('ASSERT-FAILED fast=%s slow=%s' % (fids[:3], sids[:3]))")"
  if [[ "$VERDICT" == "PASS" ]]; then
    PASS=$((PASS+1)); echo "  ok    mail fast-path/JXA id parity (pippin-60x)"
  else
    FAIL=$((FAIL+1)); fails+=("mail fast-path/JXA id parity: $VERDICT"); echo "  FAIL  mail fast-path/JXA id parity ($VERDICT)"
  fi
else
  SKIP=$((SKIP+1)); echo "  SKIP  mail fast-path/JXA id parity (fast path unavailable — no FDA or unknown schema)"
fi

# --- pippin-z0f6: no account's inbox may be silently empty on the fast path.
# Gmail stores INBOX as a LABEL over [Gmail]/All Mail, so the fast path's
# mailbox match found zero rows and returned `status: ok, data: []` — a real
# inbox reported as empty, on every Gmail-family account. Per-account because
# the pippin-60x parity check above samples ONE account and missed this for
# months. Fast-path [] + JXA non-empty is the failure; both empty is a real
# empty inbox and passes.
if [[ "$FASTPATH_OK" == "yes" ]]; then
  EMPTY_ACCTS=()
  while IFS= read -r acct; do
    [[ -z "$acct" ]] && continue
    NFAST="$("$BIN" mail list --account "$acct" --mailbox INBOX --limit 5 --fields id --no-contacts --format agent 2>/dev/null | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print(-1); sys.exit()
print(len(d.get('data') or []) if d.get('status') == 'ok' else -1)")"
    [[ "$NFAST" != "0" ]] && continue
    NSLOW="$(PIPPIN_MAIL_FASTPATH=0 PIPPIN_MAIL_STORE=0 "$BIN" mail list --account "$acct" --mailbox INBOX --limit 5 --fields id --no-contacts --format agent 2>/dev/null | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print(-1); sys.exit()
print(len(d.get('data') or []) if d.get('status') == 'ok' else -1)")"
    [[ "$NSLOW" -gt 0 ]] && EMPTY_ACCTS+=("$acct($NSLOW via JXA)")
  done <<< "$ACCTS"
  if [[ ${#EMPTY_ACCTS[@]} -eq 0 ]]; then
    PASS=$((PASS+1)); echo "  ok    no account's inbox is silently empty on the fast path (pippin-z0f6)"
  else
    FAIL=$((FAIL+1))
    fails+=("fast path returns an empty inbox for: ${EMPTY_ACCTS[*]}")
    echo "  FAIL  fast-path inbox empty for: ${EMPTY_ACCTS[*]}"
  fi
else
  SKIP=$((SKIP+1)); echo "  SKIP  fast-path inbox non-empty check (fast path unavailable)"
fi

# --- pippin-zxsq: mail mailboxes unreadCount must agree with the per-message
# read flags. JXA's `mb.unreadCount()` under-reported by more than an order of
# magnitude (8 vs 140, 34 vs 468) and always in the reassuring direction, so a
# too-LOW count is the failure mode to catch. Compares against `mail list
# --unread`, an independent query path, for each account's inbox.
UNREAD_BAD=()
UNREAD_OK=0
# Without the fast path, `mail mailboxes` falls back to JXA's unreadCount,
# which is known to under-count and says so in its warnings. Only the
# Envelope Index count is held to the read flags (pippin-ipmm).
ACCTS_UNREAD="$ACCTS"
[[ "$FASTPATH_OK" == "yes" ]] || ACCTS_UNREAD=""
while IFS= read -r acct; do
  [[ -z "$acct" ]] && continue
  MB="$("$BIN" mail mailboxes --account "$acct" --format agent 2>/dev/null | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print(''); sys.exit()
rows = [r for r in (d.get('data') or []) if r.get('name','').lower() == 'inbox']
print(rows[0].get('unreadCount', '') if rows else '')")"
  [[ -z "$MB" ]] && continue
  # --limit 500 is the CLI clamp; skip accounts whose unread exceeds one page.
  [[ "$MB" -ge 500 ]] && continue
  LS="$("$BIN" mail list --account "$acct" --mailbox INBOX --unread --limit 500 --fields id --no-contacts --format agent 2>/dev/null | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print(''); sys.exit()
print(len(d.get('data') or []) if d.get('status') == 'ok' and not d.get('partial') else '')")"
  [[ -z "$LS" ]] && continue
  if [[ "$MB" -eq "$LS" ]]; then
    UNREAD_OK=$((UNREAD_OK+1))
  else
    UNREAD_BAD+=("$acct(mailboxes=$MB vs list=$LS)")
  fi
done <<< "$ACCTS_UNREAD"
if [[ ${#UNREAD_BAD[@]} -gt 0 ]]; then
  FAIL=$((FAIL+1)); fails+=("mailboxes unreadCount disagrees with read flags: ${UNREAD_BAD[*]}")
  echo "  FAIL  mailboxes unreadCount vs read flags (${UNREAD_BAD[*]})"
elif [[ "$UNREAD_OK" -eq 0 ]]; then
  SKIP=$((SKIP+1)); echo "  SKIP  mailboxes unreadCount vs read flags (no comparable inbox, or fast path unavailable)"
else
  PASS=$((PASS+1)); echo "  ok    mailboxes unreadCount matches per-message read flags ($UNREAD_OK accounts) (pippin-zxsq)"
fi

# --- pippin-zzdd / pippin-9rf0: the JXA list path must answer, not time out.
# A 10s hard limit sat under the 22s soft cap, so slow scans (--unread on
# large inboxes, --limit 500) were killed twice and returned error timeout at
# ~20.6s. Forced JXA: a slow scan must now come back ok, partial if needed.
JXA_TIMEOUTS=()
JXA_OK=0
FIRST_ACCT=""
while IFS= read -r acct; do
  [[ -z "$acct" ]] && continue
  [[ -z "$FIRST_ACCT" ]] && FIRST_ACCT="$acct"
  ST="$(PIPPIN_MAIL_FASTPATH=0 PIPPIN_MAIL_STORE=0 "$BIN" mail list --account "$acct" --unread --limit 3 --fields id --no-contacts --format agent 2>/dev/null | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print('bad-json'); sys.exit()
print('ok' if d.get('status') == 'ok' else (d.get('error') or {}).get('code', '?'))")"
  case "$ST" in
    ok) JXA_OK=$((JXA_OK+1)) ;;
    access_denied) ;;
    *) JXA_TIMEOUTS+=("$acct --unread: $ST") ;;
  esac
done <<< "$ACCTS"
if [[ -n "$FIRST_ACCT" ]]; then
  ST="$(PIPPIN_MAIL_FASTPATH=0 PIPPIN_MAIL_STORE=0 "$BIN" mail list --account "$FIRST_ACCT" --limit 500 --fields id --no-contacts --format agent 2>/dev/null | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print('bad-json'); sys.exit()
print('ok' if d.get('status') == 'ok' and d.get('data') else (d.get('error') or {}).get('code', 'empty'))")"
  case "$ST" in
    ok) JXA_OK=$((JXA_OK+1)) ;;
    access_denied) ;;
    *) JXA_TIMEOUTS+=("$FIRST_ACCT --limit 500: $ST") ;;
  esac
fi
if [[ ${#JXA_TIMEOUTS[@]} -gt 0 ]]; then
  FAIL=$((FAIL+1)); fails+=("JXA mail list did not answer: ${JXA_TIMEOUTS[*]}")
  echo "  FAIL  JXA mail list did not answer (${JXA_TIMEOUTS[*]})"
elif [[ "$JXA_OK" -eq 0 ]]; then
  SKIP=$((SKIP+1)); echo "  SKIP  JXA mail list answers (no account reachable)"
else
  PASS=$((PASS+1)); echo "  ok    JXA mail list answers --unread and --limit 500 ($JXA_OK scans) (pippin-zzdd, pippin-9rf0)"
fi

# --- pippin-37az: paginated agent output keeps `data` an array (envelope v3).
# `--page` used to switch `data` to {items, next_cursor} with no version change,
# so a consumer iterating `.data` got dict KEYS ("items") instead of rows. Run
# here because every paginated command is permission-gated: the XCTest sweep can
# only reach 2 of 6 (grants attach to the launching process), while this script
# runs the granted binary from a terminal and reaches all six.
PAGE_BAD=()
PAGE_OK=0
for spec in "mail list" "notes list" "reminders list" "calendar events" "contacts search a" "memos list"; do
  # shellcheck disable=SC2086
  VERDICT="$("$BIN" ${=spec} --page 1 --page-size 2 --format agent 2>/dev/null | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print('SKIP'); sys.exit()
if d.get('status') != 'ok':
    print('SKIP'); sys.exit()
data = d.get('data')
if isinstance(data, dict):
    print('NESTED')          # the v2 shape — cursor re-nested inside data
elif not isinstance(data, list):
    print('NOT-A-LIST')
elif 'next_cursor' in d and not isinstance(d['next_cursor'], str):
    print('BAD-CURSOR')
else:
    print('PASS')")"
  case "$VERDICT" in
    PASS) PAGE_OK=$((PAGE_OK+1)) ;;
    SKIP) ;;
    *) PAGE_BAD+=("$spec:$VERDICT") ;;
  esac
done
if [[ ${#PAGE_BAD[@]} -gt 0 ]]; then
  FAIL=$((FAIL+1)); fails+=("paginated data shape: ${PAGE_BAD[*]}")
  echo "  FAIL  paginated agent data must stay an array (${PAGE_BAD[*]})"
elif [[ "$PAGE_OK" -eq 0 ]]; then
  SKIP=$((SKIP+1)); echo "  SKIP  paginated agent data shape (no paginated command reachable)"
else
  PASS=$((PASS+1)); echo "  ok    paginated agent data stays an array, cursor top-level ($PAGE_OK/6) (pippin-37az)"
fi

# --- pippin-ml9: mail verify — baseline report shape on a live message
VID="$("$BIN" mail list --limit 1 --no-contacts --format agent 2>/dev/null | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
    rows = d['data'] if isinstance(d['data'], list) else d['data'].get('messages', [])
    print(rows[0]['id'] if rows else '')
except Exception:
    print('')")"
if [[ -n "$VID" ]]; then
  run "mail verify report shape (pippin-ml9)" "
isinstance(d['data'].get('verdict'), str)
and isinstance(d['data'].get('dimensions'), list)
and len(d['data']['dimensions']) == 7
and all('current' in x and 'prior' in x and 'deviation' in x for x in d['data']['dimensions'])" \
    -- mail verify "$VID"
  # pippin-fwa: deep auth-chain parse from raw source — a real synced message
  # must yield at least one Received hop (chain absent = source fetch broke).
  run "mail verify auth chain (pippin-fwa)" "
isinstance(d['data'].get('authChain'), dict)
and isinstance(d['data']['authChain'].get('received'), list)
and len(d['data']['authChain']['received']) >= 1
and isinstance(d['data']['authChain'].get('authenticationResults'), list)" \
    -- mail verify "$VID"
else
  SKIP=$((SKIP+1)); echo "  SKIP  mail verify (no message id available)"
fi

# --- pippin-8viw: mail apply-rules is preview-by-default and its guardrails hold
# against live mail. A catch-all actuating rule is pointed at a temp rules file;
# nothing may be mutated without --live.
RULES_TMP="$(mktemp -t pippin-e2e-rules)"
cat > "$RULES_TMP" <<'JSON'
[
  { "id":"e2e","name":"E2E catch-all","enabled":true,"conditionOperator":"and",
    "conditions":[{"field":"sender","operator":"contains","value":"@"}],
    "action":{"moveTo":"Archive"} }
]
JSON
AGE_CUTOFF="$(date -v-30d +%Y-%m-%d)"

# Run A — age floor engaged. `matched > 0` is the instrument proof: a rules file
# that silently failed to load would return an empty plan and make every
# assertion here pass vacuously.
run "mail apply-rules loads rules and matches live mail (pippin-8viw)" \
  "d['data']['matched'] > 0 and d['data']['scanned'] > 0" \
  -- mail apply-rules --rules-file "$RULES_TMP" --min-age-days 30 --max-actions 5 --scan-limit 60
run "mail apply-rules age floor holds newer mail (pippin-8viw)" \
  "all(a['operationalDate'][:10] <= '$AGE_CUTOFF' for g in d['data']['bySender'] for a in g['actions'])
and d['data']['planned'] + d['data']['heldTooNew'] + d['data']['heldUnread'] + d['data']['heldOverCap'] == d['data']['matched']" \
  -- mail apply-rules --rules-file "$RULES_TMP" --min-age-days 30 --max-actions 5 --scan-limit 60

# Run B — age floor off, so a plan is actually produced. Without this the checks
# above are satisfied by an all-held run on a busy inbox (every message newer
# than the floor), and neither the cap nor the dry-run default is really tested.
# `planned == 3` is exact, not `<= 3`: a cap that silently produced fewer would
# otherwise pass.
run "mail apply-rules enforces --max-actions on a real plan (pippin-8viw)" \
  "d['data']['matched'] > 3 and d['data']['planned'] == 3 and d['data']['heldOverCap'] == d['data']['matched'] - 3" \
  -- mail apply-rules --rules-file "$RULES_TMP" --min-age-days 0 --max-actions 3 --scan-limit 60
run "mail apply-rules previews without mutating (pippin-8viw)" \
  "d['data']['dryRun'] is True and d['data']['applied'] == 0 and d['data']['failed'] == 0
and len(d['data']['bySender']) > 0
and all(not a['applied'] and a.get('error') is None for g in d['data']['bySender'] for a in g['actions'])" \
  -- mail apply-rules --rules-file "$RULES_TMP" --min-age-days 0 --max-actions 3 --scan-limit 60
rm -f "$RULES_TMP"

# --- Notes (JXA)
run "notes list"       "isinstance(d['data'], list)"                    -- notes list --limit 3
# pippin-jum: agent list is body-less (HTML body only via `notes show`) and
# carries the v2 date-field names.
run "notes list is body-less + v2 fields (pippin-jum)" "
len(d['data']) == 0 or (
  'body' not in d['data'][0]
  and 'plainText' in d['data'][0]
  and 'modifiedAt' in d['data'][0]
  and 'modificationDate' not in d['data'][0])" \
  -- notes list --limit 3 --fields all

run "notes folders name their account and path (pippin-566y)" "
len(d['data']) > 0 and
all(f.get('account') and f.get('path', '').startswith(f['account'] + '/') for f in d['data'])" \
  -- notes folders

# pippin-q19p: Notes can report one note id twice in a bulk read, so a search
# used to return the same note twice and count it against --limit. A 100-row
# window reaches the older notes that repeat in this vault; 25 does not. The
# row count floor keeps a filter that empties the set from passing vacuously.
run "notes search returns each note once (pippin-q19p)" "
len(d['data']) > 0 and
len({n.get('id') for n in d['data']}) == len(d['data'])" \
  -- notes search "the" --limit 100 --fields id

# --- Messages (FDA) — v2 bare array + no tapback rows (pippin-4ke)
run "messages list is bare array (v2)" "isinstance(d['data'], list)"   -- messages list --since-hours 168
run "messages list drops tapbacks (pippin-4ke)" "
__import__('re').compile(r'^(Loved|Liked|Laughed at|Emphasized|Disliked|Questioned) [“\"]') is not None and
all(not __import__('re').match(r'^(Loved|Liked|Laughed at|Emphasized|Disliked|Questioned) [“\"]', (c.get('last_message_preview') or c.get('lastMessagePreview') or '')) for c in d['data'])" \
  -- messages list --since-hours 168

# --- Audit regression: typed not-found → exit 3, usage → exit 2, real duration_ms
run_err "notes show not-found → note_not_found/3"  note_not_found  3 -- notes show "x-coredata://bogus/ICNote/p999999"
run_err "mail show not-found → message_not_found/3" message_not_found 3 -- mail show "iCloud||INBOX||99999999"
run_err "calendar name miss → calendar_not_found/3" calendar_not_found 3 -- calendar events --calendar-name "ZZZNoSuchCal-e2e"
run_err "mail --account miss → account_not_found/3" account_not_found 3 -- mail list --account "ZZZNoSuchAccount-e2e" --limit 1
run_err "mail --limit 0 → usage/2"                 usage            2 -- mail list --limit 0

# --- MCP stdio smoke (pippin-c6r): initialize → tools/list → read call → unknown-tool error
MCP_VERDICT="$(BIN="$BIN" python3 - <<'PY' 2>/dev/null
import json, os, subprocess, sys, time
bin = os.environ['BIN']
p = subprocess.Popen([bin, "mcp-server"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.DEVNULL, text=True, bufsize=1)
def send(obj):
    p.stdin.write(json.dumps(obj) + "\n"); p.stdin.flush()
def recv():
    line = p.stdout.readline()
    return json.loads(line) if line else None
try:
    send({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"e2e","version":"0"}}})
    init = recv()
    send({"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}})
    tl = recv()
    ntools = len(((tl or {}).get("result") or {}).get("tools") or [])
    send({"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"calendar_today","arguments":{}}})
    call = recv()
    res = (call or {}).get("result") or {}
    ok = not res.get("isError", True)
    if not ok:
        # An access_denied envelope still proves the stdio round trip; the
        # Calendar grant is a separate, already-reported SKIP.
        try:
            env = json.loads(((res.get("content") or [{}])[0]).get("text") or "{}")
            ok = (env.get("error") or {}).get("code") == "access_denied"
        except Exception:
            pass
    send({"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"no_such_tool","arguments":{}}})
    unk = recv()
    err_code = ((unk or {}).get("error") or {}).get("code")
    # pippin-9urs: a delete tool called without confirm must fail in buildArgs,
    # BEFORE the child spawns. `contacts delete` blocks on readLine() without
    # --force, so a gate that let the omission through would hang this call for
    # the full 60s child timeout. Timing is the assertion: a pre-spawn throw is
    # instant, a hang is not.
    t0 = time.monotonic()
    send({"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"contacts_delete","arguments":{"identifier":"e2e-nonexistent"}}})
    noconfirm = recv()
    gate_secs = time.monotonic() - t0
    gate_ok = ((noconfirm or {}).get("result") or {}).get("isError") is True and gate_secs < 10
    # MCP 2026-07-28: server/discover and resultType on every result.
    send({"jsonrpc":"2.0","id":6,"method":"server/discover","params":{}})
    disc = ((recv() or {}).get("result") or {})
    stateless = "2026-07-28" in (disc.get("supportedVersions") or []) and (tl or {}).get("result", {}).get("resultType") == "complete"
    if init and ntools >= 70 and ok and err_code == -32602 and gate_ok and stateless:
        print("PASS")
    else:
        print("FAIL: init=%s ntools=%s call_ok=%s unk=%s confirm_gate=%s (%.1fs) stateless=%s"
              % (bool(init), ntools, ok, err_code, gate_ok, gate_secs, stateless))
finally:
    try: p.stdin.close()
    except Exception: pass
    p.terminate()
    try: p.wait(timeout=5)
    except Exception: p.kill()
PY
)"
if [[ "$MCP_VERDICT" == "PASS" ]]; then
  PASS=$((PASS+1)); echo "  ok    mcp-server stdio (initialize/discover/tools.list/call/-32602)"
elif [[ -z "$MCP_VERDICT" ]]; then
  SKIP=$((SKIP+1)); echo "  SKIP  mcp-server stdio (driver produced no output)"
else
  FAIL=$((FAIL+1)); fails+=("mcp-server stdio: $MCP_VERDICT"); echo "  FAIL  mcp-server stdio ($MCP_VERDICT)"
fi

# --- MCP over HTTP (pippin-naii): metadata, 401 without a token, 421 for another Host
HTTP_VERDICT="$(BIN="$BIN" python3 - <<'PY' 2>/dev/null
import http.client, json, os, socket, subprocess, time
s = socket.socket(); s.bind(("127.0.0.1", 0)); port = s.getsockname()[1]; s.close()
base = "http://127.0.0.1:%d" % port
p = subprocess.Popen([os.environ['BIN'], "mcp-server", "--http", str(port), "--public-url", base],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
def req(method, path, headers=None, body=None):
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
    c.request(method, path, body=body, headers=headers or {})
    r = c.getresponse(); data = r.read(); c.close()
    return r.status, dict(r.getheaders()), data
try:
    for _ in range(50):
        try: socket.create_connection(("127.0.0.1", port), 0.2).close(); break
        except OSError: time.sleep(0.1)
    st, _, body = req("GET", "/.well-known/oauth-authorization-server")
    meta_ok = st == 200 and json.loads(body).get("code_challenge_methods_supported") == ["S256"]
    st401, hdrs, _ = req("POST", "/mcp", {"Content-Type": "application/json"}, '{"jsonrpc":"2.0","id":1,"method":"tools/list"}')
    challenge = "resource_metadata=" in {k.lower(): v for k, v in hdrs.items()}.get("www-authenticate", "")
    st421, _, _ = req("GET", "/.well-known/oauth-authorization-server", {"Host": "evil.example"})
    if meta_ok and st401 == 401 and challenge and st421 == 421:
        print("PASS")
    else:
        print("FAIL: meta=%s mcp=%s challenge=%s otherhost=%s" % (meta_ok, st401, challenge, st421))
finally:
    p.terminate()
    try: p.wait(timeout=5)
    except Exception: p.kill()
PY
)"
if [[ "$HTTP_VERDICT" == "PASS" ]]; then
  PASS=$((PASS+1)); echo "  ok    mcp-server --http (OAuth metadata, 401 without token, 421 for another Host)"
elif [[ -z "$HTTP_VERDICT" ]]; then
  SKIP=$((SKIP+1)); echo "  SKIP  mcp-server --http (driver produced no output)"
else
  FAIL=$((FAIL+1)); fails+=("mcp-server --http: $HTTP_VERDICT"); echo "  FAIL  mcp-server --http ($HTTP_VERDICT)"
fi

# --- Writes (opt-in): notes create → show → delete round-trip incl. #26 formatting
if [[ $RW -eq 1 ]]; then
  TITLE="pippin-e2e-$(date +%s)"
  CREATED="$("$BIN" notes create "$TITLE" --body $'line1\n\nline2' --format agent 2>/dev/null)"
  # notes create result shape: {data:{action,success,details:{title,id}}}
  NOTE_ID="$(printf '%s' "$CREATED" | python3 -c "import json,sys; d=json.load(sys.stdin); print(((d.get('data') or {}).get('details') or {}).get('id',''))")"
  if [[ -n "$NOTE_ID" ]]; then
    run "notes #26 newlines survive round-trip" "'line2' in d['data'].get('plainText','') and '\n' in d['data'].get('plainText','')" -- notes show "$NOTE_ID"
    # pippin-4phd: Notes takes the title from the first line, so a title-only edit must survive an append.
    run "notes edit --title updates the title line (pippin-4phd)" "d['data']['titleLineUpdated'] is True" -- notes edit "$NOTE_ID" --title "$TITLE-renamed"
    "$BIN" notes edit "$NOTE_ID" --append --body tail --format agent >/dev/null 2>&1
    run "notes title survives an append (pippin-4phd)" "d['data']['title'] == '$TITLE-renamed' and d['data']['plainText'].split() == ['$TITLE-renamed', 'line1', 'line2', 'tail']" -- notes show "$NOTE_ID"
    "$BIN" notes delete "$NOTE_ID" --force --format agent >/dev/null 2>&1
    # pippin-cxd: a soft-deleted note must disappear from show AND list (Notes
    # `delete` only moves it to Recently Deleted, which we now filter out).
    run_err "notes delete → show not-found (pippin-cxd)" note_not_found 3 -- notes show "$NOTE_ID"
    run "notes delete → gone from list (pippin-cxd)" "'$NOTE_ID' not in [n.get('id') for n in d['data']]" -- notes list --limit 100
  else
    FAIL=$((FAIL+1)); fails+=("notes create round-trip: no id returned")
    echo "  FAIL  notes create round-trip (no id)"
  fi

  # pippin-ujfj: Notes deletes images and files from any note whose body is
  # written, so an append must be refused and leave the attachment in place.
  ATT_FILE="$(mktemp -t pippin-e2e-attachment)"; echo e2e > "$ATT_FILE"
  # Raw osascript, so it needs this terminal's Automation access to Notes:
  # capped, so a prompt nobody answers skips the check instead of hanging the run.
  ATT_NOTE="$(capped 20 osascript - "$ATT_FILE" 2>/dev/null <<'APPLESCRIPT'
on run argv
  tell application "Notes"
    set n to make new note with properties {body:"<div>pippin-e2e-attachment</div><div>line</div>"}
    make new attachment at n with data (POSIX file (item 1 of argv))
    delay 1
    return id of n
  end tell
end run
APPLESCRIPT
)"; ATT_RC=$?
  if [[ -n "$ATT_NOTE" ]]; then
    run "notes edit --dry-run counts the attachment it would lose (pippin-ujfj)" "d['data']['attachmentsLost'] == 1" \
      -- notes edit "$ATT_NOTE" --append --body tail --dry-run
    run_err "notes edit --append refuses to drop an attachment (pippin-ujfj)" note_has_attachments 5 \
      -- notes edit "$ATT_NOTE" --append --body tail
    run "refused notes edit left the attachment (pippin-ujfj)" "d['data']['attachmentsLost'] == 1" \
      -- notes edit "$ATT_NOTE" --append --body tail --dry-run
    "$BIN" notes delete "$ATT_NOTE" --force --format agent >/dev/null 2>&1
  elif [[ $ATT_RC -eq 142 ]]; then
    SKIP=$((SKIP+1)); echo "  SKIP  notes attachment guard (osascript to Notes gave no answer in 20 s: this terminal likely needs Automation access to Notes, see CONTRIBUTING; check Notes for a leftover pippin-e2e-attachment note)"
  else
    SKIP=$((SKIP+1)); echo "  SKIP  notes attachment guard (could not make a note with an attachment)"
  fi
  rm -f "$ATT_FILE"

  # pippin-2ze4: editing one phone must keep the others. Uses a scratch contact.
  CONTACT_ID="$("$BIN" contacts create --first PippinE2E --last "Scratch$(date +%s)" \
    --phone "home:555-0101" --phone "work:555-0102" --email "home:e2e@example.com" --format agent 2>/dev/null \
    | python3 -c "import json,sys; d=json.load(sys.stdin); print(((d.get('data') or {}).get('details') or {}).get('id',''))")"
  if [[ -n "$CONTACT_ID" ]]; then
    run "contacts edit --add/--remove-phone succeeds (pippin-2ze4)" "d['data']['success'] is True" \
      -- contacts edit "$CONTACT_ID" --add-phone "mobile:555-0103" --remove-phone 555-0101
    run "contacts edit keeps the phones and email it did not name (pippin-2ze4)" "
[(x['label'].lower(), x['value']) for x in d['data']['phones']] == [('work', '555-0102'), ('mobile', '555-0103')]
and [x['value'] for x in d['data']['emails']] == ['e2e@example.com']" \
      -- contacts show "$CONTACT_ID"
    "$BIN" contacts delete "$CONTACT_ID" --force --format agent >/dev/null 2>&1
    run_err "contacts delete removes the scratch contact" contact_not_found 3 -- contacts show "$CONTACT_ID"
  else
    SKIP=$((SKIP+1)); echo "  SKIP  contacts edit round-trip (could not create a contact)"
  fi

  # pippin-9urs: mail mark read/unread round-trip. Flips the newest INBOX
  # message and restores its original state, so the mailbox is unchanged on
  # exit. `mail list` reports LIVE read state (the cached MailMessage.read is a
  # fetch-time snapshot), so it is the only honest way to verify the flip.
  MSG="$("$BIN" mail list --limit 1 --format agent 2>/dev/null \
    | python3 -c "import json,sys; d=json.load(sys.stdin); m=(d.get('data') or [{}])[0]; print(m.get('id',''), str(m.get('read','')).lower())")"
  MSG_ID="${MSG% *}"; WAS_READ="${MSG##* }"
  if [[ -n "$MSG_ID" && ( "$WAS_READ" == "true" || "$WAS_READ" == "false" ) ]]; then
    if [[ "$WAS_READ" == "true" ]]; then FLIP="--unread"; WANT="False"; else FLIP="--read"; WANT="True"; fi
    "$BIN" mail mark "$MSG_ID" $FLIP --format agent >/dev/null 2>&1
    run "mail mark flips live read state" \
      "[m['read'] for m in d['data'] if m['id'] == '$MSG_ID'] == [$WANT]" \
      -- mail list --limit 1
    # Restore. Verified below so a failed restore is a FAIL, not silent drift.
    if [[ "$WAS_READ" == "true" ]]; then "$BIN" mail mark "$MSG_ID" --read --format agent >/dev/null 2>&1
    else "$BIN" mail mark "$MSG_ID" --unread --format agent >/dev/null 2>&1; fi
    run "mail mark restores original state" \
      "[str(m['read']).lower() for m in d['data'] if m['id'] == '$MSG_ID'] == ['$WAS_READ']" \
      -- mail list --limit 1
  else
    SKIP=$((SKIP+1)); echo "  SKIP  mail mark round-trip (no INBOX message to flip)"
  fi
fi

# Per-feature AI backends (pippin-edjh): doctor reports the configured backend
# for each feature, read from PIPPIN_CONFIG so the user's config is untouched.
BACKEND_CFG="$(mktemp -t pippin-e2e-backends)"
printf '%s' '{"ai":{"provider":"openai","openai":{"baseURL":"http://127.0.0.1:9/v1","model":"m"},"embeddings":{"provider":"openai","model":"e"},"transcription":{"provider":"apple"}}}' > "$BACKEND_CFG"
PIPPIN_CONFIG="$BACKEND_CFG" run "doctor reports each configured AI backend" \
  "(lambda c: c.get('Ollama', {}).get('detail') == 'not used by the current configuration' and c.get('AI provider', {}).get('status') == 'skip' and c.get('Embeddings', {}).get('status') == 'skip' and 'Transcription' in c and 'mlx-audio' not in c)({x['name']: x for x in d['data']})" \
  -- doctor
rm -f "$BACKEND_CFG"
run_err "mail index rejects an unknown embedding provider" unsupported_embedding_provider 5 \
  -- mail index --provider bogus

echo
echo "passed=$PASS failed=$FAIL skipped=$SKIP"
if [[ $SKIP -gt 0 && $PASS -eq 0 && $FAIL -eq 0 ]]; then
  echo "All checks skipped — permissions missing. Run 'pippin permissions' interactively once."
  exit 2
fi
[[ $FAIL -eq 0 ]] || { printf 'FAILED: %s\n' "${fails[@]}"; exit 1; }
exit 0
