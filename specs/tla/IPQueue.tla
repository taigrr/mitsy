---- MODULE IPQueue ----
\* ipQueue notification protocol (1-slot signal channel + mutex-protected slice)
\* as used by the system-event send loop that delivers the $SYS CONNECT /
\* DISCONNECT / AUTH.ERR advisories Crush's events user watches, and by sendq.
\*
\* Go code modelled (paths relative to repo root, tag v2.15.4):
\*   server/ipqueue.go:87-112   newIPQueue: ch = make(chan struct{}, 1)
\*   server/ipqueue.go:114-141  push: under lock append; after unlock, if the
\*                              queue was empty (l == 0) non-blocking send on ch
\*   server/ipqueue.go:200-223  pop: under lock take all, reset
\*   server/ipqueue.go:226-261  popOne: take one, re-signal if more remain
\*   server/ipqueue.go:301-317  drain: under lock empty + consume pending signal
\*   server/sendq.go:41-100     consumer loop: <-q.ch; pop(); process all
\*   server/events.go (internalSendLoop) same <-ch / pop() pattern
\*
\* Abstractions: elements are identities 1..N pushed by two producers; the
\* consumer either pops all (pop) or one (popOne); drain is an optional
\* third actor. Size/length limits and recycling are omitted.
EXTENDS Naturals, FiniteSets

CONSTANTS Prod, Items, UseDrain

VARIABLES q, tok, ppc, pend, cpc, seen, dropped

vars == <<q, tok, ppc, pend, cpc, seen, dropped>>

\* Items is a function Prod -> SUBSET of element ids, pushed one at a time
TypeOK == tok \in BOOLEAN /\ cpc \in {"wait", "popAll", "popOne"}

Init == q = {} /\ tok = FALSE /\ ppc = [p \in Prod |-> "idle"]
        /\ pend = [p \in Prod |-> Items[p]] /\ cpc = "wait" /\ seen = {} /\ dropped = {}

\* push, part 1: append under lock, remember whether queue was empty
Push(p) == ppc[p] = "idle" /\ pend[p] # {}
           /\ \E e \in pend[p] :
                /\ q' = q \cup {e} /\ pend' = [pend EXCEPT ![p] = @ \ {e}]
                /\ ppc' = [ppc EXCEPT ![p] = IF q = {} THEN "signal" ELSE "idle"]
           /\ UNCHANGED <<tok, cpc, seen, dropped>>
\* push, part 2 (after unlock): select { case ch <- struct{}{}: default: }
Signal(p) == ppc[p] = "signal" /\ tok' = TRUE /\ ppc' = [ppc EXCEPT ![p] = "idle"]
             /\ UNCHANGED <<q, pend, cpc, seen, dropped>>

\* consumer: case <-q.ch
Recv == cpc = "wait" /\ tok /\ tok' = FALSE
        /\ \E m \in {"popAll", "popOne"} : cpc' = m
        /\ UNCHANGED <<q, ppc, pend, seen, dropped>>
PopAll == cpc = "popAll" /\ seen' = seen \cup q /\ q' = {} /\ cpc' = "wait"
          /\ UNCHANGED <<tok, ppc, pend, dropped>>
PopOne == cpc = "popOne" /\ cpc' = "wait" /\ UNCHANGED <<ppc, pend, dropped>>
          /\ IF q = {} THEN UNCHANGED <<q, seen, tok>>
             ELSE \E e \in q : /\ q' = q \ {e} /\ seen' = seen \cup {e}
                               /\ tok' = (IF q \ {e} # {} THEN TRUE ELSE tok)

\* drain (another goroutine): empty and consume the signal
Drain == UseDrain /\ q # {} /\ dropped' = dropped \cup q /\ q' = {} /\ tok' = FALSE
         /\ UNCHANGED <<ppc, pend, cpc, seen>>

Next == Recv \/ PopAll \/ PopOne \/ Drain \/ \E p \in Prod : Push(p) \/ Signal(p)

Spec == Init /\ [][Next]_vars /\ WF_vars(Recv) /\ WF_vars(PopAll) /\ WF_vars(PopOne)
        /\ \A p \in Prod : WF_vars(Push(p)) /\ WF_vars(Signal(p))

\* No lost wake-up: an element in the queue is always covered by a pending
\* signal, an in-flight Signal step, or a consumer that is about to pop.
Covered == q # {} => (tok \/ cpc # "wait" \/ \E p \in Prod : ppc[p] = "signal")

\* Every pushed element is eventually consumed (or deliberately drained).
AllConsumed == <>[](q = {} /\ \A p \in Prod : pend[p] = {})
====
