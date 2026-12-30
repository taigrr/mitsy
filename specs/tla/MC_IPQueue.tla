---- MODULE MC_IPQueue ----
\* Model instance for IPQueue: p1 pushes elements 1 and 2, p2 pushes 3.
EXTENDS IPQueue, TLC
CONSTANTS p1, p2
MCItems == (p1 :> {1, 2}) @@ (p2 :> {3})
====
