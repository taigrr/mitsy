---- MODULE SublistCache ----
\* Per-connection L1 match caches validated by the account Sublist's genid.
\*
\* Go code modelled (paths relative to repo root, tag v2.15.4):
\*   server/sublist.go:400-460    Insert: under s.Lock add sub, addToCache (copies the
\*                                result, sublist.go:480-482), then atomic genid++ (457)
\*   server/sublist.go:1040-1090  Remove: under s.Lock, removeFromCache, genid++
\*   server/sublist.go Match      under RLock (returns a result snapshot)
\*   server/client.go:6830-6898   getAccAndResultFromCache (ROUTER/LEAF inbound,
\*                                called from route.go:488 processInboundRoutedMsg):
\*                                MatchBytes FIRST (6872), genid loaded AFTER (6893)
\*   server/client.go:4695-4725   processMsgResults path for CLIENT publishers:
\*                                genid loaded BEFORE Match (4700) -- the safe order
\*
\* Abstractions: one subject, one subscription that can be inserted/removed a
\* bounded number of times (MaxOps); genid is a bounded counter (MaxOps). The
\* subscriber goroutine's Insert/Remove is one atomic step (it runs under the
\* sublist write lock and bumps genid before unlocking). The reader is a single
\* inbound connection's readLoop processing messages one at a time.
\* LoadFirst = TRUE models the CLIENT path, FALSE the ROUTER path.
EXTENDS Naturals

CONSTANTS MaxOps, LoadFirst

VARIABLES subbed, genid, ops, pc, tmpRes, tmpGen, cRes, cGen, cValid

vars == <<subbed, genid, ops, pc, tmpRes, tmpGen, cRes, cGen, cValid>>

TypeOK == subbed \in BOOLEAN /\ genid \in 0..MaxOps /\ ops \in 0..MaxOps
          /\ pc \in {"idle", "matched", "loaded"} /\ tmpRes \in BOOLEAN /\ tmpGen \in 0..MaxOps
          /\ cRes \in BOOLEAN /\ cGen \in 0..MaxOps /\ cValid \in BOOLEAN

Init == subbed = FALSE /\ genid = 0 /\ ops = 0 /\ pc = "idle"
        /\ tmpRes = FALSE /\ tmpGen = 0 /\ cRes = FALSE /\ cGen = 0 /\ cValid = FALSE

\* subscriber goroutine: SUB / UNSUB -> Sublist.Insert / Remove
Toggle == ops < MaxOps /\ subbed' = ~subbed /\ genid' = genid + 1 /\ ops' = ops + 1
          /\ UNCHANGED <<pc, tmpRes, tmpGen, cRes, cGen, cValid>>

\* inbound readLoop, one message: cache hit if cGen = current genid
Hit == pc = "idle" /\ cValid /\ cGen = genid
       /\ UNCHANGED vars   \* deliver using cRes (checked by invariant below)
\* miss, ROUTER order: Match, then load genid, then store
MissMatch == pc = "idle" /\ ~(cValid /\ cGen = genid)
             /\ pc' = "matched" /\ tmpRes' = subbed
             /\ tmpGen' = (IF LoadFirst THEN genid ELSE tmpGen)
             /\ UNCHANGED <<subbed, genid, ops, cRes, cGen, cValid>>
MissLoad == pc = "matched" /\ pc' = "loaded"
            /\ tmpGen' = (IF LoadFirst THEN tmpGen ELSE genid)
            /\ UNCHANGED <<subbed, genid, ops, tmpRes, cRes, cGen, cValid>>
Store == pc = "loaded" /\ pc' = "idle" /\ cRes' = tmpRes /\ cGen' = tmpGen /\ cValid' = TRUE
         /\ UNCHANGED <<subbed, genid, ops, tmpRes, tmpGen>>

Next == Toggle \/ MissMatch \/ MissLoad \/ Store

Spec == Init /\ [][Next]_vars

\* comment at client.go:6839 "Check the genid to see if it's still valid":
\* a cache entry that passes the genid check reflects the current sublist.
CacheFresh == (pc = "idle" /\ cValid /\ cGen = genid) => cRes = subbed
====
