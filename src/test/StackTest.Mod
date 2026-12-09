MODULE StackTest;  (** loksh StackTest.Run: a stack overflow, on the main stack and in a coroutine, also by a frame larger
  than the memory below a coroutine stack that cannot be touched, stops the command with a report, as other traps do;
  each case in a forked child whose fd 2 is a file. Then 3 MB of local variables on the main stack and in a coroutine *)

IMPORT SYSTEM, Linux0, Files, Out, Coroutines;

TYPE
  Node = POINTER TO NodeDesc;
  NodeDesc = RECORD x: LONGINT END;

CONST Big = 750000;  (* 3 MB of LONGINT *)

VAR checks, failed, depth, sum: LONGINT; neighbour: ARRAY 2 OF Coroutines.Coroutine;

PROCEDURE Check(what: ARRAY OF CHAR; ok: BOOLEAN);
BEGIN
  INC(checks);
  IF ~ok THEN INC(failed); Out.String("FAIL "); Out.String(what); Out.Ln END
END Check;

(* without end, 1 KB of stack a call *)
PROCEDURE Recurse(n: LONGINT): LONGINT;
  VAR a: ARRAY 256 OF LONGINT;
BEGIN
  a[n MOD 256] := n; depth := n;
  RETURN Recurse(n + 1) + a[0]
END Recurse;

PROCEDURE Deep(me: Coroutines.Coroutine);
  VAR x: LONGINT;
BEGIN
  x := Recurse(0)
END Deep;

(* a frame of 180 KB: on a stack of 64 KB, beyond the 64 KB below it *)
PROCEDURE Huge;
  VAR a: ARRAY 45000 OF LONGINT;
BEGIN
  a[0] := 1; depth := a[0]
END Huge;

PROCEDURE Wide(me: Coroutines.Coroutine);
BEGIN
  Huge
END Wide;

PROCEDURE Rest(me: Coroutines.Coroutine);
BEGIN
  Coroutines.Transfer(Coroutines.main)
END Rest;

(* the sum of 3 MB of local variables *)
PROCEDURE Sum(k: LONGINT): LONGINT;
  VAR a: ARRAY Big OF LONGINT; i, s: LONGINT;
BEGIN
  FOR i := 0 TO Big - 1 DO a[i] := i MOD 1000 + k END;
  s := 0; FOR i := 0 TO Big - 1 DO INC(s, a[i]) END;
  RETURN s
END Sum;

PROCEDURE Sums(me: Coroutines.Coroutine);
BEGIN
  sum := Sum(2); Coroutines.Transfer(Coroutines.main)
END Sums;

PROCEDURE Nil(me: Coroutines.Coroutine);
  VAR p: Node;
BEGIN
  p := NIL; p.x := 1
END Nil;

(* the child: fd 2 into the file name, then the case what *)
PROCEDURE Child(what: LONGINT; name: ARRAY OF CHAR);
  VAR fd, r: LONGINT; c: Coroutines.Coroutine;
BEGIN
  r := Linux0.Close0(2);
  fd := Linux0.Openat0(Linux0.ATFDCWD, SYSTEM.ADR(name[0]), Linux0.OWRonly + Linux0.OCREAT + Linux0.OTRUNC, 420);
  IF what = 0 THEN r := Recurse(0)
  ELSIF what = 1 THEN NEW(c); Coroutines.Init(c, Deep, 0); Coroutines.Start(c)
  ELSIF what = 2 THEN Nil(NIL)
  ELSIF what = 3 THEN NEW(c); Coroutines.Init(c, Nil, 0); Coroutines.Start(c)
  ELSE  (* a coroutine between two others, whichever way the system gives out memory *)
    NEW(neighbour[0]); Coroutines.Init(neighbour[0], Rest, 0); Coroutines.Start(neighbour[0]);
    NEW(c); Coroutines.Init(c, Wide, 0);
    NEW(neighbour[1]); Coroutines.Init(neighbour[1], Rest, 0); Coroutines.Start(neighbour[1]);
    Coroutines.Start(c)
  END;
  Linux0.Exit0(0)
END Child;

(* the wait status of a child running the case what *)
PROCEDURE Status(what: LONGINT; name: ARRAY OF CHAR): LONGINT;
  VAR pid, st, r: LONGINT;
BEGIN
  pid := Linux0.Fork0();
  IF pid = 0 THEN Child(what, name) END;
  st := 0; r := Linux0.Waitpid0(pid, SYSTEM.ADR(st), 0);
  RETURN st
END Status;

(* does the file name hold s? *)
PROCEDURE Has(name, s: ARRAY OF CHAR): BOOLEAN;
  VAR f: Files.File; R: Files.Rider; buf: ARRAY 4096 OF CHAR; n, i, j: LONGINT;
BEGIN
  f := Files.Old(name); IF f = NIL THEN RETURN FALSE END;
  Files.Set(R, f, 0); n := 0;
  WHILE (n < LEN(buf) - 1) & ~R.eof DO Files.Read(R, buf[n]); IF ~R.eof THEN INC(n) END END;
  i := 0;
  WHILE i < n DO
    j := 0; WHILE (s[j] # 0X) & (i + j < n) & (buf[i + j] = s[j]) DO INC(j) END;
    IF s[j] = 0X THEN RETURN TRUE END;
    INC(i)
  END;
  RETURN FALSE
END Has;

PROCEDURE Run*;
  VAR c: Coroutines.Coroutine;
BEGIN
  checks := 0; failed := 0;
  Check("an overflow of the main stack stops the command (status 2)", Status(0, "zq_stack0.txt") = 512);
  Check("its report", Has("zq_stack0.txt", ": stack overflow") & Has("zq_stack0.txt", "StackTest.Recurse"));
  Check("an overflow in a coroutine stops the command (status 2)", Status(1, "zq_stack1.txt") = 512);
  Check("its report", Has("zq_stack1.txt", ": stack overflow") & Has("zq_stack1.txt", "StackTest.Recurse"));
  Check("a NIL reference, the trap as before (status 2)", Status(2, "zq_stack2.txt") = 512);
  Check("its report", Has("zq_stack2.txt", "NIL reference") & Has("zq_stack2.txt", "StackTest.Nil"));
  Check("a NIL reference in a coroutine (status 2)", Status(3, "zq_stack3.txt") = 512);
  Check("its report", Has("zq_stack3.txt", "NIL reference") & Has("zq_stack3.txt", "StackTest.Nil"));
  Check("a frame beyond the memory below a coroutine stack (status 2)", Status(4, "zq_stack4.txt") = 512);
  Check("its report", Has("zq_stack4.txt", ": stack overflow") & Has("zq_stack4.txt", "StackTest.Huge"));
  Check("3 MB of local variables on the main stack", Sum(1) = 375000 * 999 + Big);
  NEW(c); Coroutines.Init(c, Sums, 8000000); Coroutines.Start(c);
  Check("3 MB of local variables in a coroutine with 8 MB of stack", sum = 375000 * 999 + 2 * Big);
  Out.String("StackTest: "); Out.Int(checks, 0); Out.String(" checks, "); Out.Int(failed, 0); Out.String(" failed"); Out.Ln
END Run;

END StackTest.
