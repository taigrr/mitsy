---- MODULE MC_AuthReload ----
\* Model instance for AuthReload: d = connected with K (removed),
\* m = mid-auth with K, n = not yet accepted with L (kept), e = connected with L.
EXTENDS AuthReload, TLC
CONSTANTS d, m, n, e
MCKey == (d :> "K") @@ (m :> "K") @@ (n :> "L") @@ (e :> "L")
MCInit == (d :> "authed") @@ (m :> "pre") @@ (n :> "none") @@ (e :> "authed")
====
