MODULE PipesTest;  (** loksh PipesTest.Run: links to processes made with Pipes.Start: numbers there and back, Data, 100 KB
  of Data, four processes at once with Select, a trap, an exit status, values to a process that has ended, the child
  without the coroutines of its parent, coroutines of the parent running while it waits, Exited in a Select.
  A pipeline of two loksh: loksh PipesTest.Send 1000 | loksh PipesTest.Receive *)

IMPORT SYSTEM, Linux0, Out, In, Coroutines, Channels, Pipes;

CONST Big = 100000;

TYPE
  Node = POINTER TO NodeDesc;
  NodeDesc = RECORD x: LONGINT END;

  Ticker = POINTER TO TickerDesc;
  TickerDesc = RECORD (Coroutines.CorDesc) stop: Channels.Channel END;

VAR checks, failed, ticks: LONGINT;

PROCEDURE Check(what: ARRAY OF CHAR; ok: BOOLEAN);
BEGIN
  INC(checks);
  IF ~ok THEN INC(failed); Out.String("FAIL "); Out.String(what); Out.Ln END
END Check;

(* the children *)

PROCEDURE Echo(l: Pipes.Link);
  VAR x: LONGINT;
BEGIN
  WHILE Channels.ReceiveInt(l.in, x) DO Channels.SendInt(l.out, x + 1) END
END Echo;

PROCEDURE Upper(l: Pipes.Link);
  VAR m: Channels.Msg; d: Pipes.Data; i: LONGINT;
BEGIN
  WHILE Channels.Receive(l.in, m) DO
    d := m(Pipes.Data);
    FOR i := 0 TO d.len - 1 DO d.bytes[i] := CAP(d.bytes[i]) END;
    Channels.Send(l.out, d)
  END
END Upper;

(* the Data back, then the sum of its bytes *)
PROCEDURE Back(l: Pipes.Link);
  VAR m: Channels.Msg; d: Pipes.Data; i, s: LONGINT;
BEGIN
  IF Channels.Receive(l.in, m) THEN
    d := m(Pipes.Data); Channels.Send(l.out, d);
    s := 0; FOR i := 0 TO d.len - 1 DO INC(s, LONG(ORD(d.bytes[i]))) END;
    Channels.SendInt(l.out, s)
  END
END Back;

(* the sum of the numbers from a to b, one by one *)
PROCEDURE Range(l: Pipes.Link);
  VAR a, b, s: LONGINT;
BEGIN
  IF Channels.ReceiveInt(l.in, a) & Channels.ReceiveInt(l.in, b) THEN
    s := 0; WHILE a <= b DO INC(s, a); INC(a) END;
    Channels.SendInt(l.out, s)
  END
END Range;

PROCEDURE Crash(l: Pipes.Link);
  VAR p: Node; fd, r: LONGINT; name: ARRAY 16 OF CHAR;
BEGIN
  name := "/dev/null"; r := Linux0.Close0(2);
  fd := Linux0.Openat0(Linux0.ATFDCWD, SYSTEM.ADR(name[0]), Linux0.OWRonly, 0);  (* the trap report there *)
  p := NIL; p.x := 1
END Crash;

PROCEDURE Exit3(l: Pipes.Link);
BEGIN
  Linux0.Exit0(3)
END Exit3;

PROCEDURE Count(l: Pipes.Link);
BEGIN
  Channels.SendInt(l.out, Channels.Spawned())
END Count;

PROCEDURE Slow(l: Pipes.Link);
BEGIN
  Channels.Sleep(200); Channels.SendInt(l.out, 1)
END Slow;

(* until its in is closed *)
PROCEDURE Linger(l: Pipes.Link);
  VAR x: LONGINT;
BEGIN
  WHILE Channels.ReceiveInt(l.in, x) DO END
END Linger;

(* in the parent: counts every 10 ms until stop is closed *)
PROCEDURE Tick(me: Coroutines.Coroutine);
  VAR s: Channels.Selection;
BEGIN
  LOOP
    Channels.Clear(s); Channels.AddReceive(s, me(Ticker).stop); Channels.AddTimeout(s, 10);
    IF Channels.Select(s, TRUE) = 0 THEN EXIT END;
    INC(ticks)
  END
END Tick;

PROCEDURE Run*;
  VAR l: Pipes.Link; w: ARRAY 4 OF Pipes.Link; ch: ARRAY 4 OF Channels.Channel; m: Channels.Msg; d, e: Pipes.Data; t: Ticker;
    s: Channels.Selection; i, n, x, sum, got: LONGINT; ok: BOOLEAN; str: ARRAY 32 OF CHAR;
