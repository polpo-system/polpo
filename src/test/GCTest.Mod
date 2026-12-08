MODULE GCTest;  (** loksh GCTest.Run: the collector frees garbage, before and after the heap has grown *)

IMPORT Kernel, Out;

TYPE
  Block = POINTER TO ARRAY OF CHAR;

VAR checks, failed: LONGINT;

PROCEDURE Check(what: ARRAY OF CHAR; ok: BOOLEAN);
BEGIN
  INC(checks);
  IF ~ok THEN INC(failed); Out.String("FAIL "); Out.String(what); Out.Ln END
END Check;

(* n blocks of 1000 bytes that nothing points to *)
PROCEDURE Garbage(n: LONGINT);
  VAR b: Block; i: LONGINT;
BEGIN
  FOR i := 1 TO n DO NEW(b, 1000) END
END Garbage;

PROCEDURE Run*;
  VAR used, before: LONGINT; big: POINTER TO ARRAY OF Block; i: LONGINT;
BEGIN
  checks := 0; failed := 0;
  Kernel.EnableGC;  (* the collector is off in the console *)
  Kernel.GC; before := Kernel.Used();
  Garbage(2000); Kernel.GC; used := Kernel.Used();
  Check("2 MB of garbage freed", used - before < 200000);
  (* 40 MB kept, more than the heap has at the start: it grows *)
  NEW(big, 40); FOR i := 0 TO 39 DO NEW(big[i], 1000000) END;
  Check("40 MB kept", Kernel.Used() - before > 39000000);
  big := NIL; Kernel.GC; used := Kernel.Used();
  Check("the 40 MB freed after the heap grew", used - before < 200000);
  Garbage(2000); Kernel.GC; used := Kernel.Used();
  Check("2 MB of garbage freed after the heap grew", used - before < 200000);
  Kernel.DisableGC;
  Out.String("GCTest: "); Out.Int(checks, 0); Out.String(" checks, "); Out.Int(failed, 0); Out.String(" failed"); Out.Ln
END Run;

END GCTest.
