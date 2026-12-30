---- MODULE RouteReload ----
\* Models explicit-route solicitation for ONE route URL X racing with config
\* reloads that remove / re-add X (what Crush's Mesh.Reconcile and
\* Mesh.resolicit do via Server.ReloadOptions).
\*
\* Go code modelled (paths relative to repo root, tag v2.15.4):
\*   server/reload.go:1990-1998   ReloadOptions: reloadMu serialises reloads
\*   server/reload.go:2163-2164   reloadOptions: setOpts(new) THEN applyOptions
\*   server/reload.go:567-606     routesOption.Apply: snapshot registered routes,
\*                                close those whose URL is removed, solicit added
\*   server/route.go:2941-2948    routeStillValid (reads getOpts().Routes)
\*   server/route.go:2950-3042    connectToRoute: validity check, dial, sleep,
\*                                validity re-check (3032), createRoute
\*   server/route.go:1973-2135    createRoute: TLS handshake, CONNECT/INFO; the
\*                                conn is NOT yet in s.routes
\*   server/route.go:2162-        addRoute: registers the route after INFO; no
\*                                routeStillValid re-check; duplicate rejected
\*   server/client.go:6727-6790   closeConnection -> reConnectToRoute for
\*                                solicited routes unless noReconnect
\*
\* Abstractions: a single URL; dial success/failure is nondeterministic; the
\* reconnect timer is one "sleep" step; TLS handshake + INFO exchange is the
\* "pending" phase; route pooling, per-account routes, compression, gossip and
\* implicit routes are omitted (note: each explicit URL also gets a pinned
\* $SYS per-account solicitor, route.go solicitRoutes, which doubles goroutine
\* counts in the Go test); duplicate-route resolution just drops the new
\* conn. Reloads come from a fixed finite script Ops.
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS G, Ops, InitCfg

VARIABLES cfg, sol, route, rel, ip

vars == <<cfg, sol, route, rel, ip>>

\* solicitor goroutine program counters
PCs == {"free", "loop", "sleep", "dialed", "pending"}
Active == {"loop", "sleep", "dialed", "pending"}

TypeOK == cfg \in BOOLEAN /\ sol \in [G -> PCs] /\ route \in BOOLEAN
          /\ rel \in {"none", "applyRemove", "applyAdd"} /\ ip \in 1..Len(Ops)+1

Spawn == \E g \in G : sol[g] = "free" /\ sol' = [sol EXCEPT ![g] = "loop"]
SpawnOrDrop == IF \E g \in G : sol[g] = "free" THEN Spawn ELSE UNCHANGED sol

Init == cfg = InitCfg /\ route = FALSE /\ rel = "none" /\ ip = 1
        /\ \E g \in G : sol = [h \in G |-> IF h = g /\ InitCfg THEN "loop" ELSE "free"]

\* --- reload goroutine (reloadMu held for the whole reload) ---
SetOpts == rel = "none" /\ ip <= Len(Ops)
           /\ cfg' = (Ops[ip] = "add")
           /\ rel' = (IF Ops[ip] = "add" THEN "applyAdd" ELSE "applyRemove")
           /\ ip' = ip + 1 /\ UNCHANGED <<sol, route>>
\* routesOption.Apply remove: closes registered routes only, with noReconnect
ApplyRemove == rel = "applyRemove" /\ route' = FALSE /\ rel' = "none"
               /\ UNCHANGED <<cfg, sol, ip>>
\* routesOption.Apply add: solicitRoutes -> go connectToRoute
ApplyAdd == rel = "applyAdd" /\ SpawnOrDrop /\ rel' = "none"
            /\ UNCHANGED <<cfg, route, ip>>

\* --- solicitor goroutine g (connectToRoute) ---
Loop(g) == sol[g] = "loop" /\ UNCHANGED <<cfg, route, rel, ip>>
           /\ IF ~cfg THEN sol' = [sol EXCEPT ![g] = "free"]
              ELSE \E ok \in BOOLEAN :
                     sol' = [sol EXCEPT ![g] = IF ok THEN "dialed" ELSE "sleep"]
Wake(g) == sol[g] = "sleep" /\ sol' = [sol EXCEPT ![g] = "loop"]
           /\ UNCHANGED <<cfg, route, rel, ip>>
Recheck(g) == sol[g] = "dialed" /\ UNCHANGED <<cfg, route, rel, ip>>
              /\ sol' = [sol EXCEPT ![g] = IF cfg THEN "pending" ELSE "free"]
\* addRoute after handshake: no validity check; duplicate rejected
AddRoute(g) == sol[g] = "pending" /\ route' = TRUE
               /\ sol' = [sol EXCEPT ![g] = "free"] /\ UNCHANGED <<cfg, rel, ip>>

\* --- peer closes the route (restart): reConnectToRoute spawns a solicitor ---
PeerClose == route /\ route' = FALSE /\ SpawnOrDrop /\ UNCHANGED <<cfg, rel, ip>>

Done == rel = "none" /\ ip > Len(Ops) /\ \A g \in G : sol[g] = "free"
        /\ UNCHANGED vars

Next == SetOpts \/ ApplyRemove \/ ApplyAdd \/ PeerClose \/ Done
        \/ \E g \in G : Loop(g) \/ Wake(g) \/ Recheck(g) \/ AddRoute(g)

Spec == Init /\ [][Next]_vars

\* reload.go:595 "Removed route": once a removal reload has returned, no route
\* to a URL that is no longer configured exists.
NoStaleRoute == rel = "none" => (route => cfg)

\* connectToRoute/routeStillValid intent: at most one solicitor or live route
\* per explicit URL (a second one only produces a duplicate route).
NumActive == Cardinality({g \in G : sol[g] \in Active})
SingleSolicitor == NumActive + (IF route THEN 1 ELSE 0) <= 1
====