BEGIN
  checks := 0; failed := 0;
  l := Pipes.Start(Echo, 0); n := 0;
  FOR i := 1 TO 200 DO
    Channels.SendInt(l.out, i); IF Channels.ReceiveInt(l.in, x) & (x = i + 1) THEN INC(n) END
  END;
  Check("200 numbers there and back", n = 200);
  Check("the process ends with status 0", Pipes.Wait(l) = 0);
  l := Pipes.Start(Upper, 2);
  Channels.Send(l.out, Pipes.String("hello")); Channels.Send(l.out, Pipes.String("world"));
  ok := Channels.Receive(l.in, m) & (m IS Pipes.Data); IF ok THEN Pipes.GetString(m(Pipes.Data), str) END;
  ok := ok & (str = "HELLO") & Channels.Receive(l.in, m); IF ok THEN Pipes.GetString(m(Pipes.Data), str) END;
  Check("Data there and back", ok & (str = "WORLD") & (Pipes.Wait(l) = 0));
  l := Pipes.Start(Back, 0);
  d := Pipes.NewData(Big); sum := 0;
  FOR i := 0 TO Big - 1 DO d.bytes[i] := CHR(i MOD 251); INC(sum, i MOD 251) END;
  Channels.Send(l.out, d);
  ok := Channels.Receive(l.in, m) & (m IS Pipes.Data);
  IF ok THEN
    e := m(Pipes.Data); ok := e.len = Big;
    i := 0; WHILE ok & (i < Big) DO ok := e.bytes[i] = d.bytes[i]; INC(i) END
  END;
  Check("100 KB of Data there and back", ok & Channels.ReceiveInt(l.in, x) & (x = sum) & (Pipes.Wait(l) = 0));
  FOR i := 0 TO 3 DO
    w[i] := Pipes.Start(Range, 0);
    Channels.SendInt(w[i].out, i * 10000 + 1); Channels.SendInt(w[i].out, (i + 1) * 10000)
  END;
  sum := 0; got := 0; FOR i := 0 TO 3 DO ch[i] := w[i].in END;
  WHILE got < 4 DO
    Channels.Clear(s); FOR i := 0 TO 3 DO Channels.AddReceive(s, ch[i]) END;
    i := Channels.Select(s, TRUE);
    IF s.ok THEN INC(sum, s.value); INC(got) ELSE ch[i] := NIL END  (* closed: the case is switched off *)
  END;
  ok := TRUE; FOR i := 0 TO 3 DO ok := ok & (Pipes.Wait(w[i]) = 0) END;
  Check("four processes at once, results with Select", ok & (sum = 40000 * 40001 DIV 2));
  l := Pipes.Start(Crash, 0);
  Check("a trap: status 2, in closed", ~Channels.ReceiveInt(l.in, x) & (Pipes.Wait(l) = 2));
  l := Pipes.Start(Exit3, 0);
  FOR i := 1 TO 50000 DO Channels.SendInt(l.out, i) END;
  Check("values to a process that ended are dropped, its status", Pipes.Wait(l) = 3);
  NEW(t); t.stop := Channels.New(0); ticks := 0; Channels.Spawn(t, Tick, 0);
  l := Pipes.Start(Count, 0);
  Check("the child has only the coroutines of its link", Channels.ReceiveInt(l.in, x) & (x = 2) & (Pipes.Wait(l) = 0));
  l := Pipes.Start(Slow, 0);
  ok := Channels.ReceiveInt(l.in, x) & (Pipes.Wait(l) = 0);
  Channels.Close(t.stop); Channels.Wait;
  Check("coroutines run while main waits for a process", ok & (ticks >= 5));
  l := Pipes.Start(Slow, 0);
  Channels.Clear(s); Channels.AddReceive(s, l.in); Channels.AddCondition(s, Pipes.Exited(l));
  Channels.AddTimeout(s, 5000);
  i := Channels.Select(s, TRUE);
  IF i = 1 THEN ok := Channels.ReceiveInt(l.in, x) & (x = 1)  (* the end came first: the value still comes *)
  ELSE ok := (i = 0) & s.ok & (s.value = 1)
  END;
  Check("Exited in a Select with the values of the link", ok);
  Check("the end of the process", Channels.WaitFor(Pipes.Exited(l), 5000) & (Pipes.Wait(l) = 0));
  l := Pipes.Start(Linger, 0);
  Check("a process that runs on has not ended after 100 ms", ~Channels.WaitFor(Pipes.Exited(l), 100));
  Pipes.Close(l);
  Check("it ends when its link is closed", Channels.WaitFor(Pipes.Exited(l), 5000) & (Pipes.Wait(l) = 0));
  Out.String("PipesTest: "); Out.Int(checks, 0); Out.String(" checks, "); Out.Int(failed, 0);
  Out.String(" failed"); Out.Ln
END Run;

(** Send n: the numbers 1 to n and the text "end" to the standard output *)
PROCEDURE Send*;
  VAR l: Pipes.Link; i, n: LONGINT;
BEGIN
  In.Open; In.LongInt(n);
  l := Pipes.Std(0);
  FOR i := 1 TO n DO Channels.SendInt(l.out, i) END;
  Channels.Send(l.out, Pipes.String("end"));
  Pipes.Close(l)
END Send;

(** Receive: counts and adds the numbers from the standard input, until the text *)
PROCEDURE Receive*;
  VAR l: Pipes.Link; m: Channels.Msg; s: Channels.Selection; i, n, sum: LONGINT; str: ARRAY 16 OF CHAR;
BEGIN
  l := Pipes.Std(0); n := 0; sum := 0; str := "";
  LOOP
    Channels.Clear(s); Channels.AddReceive(s, l.in); i := Channels.Select(s, TRUE);
    IF ~s.ok THEN EXIT END;
    m := s.msg;
    IF m = NIL THEN INC(n); INC(sum, s.value) ELSE Pipes.GetString(m(Pipes.Data), str) END
  END;
  Out.String("received "); Out.Int(n, 0); Out.String(" numbers, sum "); Out.Int(sum, 0);
  Out.String(", then "); Out.String(str); Out.Ln
END Receive;

END PipesTest.
