MODULE CoroutinesTest;  (** loksh CoroutinesTest.Run: coroutines changing stacks, keeping their values and pointers
  through GC, ending, many of them one after the other *)

IMPORT Kernel, Out, Coroutines;

CONST Nodes = 2000;

TYPE
  Node = POINTER TO NodeDesc;
  NodeDesc = RECORD n: LONGINT; next: Node END;

VAR
  checks, failed: LONGINT;
  a, b, c, d: Coroutines.Coroutine;
  value, steps, depth, sum: LONGINT;
  real: LONGREAL;
  ok: BOOLEAN;

PROCEDURE Check(what: ARRAY OF CHAR; cond: BOOLEAN);
BEGIN
  INC(checks);
  IF ~cond THEN INC(failed); Out.String("FAIL "); Out.String(what); Out.Ln END
END Check;

(* a counts up, back to main after each step *)
PROCEDURE CountUp(me: Coroutines.Coroutine);
  VAR i: LONGINT;
BEGIN
  FOR i := 1 TO 100 DO value := i; Coroutines.Transfer(Coroutines.main) END
END CountUp;

(* b and c hand a value to each other, c gives it back to main at the end *)
PROCEDURE PingB(me: Coroutines.Coroutine);
BEGIN
  LOOP INC(value); INC(steps); Coroutines.Transfer(c) END
END PingB;

PROCEDURE PingC(me: Coroutines.Coroutine);
BEGIN
  LOOP
    value := value * 2; INC(steps);
    IF steps >= 20 THEN Coroutines.Transfer(Coroutines.main) ELSE Coroutines.Transfer(b) END
  END
END PingC;

PROCEDURE Recurse(n: LONGINT): LONGINT;
  VAR x: ARRAY 64 OF LONGINT; i: LONGINT;
BEGIN
  FOR i := 0 TO 63 DO x[i] := n END;
  IF n = 0 THEN RETURN 0 ELSE RETURN x[n MOD 64] + Recurse(n - 1) END
END Recurse;

(* deeper than the main stack would mind, on a stack of 1 MB *)
PROCEDURE Deep(me: Coroutines.Coroutine);
BEGIN
  sum := Recurse(depth);
  Coroutines.Transfer(Coroutines.main)
END Deep;

(* values that the compiler may keep in registers, whole numbers and reals, across many changes *)
PROCEDURE Registers(me: Coroutines.Coroutine);
  VAR i, j, k, m: LONGINT; x, y: LONGREAL;
BEGIN
  j := 0; k := 1; m := 7; x := 0.5; y := 0;
  FOR i := 1 TO 1000 DO
    INC(j, i); k := k * 3 MOD 1000003; m := m + j MOD 17; y := y + x;
    Coroutines.Transfer(Coroutines.main)
  END;
  value := j + k + m; real := y;
  Coroutines.Transfer(Coroutines.main)
END Registers;

PROCEDURE List(n: LONGINT): Node;
  VAR h, p: Node; i: LONGINT;
BEGIN
  h := NIL; FOR i := 1 TO n DO NEW(p); p.n := i; p.next := h; h := p END; RETURN h
END List;

PROCEDURE Garbage;
  VAR p: Node; i: LONGINT; s: POINTER TO ARRAY OF CHAR;
BEGIN
  FOR i := 1 TO 3000 DO NEW(p); NEW(s, 100) END
END Garbage;

PROCEDURE Total(h: Node): LONGINT;
  VAR t: LONGINT;
BEGIN
  t := 0; WHILE h # NIL DO INC(t, h.n); h := h.next END; RETURN t
END Total;

(* a list only this coroutine's stack points to, through collections while it waits; then a collection while it runs,
  when only the stack of the waiting main coroutine points to main's list *)
PROCEDURE Keep(me: Coroutines.Coroutine);
  VAR h: Node;
BEGIN
  h := List(Nodes);
  Coroutines.Transfer(Coroutines.main);
  ok := Total(h) = Nodes * (Nodes + 1) DIV 2;
  Garbage; Kernel.GC; Garbage; Kernel.GC;
  Coroutines.Transfer(Coroutines.main)
END Keep;

PROCEDURE Ends(me: Coroutines.Coroutine);
BEGIN
  INC(steps)
END Ends;

PROCEDURE Run*;
  VAR i, n, j, k, m: LONGINT; h: Node; y: LONGREAL;
BEGIN
  checks := 0; failed := 0;
  NEW(a); Coroutines.Init(a, CountUp, 0); Coroutines.Start(a);
  Check("the first step", value = 1);
  n := 1; FOR i := 2 TO 100 DO Coroutines.Transfer(a); IF value = i THEN INC(n) END END;
  Check("100 steps there and back", n = 100);
  value := 1; steps := 0;
  NEW(b); Coroutines.Init(b, PingB, 0); NEW(c); Coroutines.Init(c, PingC, 0);
  Coroutines.Start(b);
  Check("two coroutines, 20 steps between them", (steps = 20) & (value = 3070));
  depth := 1000; NEW(d); Coroutines.Init(d, Deep, 100000H); Coroutines.Start(d);
  Check("recursion 1000 deep, 256 KB of frames", sum = 500500);
  NEW(a); Coroutines.Init(a, Registers, 0); Coroutines.Start(a);
  j := 0; k := 1; m := 7; y := 0;
  FOR i := 1 TO 1000 DO INC(j, i); k := k * 3 MOD 1000003; m := m + j MOD 17; y := y + 0.5; Coroutines.Transfer(a) END;
  Check("whole numbers through 1000 changes", value = j + k + m);
  Check("reals through 1000 changes", real = y);
  Kernel.EnableGC;  (* the collector is off in the console: on for these checks *)
  h := List(Nodes); ok := FALSE;
  NEW(a); Coroutines.Init(a, Keep, 0); Coroutines.Start(a);
  Garbage; Kernel.GC; Garbage; Kernel.GC;
  Coroutines.Transfer(a);
  Check("a list on a waiting coroutine's stack", ok);
  Check("a list on the main stack while a coroutine collects", Total(h) = Nodes * (Nodes + 1) DIV 2);
  Kernel.DisableGC;
  steps := 0;
  FOR i := 1 TO 40000 DO NEW(a); Coroutines.Init(a, Ends, 0); Coroutines.Start(a) END;
  Check("40000 coroutines that end, their stacks given back", steps = 40000);
  Out.String("CoroutinesTest: "); Out.Int(checks, 0); Out.String(" checks, "); Out.Int(failed, 0);
  Out.String(" failed"); Out.Ln
END Run;

(** CoroutinesTest.Trap: a coroutine that traps; the next Run in the same loksh shows the main coroutine going on *)
PROCEDURE Fail(me: Coroutines.Coroutine);
  VAR p: Node;
BEGIN
  p := NIL; p.n := 1
END Fail;

PROCEDURE Trap*;
BEGIN
  NEW(a); Coroutines.Init(a, Fail, 0); Coroutines.Start(a)
END Trap;

END CoroutinesTest.
