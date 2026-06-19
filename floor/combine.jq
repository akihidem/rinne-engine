# rinne ensemble combine rule (single source of truth; used by floor_ensemble.sh and its test).
# Input: array of {model, verdict, issues, reason}. Output: combined {verdict, models, issues, reason}.
# Rule: any FAIL -> FAIL (union of those issues) | else any PASS -> PASS | else UNAVAILABLE.
(map(.verdict)) as $vs
| (if   ($vs | index("FAIL")) then "FAIL"
   elif ($vs | index("PASS")) then "PASS"
   else "UNAVAILABLE" end) as $verdict
| { verdict: $verdict,
    models: .,
    issues: (map(select(.verdict == "FAIL") | .issues) | add // []),
    reason: ("ensemble[" + (length | tostring) + "]: " + ([.[] | (.model + "=" + .verdict)] | join(", "))) }
