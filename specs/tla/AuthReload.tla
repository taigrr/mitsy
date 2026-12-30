---- MODULE AuthReload ----
\* Config reload of nkey users (Crush Mesh.SetClientUsers -> ReloadOptions)
\* racing with clients that are connected, mid-CONNECT, or not yet accepted.
\*
\* Go code modelled (paths relative to repo root, tag v2.15.4):
\*   server/reload.go:1990-1998   ReloadOptions holds reloadMu
\*   server/reload.go:2163-2164   setOpts(new) then applyOptions -> reloadAuthorization
\*   server/reload.go:2941-2978   reloadAuthorization: under s.mu, configureAuthorization
\*                                swaps s.nkeys (server/auth.go:322-336)
\*   server/reload.go:3026-3040   gathers EVERY entry of s.clients (no connectReceived filter)
\*   server/reload.go:3097,3122-3128 after s.mu.Unlock: per client
\*                                isClientAuthorizedWithReload(c,true), else authViolation
\*   server/server.go:4210        createClient adds the conn to s.clients at accept,
\*                                before CONNECT is received
\*   server/client.go:2370-2471   processConnect: unmarshal c.opts under c.mu, then
\*                                checkAuthentication
\*   server/auth.go:928-946       nkey lookup s.nkeys[c.opts.Nkey] under s.mu
\*   server/auth.go (after 946)   nonce signature check + registerWithAccount after unlock
\*
\* Abstractions: two nkeys, K (removed by the reload) and L (kept); one reload.
\* Signature verification always succeeds for the key the client holds. Each
\* recheck of one client is atomic (it runs under s.mu). Accounts, permissions,
\* subscriptions, callouts and JWTs are omitted. "looked" = lookup succeeded,
\* registration pending (it completes unconditionally unless closed).
EXTENDS Naturals, FiniteSets

CONSTANTS Clients, Key, InitSt

VARIABLES present, st, rel, pending

vars == <<present, st, rel, pending>>

States == {"none", "pre", "parsed", "looked", "authed", "closed"}

TypeOK == present \subseteq {"K", "L"} /\ st \in [Clients -> States]
          /\ rel \in {"idle", "recheck", "done"} /\ pending \subseteq Clients

Init == present = {"K", "L"} /\ st = InitSt /\ rel = "idle" /\ pending = {}

\* --- client goroutine (readLoop -> processConnect) ---
Accept(c) == st[c] = "none" /\ st' = [st EXCEPT ![c] = "pre"]
             /\ UNCHANGED <<present, rel, pending>>
Parse(c) == st[c] = "pre" /\ st' = [st EXCEPT ![c] = "parsed"]
            /\ UNCHANGED <<present, rel, pending>>
Lookup(c) == st[c] = "parsed" /\ UNCHANGED <<present, rel, pending>>
             /\ st' = [st EXCEPT ![c] = IF Key[c] \in present THEN "looked" ELSE "closed"]
Register(c) == st[c] = "looked" /\ st' = [st EXCEPT ![c] = "authed"]
               /\ UNCHANGED <<present, rel, pending>>

\* --- reload goroutine ---
Swap == rel = "idle" /\ present' = {"L"} /\ rel' = "recheck"
        /\ pending' = {c \in Clients : st[c] \notin {"none", "closed"}}
        /\ UNCHANGED st
\* isClientAuthorizedWithReload on the client's CURRENT c.opts:
\* before CONNECT (pre) it has no credentials and fails.
Recheck(c) == rel = "recheck" /\ c \in pending /\ pending' = pending \ {c}
              /\ st' = [st EXCEPT ![c] =
                    IF st[c] = "closed" THEN "closed"
                    ELSE IF st[c] = "pre" THEN "closed"
                    ELSE IF Key[c] \in present THEN st[c] ELSE "closed"]
              /\ UNCHANGED <<present, rel>>
Finish == rel = "recheck" /\ pending = {} /\ rel' = "done"
          /\ UNCHANGED <<present, st, pending>>

Next == Swap \/ Finish
        \/ \E c \in Clients : Accept(c) \/ Parse(c) \/ Lookup(c) \/ Register(c) \/ Recheck(c)

Spec == Init /\ [][Next]_vars

Quiet == rel = "done" /\ \A c \in Clients : st[c] \in {"authed", "closed"}

\* Once ReloadOptions has returned, no connection holding the removed nkey is
\* authenticated or about to complete authentication.
NoRemovedKeyAfterReload ==
    rel = "done" => \A c \in Clients : Key[c] = "K" => st[c] \notin {"looked", "authed"}

\* Docs/comments (reload.go:3123 "Disconnect any unauthorized clients"): only
\* unauthorized clients are disconnected; a client with a kept key is never closed.
NoSpuriousClose == \A c \in Clients : Key[c] = "L" => st[c] # "closed"
====
