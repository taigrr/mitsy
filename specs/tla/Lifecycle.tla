---- MODULE Lifecycle ----
\* Embedded-server lifecycle as Crush uses it: `go srv.Start()`, poll
\* ReadyForConnections, and call Shutdown (possibly while Start is still running).
\*
\* Go code modelled (paths relative to repo root, tag v2.15.4):
\*   server/server.go:3033-3356  Start: running=true, startWebsocketServer,
\*                               go StartRouting(clr), close(startupComplete), AcceptLoop(clr)
\*   server/server.go:3596-3700  AcceptLoop: isShuttingDown() check (3605), then
\*                               s.mu.Lock, natsListen, s.listener=l, go acceptConnections
\*   server/websocket.go:1265-1370 startWebsocketServer: same check-then-lock pattern
\*   server/route.go:2909-2919, 2756-2790 StartRouting -> startRouteAcceptLoop: same pattern
\*   server/server.go:3364-3589  Shutdown: CAS shutdown flag, close clients, eventing,
\*                               running=false; under s.mu close every non-nil
\*                               listener and count doneExpected; close(quitCh);
\*                               wait doneExpected on s.done; grWG.Wait
\*   server/server.go:3712-3740  acceptConnections: on listener close, s.done <- true
\*   server/server.go:4813-4882  readyForConnections: ready iff every configured
\*                               listener is non-nil (under s.mu.RLock); no shutdown check
\*
\* Abstractions: listeners are client/route/websocket (Crush's three); each
\* starter is check -> lock+listen -> unlock. Ordering inside Start between the
\* starters is not constrained (route starts in its own goroutine; we let all
\* three race, which over-approximates the websocket->route->client order only
\* in allowing reorderings that do not change the check-then-lock window).
\* Client closing, eventing, JetStream and raft shutdown are one step. Timers,
\* lame duck and errors from natsListen are omitted.
EXTENDS Naturals, FiniteSets

CONSTANT L

VARIABLES shut, mu, lst, sp, sd, closedSet, doneQ

vars == <<shut, mu, lst, sp, sd, closedSet, doneQ>>

\* starter pc per listener: idle -> checked -> (skip | listening) -> started
SPC == {"idle", "checked", "skip", "started"}
SDC == {"idle", "pre", "closing", "waiting", "complete"}

TypeOK == shut \in BOOLEAN /\ mu \in L \cup {"none", "shutdown"}
          /\ lst \in [L -> {"nil", "open", "closed"}] /\ sp \in [L -> SPC]
          /\ sd \in SDC /\ closedSet \subseteq L /\ doneQ \subseteq L

Init == shut = FALSE /\ mu = "none" /\ lst = [l \in L |-> "nil"]
        /\ sp = [l \in L |-> "idle"] /\ sd = "idle" /\ closedSet = {} /\ doneQ = {}

\* --- starter for listener l (Start goroutine / StartRouting goroutine) ---
Check(l) == sp[l] = "idle" /\ sp' = [sp EXCEPT ![l] = IF shut THEN "skip" ELSE "checked"]
            /\ UNCHANGED <<shut, mu, lst, sd, closedSet, doneQ>>
Listen(l) == sp[l] = "checked" /\ mu = "none"
             /\ lst' = [lst EXCEPT ![l] = "open"] /\ sp' = [sp EXCEPT ![l] = "started"]
             /\ UNCHANGED <<shut, mu, sd, closedSet, doneQ>>

\* --- accept goroutine for listener l: exits once its listener is closed ---
AcceptExit(l) == lst[l] = "closed" /\ l \notin closedSet
                 /\ closedSet' = closedSet \cup {l} /\ doneQ' = doneQ \cup {l}
                 /\ UNCHANGED <<shut, mu, lst, sp, sd>>

\* --- Shutdown goroutine ---
SdCAS == sd = "idle" /\ ~shut /\ shut' = TRUE /\ sd' = "pre"
         /\ UNCHANGED <<mu, lst, sp, closedSet, doneQ>>
SdLock == sd = "pre" /\ mu = "none" /\ mu' = "shutdown" /\ sd' = "closing"
          /\ UNCHANGED <<shut, lst, sp, closedSet, doneQ>>
\* close every non-nil listener and set it to nil; remember how many to wait for
SdClose == sd = "closing"
           /\ lst' = [l \in L |-> IF lst[l] = "open" THEN "closed" ELSE lst[l]]
           /\ mu' = "none" /\ sd' = "waiting"
           /\ UNCHANGED <<shut, sp, closedSet, doneQ>>
Expected == {l \in L : lst[l] = "closed"}
SdWait == sd = "waiting" /\ Expected \subseteq doneQ /\ sd' = "complete"
          /\ UNCHANGED <<shut, mu, lst, sp, closedSet, doneQ>>

Next == SdCAS \/ SdLock \/ SdClose \/ SdWait
        \/ \E l \in L : Check(l) \/ Listen(l) \/ AcceptExit(l)

Spec == Init /\ [][Next]_vars /\ WF_vars(SdLock) /\ WF_vars(SdClose) /\ WF_vars(SdWait)
        /\ \A l \in L : WF_vars(Check(l)) /\ WF_vars(Listen(l)) /\ WF_vars(AcceptExit(l))

\* readyForConnections: every listener non-nil (closed listeners are set to nil)
Ready == \A l \in L : lst[l] = "open"

\* Shutdown must not leave a listener (and its accept goroutine) running.
NoLeakAfterShutdown == sd = "complete" => \A l \in L : lst[l] # "open"

\* ReadyForConnections never reports ready for a server that is shutting down.
NotReadyWhileShuttingDown == shut => ~Ready

\* ReadyForConnections never reports ready after Shutdown returned.
NotReadyAfterShutdown == sd = "complete" => ~Ready

\* Shutdown (once called) returns; WaitForShutdown therefore does not hang.
ShutdownReturns == (sd = "pre") ~> (sd = "complete")
====
