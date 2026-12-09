MODULE ChannelsTest;  (** loksh ChannelsTest.Run: channels between coroutines, with and without places, Close, messages,
  Select with timeouts, Sleep, file descriptors, Yield, Wait, collections while tasks wait, the stop, conditions (by
  Signal, by period, by descriptor); the traps of a deadlock and of a send on a closed channel in forked children *)

IMPORT SYSTEM, Kernel, Linux0, Files, Out, Oberon0, Coroutines, Channels, Sockets;

CONST Nodes = 1000;

TYPE
  Node = POINTER TO NodeDesc;
  NodeDesc = RECORD n: LONGINT; next: Node END;

  Text = POINTER TO TextDesc;
  TextDesc = RECORD (Channels.MsgDesc) s: ARRAY 16 OF CHAR END;

  Worker = POINTER TO WorkerDesc;
  WorkerDesc = RECORD (Coroutines.CorDesc)
    in, out: Channels.Channel;
    n: LONGINT;
    cond: Channels.Condition
  END;

  Counter = POINTER TO CounterDesc;
  CounterDesc = RECORD (Channels.ConditionDesc) n, goal: LONGINT END;

VAR
  flag: BOOLEAN;
  checks, failed, got, logn: LONGINT;
  log: ARRAY 16 OF CHAR;
  client: Sockets.Socket;

PROCEDURE Check(what: ARRAY OF CHAR; ok: BOOLEAN);
BEGIN
  INC(checks);
  IF ~ok THEN INC(failed); Out.String("FAIL "); Out.String(what); Out.Ln END
END Check;

PROCEDURE NewWorker(in, out: Channels.Channel; n: LONGINT): Worker;
  VAR w: Worker;
BEGIN
  NEW(w); w.in := in; w.out := out; w.n := n; RETURN w
END NewWorker;

(* answers each number with the next one *)
PROCEDURE Echo(me: Coroutines.Coroutine);
  VAR w: Worker; x: LONGINT;
BEGIN
  w := me(Worker);
  WHILE Channels.ReceiveInt(w.in, x) DO Channels.SendInt(w.out, x + 1) END
END Echo;

(* 1 to n into out, then 1 into in *)
PROCEDURE Produce(me: Coroutines.Coroutine);
  VAR w: Worker; i: LONGINT;
BEGIN
  w := me(Worker);
  FOR i := 1 TO w.n DO Channels.SendInt(w.out, i) END;
  Channels.SendInt(w.in, 1)
END Produce;

(* closes out after n values from in *)
PROCEDURE Closer(me: Coroutines.Coroutine);
  VAR w: Worker; i, x: LONGINT; ok: BOOLEAN;
BEGIN
  w := me(Worker);
  FOR i := 1 TO w.n DO ok := Channels.ReceiveInt(w.in, x) END;
  Channels.Close(w.out)
END Closer;

(* 1 to n into out, then Close *)
PROCEDURE Count(me: Coroutines.Coroutine);
  VAR w: Worker; i: LONGINT;
BEGIN
  w := me(Worker);
  FOR i := 1 TO w.n DO Channels.SendInt(w.out, i) END;
  Channels.Close(w.out)
END Count;

PROCEDURE Word(c: Channels.Channel; s: ARRAY OF CHAR);
  VAR t: Text;
BEGIN
  NEW(t); COPY(s, t.s); Channels.Send(c, t)
END Word;

PROCEDURE Words(me: Coroutines.Coroutine);
  VAR w: Worker;
BEGIN
  w := me(Worker);
  Word(w.out, "one"); Word(w.out, "two"); Word(w.out, "three");
  Channels.Close(w.out)
END Words;

(* one number from in into got *)
PROCEDURE Sink(me: Coroutines.Coroutine);
  VAR w: Worker; x: LONGINT;
BEGIN
  w := me(Worker);
  IF Channels.ReceiveInt(w.in, x) THEN got := x END
END Sink;

(* n into out after n milliseconds *)
PROCEDURE Sleeper(me: Coroutines.Coroutine);
  VAR w: Worker;
BEGIN
  w := me(Worker);
  Channels.Sleep(w.n); Channels.SendInt(w.out, w.n)
END Sleeper;

PROCEDURE Writer(me: Coroutines.Coroutine);
  VAR r: LONGINT;
BEGIN
  Channels.Sleep(20); r := Sockets.SendString(client, "hi")
END Writer;

(* CHR(n) into the log three times, yielding after each *)
PROCEDURE Turns(me: Coroutines.Coroutine);
  VAR w: Worker; i: LONGINT;
BEGIN
  w := me(Worker);
  FOR i := 1 TO 3 DO log[logn] := CHR(w.n); INC(logn); Channels.Yield END
END Turns;

PROCEDURE Reached(c: Channels.Condition): BOOLEAN;
BEGIN RETURN c(Counter).n >= c(Counter).goal
END Reached;

PROCEDURE Flagged(c: Channels.Condition): BOOLEAN;
BEGIN RETURN flag
END Flagged;

PROCEDURE Never(c: Channels.Condition): BOOLEAN;
BEGIN RETURN FALSE
END Never;

(* waits for its condition, then sends 1 *)
PROCEDURE Await(me: Coroutines.Coroutine);
  VAR w: Worker;
BEGIN
  w := me(Worker);
  IF Channels.WaitFor(w.cond, -1) THEN Channels.SendInt(w.out, 1) END
END Await;

(* after n milliseconds: Signal to its condition *)
PROCEDURE SignalLater(me: Coroutines.Coroutine);
BEGIN
  Channels.Sleep(me(Worker).n); Channels.Signal(me(Worker).cond)
END SignalLater;

(* after n milliseconds: flag set, without Signal *)
PROCEDURE FlagLater(me: Coroutines.Coroutine);
BEGIN
  Channels.Sleep(me(Worker).n); flag := TRUE
END FlagLater;

PROCEDURE List(n: LONGINT): Node;
  VAR h, p: Node; i: LONGINT;
BEGIN
  h := NIL; FOR i := 1 TO n DO NEW(p); p.n := i; p.next := h; h := p END; RETURN h
END List;

PROCEDURE Total(h: Node): LONGINT;
  VAR t: LONGINT;
BEGIN
  t := 0; WHILE h # NIL DO INC(t, h.n); h := h.next END; RETURN t
END Total;

PROCEDURE Garbage;
  VAR p: Node; i: LONGINT; s: POINTER TO ARRAY OF CHAR;
BEGIN
  FOR i := 1 TO 3000 DO NEW(p); NEW(s, 100) END
END Garbage;

(* a list only this task's stack points to, kept while it waits and through a collection of its own *)
PROCEDURE Keeper(me: Coroutines.Coroutine);
  VAR w: Worker; h: Node; x: LONGINT; ok: BOOLEAN;
BEGIN
  w := me(Worker);
  h := List(Nodes); ok := Channels.ReceiveInt(w.in, x);
  Garbage; Kernel.GC;
  Channels.SendInt(w.out, Total(h))
END Keeper;

(* the forked child: fd 1 and 2 into files, then a deadlock (0) or a send on a closed channel *)
PROCEDURE Child(what: LONGINT; out, err: ARRAY OF CHAR);
  VAR fd, r, x: LONGINT; c: Channels.Channel; ok: BOOLEAN;
BEGIN
  r := Linux0.Close0(1);
  fd := Linux0.Openat0(Linux0.ATFDCWD, SYSTEM.ADR(out[0]), Linux0.OWRonly + Linux0.OCREAT + Linux0.OTRUNC, 420);
  r := Linux0.Close0(2);
  fd := Linux0.Openat0(Linux0.ATFDCWD, SYSTEM.ADR(err[0]), Linux0.OWRonly + Linux0.OCREAT + Linux0.OTRUNC, 420);
  c := Channels.New(0);
  IF what = 0 THEN ok := Channels.ReceiveInt(c, x)
  ELSE Channels.Close(c); Channels.SendInt(c, 1)
  END;
  Linux0.Exit0(0)
END Child;

PROCEDURE Status(what: LONGINT; out, err: ARRAY OF CHAR): LONGINT;
  VAR pid, st, r: LONGINT;
BEGIN
  pid := Linux0.Fork0();
  IF pid = 0 THEN Child(what, out, err) END;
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

PROCEDURE Basic;
  VAR w: Worker; c, d: Channels.Channel; s: Channels.Selection; i, n, x, y, sum: LONGINT; ok: BOOLEAN;
    m: Channels.Msg;
BEGIN
  w := NewWorker(Channels.New(0), Channels.New(0), 0); Channels.Spawn(w, Echo, 0);
  n := 0;
  FOR i := 1 TO 1000 DO
    Channels.SendInt(w.in, i); IF Channels.ReceiveInt(w.out, y) & (y = i + 1) THEN INC(n) END
  END;
  Channels.Close(w.in); Channels.Wait;
  Check("1000 numbers there and back, without places", n = 1000);
  Check("the task ended after Close", Channels.Spawned() = 0);
  c := Channels.New(3);
  Channels.SendInt(c, 1); Channels.SendInt(c, 2); Channels.SendInt(c, 3);
  Check("three places filled, nobody waits", (Channels.Len(c) = 3) & (Channels.Cap(c) = 3));
  Channels.Clear(s); Channels.AddSendInt(s, c, 4);
  Check("a send to a full channel without waiting", Channels.Select(s, FALSE) = -1);
  ok := Channels.ReceiveInt(c, x) & (x = 1) & Channels.ReceiveInt(c, y) & (y = 2);
  Channels.SendInt(c, 4); Channels.Close(c);
  ok := ok & Channels.ReceiveInt(c, x) & (x = 3) & Channels.ReceiveInt(c, y) & (y = 4);
  Check("values in order, around the ring", ok);
  Check("closed and empty: FALSE and 0", ~Channels.ReceiveInt(c, x) & (x = 0) & ~Channels.ReceiveInt(c, x));
  c := Channels.New(0); d := Channels.New(0);
  FOR i := 1 TO 8 DO Channels.Spawn(NewWorker(d, c, 500), Produce, 0) END;
  Channels.Spawn(NewWorker(d, c, 8), Closer, 0);
  sum := 0; n := 0;
  WHILE Channels.ReceiveInt(c, x) DO INC(sum, x); INC(n) END;
  Channels.Wait;
  Check("8 tasks send 500 numbers each to one channel", (n = 4000) & (sum = 8 * 125250));
  c := Channels.New(0); Channels.Spawn(NewWorker(NIL, c, 0), Words, 0);
  ok := Channels.Receive(c, m) & (m IS Text) & (m(Text).s = "one");
  ok := ok & Channels.Receive(c, m) & (m(Text).s = "two") & Channels.Receive(c, m) & (m(Text).s = "three");
  Check("messages", ok & ~Channels.Receive(c, m) & (m = NIL))
END Basic;

PROCEDURE Selects;
  VAR c, ca, cb: Channels.Channel; s: Channels.Selection; i, na, nb, sa, sb, t0, dt: LONGINT; ok: BOOLEAN;
BEGIN
  ca := Channels.New(0); cb := Channels.New(0);
  Channels.Spawn(NewWorker(NIL, ca, 100), Count, 0); Channels.Spawn(NewWorker(NIL, cb, 100), Count, 0);
  na := 0; nb := 0; sa := 0; sb := 0;
  WHILE (ca # NIL) OR (cb # NIL) DO
    Channels.Clear(s); Channels.AddReceive(s, ca); Channels.AddReceive(s, cb);
    i := Channels.Select(s, TRUE);
    IF i = 0 THEN IF s.ok THEN INC(na); INC(sa, s.value) ELSE ca := NIL END
    ELSIF s.ok THEN INC(nb); INC(sb, s.value)
    ELSE cb := NIL
    END
  END;
  Channels.Wait;
  Check("Select over two channels until both are closed", (na = 100) & (nb = 100) & (sa = 5050) & (sb = 5050));
  c := Channels.New(0);
  Channels.Clear(s); Channels.AddReceive(s, c);
  Check("nothing to receive, without waiting", Channels.Select(s, FALSE) = -1);
  got := 0; Channels.Spawn(NewWorker(c, NIL, 0), Sink, 0);
  Channels.Clear(s); Channels.AddSendInt(s, c, 7); Channels.AddTimeout(s, 5000);
  i := Channels.Select(s, TRUE); Channels.Wait;
  Check("a send case taken by a task", (i = 0) & (got = 7));
  t0 := Kernel.GetTimer();
  Channels.Clear(s); Channels.AddReceive(s, c); Channels.AddReceive(s, NIL); Channels.AddTimeout(s, 50);
  i := Channels.Select(s, TRUE); dt := Kernel.GetTimer() - t0;
  Check("the timeout case after 50 ms", (i = 2) & (dt >= 50) & (dt < 5000));
  c := Channels.New(3);
  Channels.Spawn(NewWorker(NIL, c, 300), Sleeper, 0); Channels.Spawn(NewWorker(NIL, c, 100), Sleeper, 0);
  Channels.Spawn(NewWorker(NIL, c, 200), Sleeper, 0);
  ok := Channels.ReceiveInt(c, na) & Channels.ReceiveInt(c, nb) & Channels.ReceiveInt(c, sa);
  Channels.Wait;
  Check("three tasks sleep, the shortest first", ok & (na = 100) & (nb = 200) & (sa = 300))
END Selects;

PROCEDURE Descriptors;
  VAR a, la, peer: Sockets.Address; l, server: Sockets.Socket; port, p, n: LONGINT; buf: ARRAY 16 OF CHAR;
    d: Channels.Condition;
BEGIN
  IF ~Sockets.ParseAddress("127.0.0.1", a) THEN Check("an address", FALSE); RETURN END;
  l := Sockets.ListenAt(a, 0, 4);
  IF (l = NIL) OR ~Sockets.LocalAddress(l, la, port) THEN Check("a listening socket", FALSE); RETURN END;
  client := Sockets.Connect(a, port); server := Sockets.Accept(l, peer, p);
  IF (client = NIL) OR (server = NIL) THEN Check("a connection", FALSE); RETURN END;
  Check("nothing to read: WaitRead false after 30 ms", ~Channels.WaitRead(server.fd, 30));
  Channels.Spawn(NewWorker(NIL, NIL, 0), Writer, 0);
  Check("WaitRead while a task writes after 20 ms", Channels.WaitRead(server.fd, 5000));
  n := Sockets.Receive(server, buf, 16);
  Check("what it wrote", (n >= 2) & (buf[0] = "h") & (buf[1] = "i"));
  NEW(d); Channels.InitCondition(d, NIL, server.fd, FALSE, 0);
  Channels.Spawn(NewWorker(NIL, NIL, 0), Writer, 0);
  Check("a condition on a descriptor", Channels.WaitFor(d, 5000));
  n := Sockets.Receive(server, buf, 16);
  Check("WaitWrite", Channels.WaitWrite(client.fd, 1000));
  Channels.Wait;
  Sockets.Close(client); Sockets.Close(server); Sockets.Close(l)
END Descriptors;

PROCEDURE Conditions;
  VAR c: Counter; e, q: Channels.Condition; w: Worker; s: Channels.Selection; i, t0, dt: LONGINT; ok: BOOLEAN;
BEGIN
  NEW(c); c.n := 0; c.goal := 3; Channels.InitCondition(c, Reached, -1, FALSE, 0);
  w := NewWorker(NIL, Channels.New(1), 0); w.cond := c; Channels.Spawn(w, Await, 0);
  ok := TRUE;
  FOR i := 1 TO 2 DO INC(c.n); Channels.Signal(c); Channels.Yield; ok := ok & (Channels.Len(w.out) = 0) END;
  Check("not before the condition holds", ok);
  INC(c.n); Channels.Signal(c); Channels.Yield;
  Check("Signal, and the condition holds", Channels.Len(w.out) = 1);
  Check("a condition that holds at once", Channels.WaitFor(c, 0));
  NEW(e); Channels.InitCondition(e, NIL, -1, FALSE, 0);
  w := NewWorker(NIL, NIL, 30); w.cond := e; Channels.Spawn(w, SignalLater, 0);
  t0 := Kernel.GetTimer(); ok := Channels.WaitFor(e, 5000); dt := Kernel.GetTimer() - t0;
  Check("a condition without a test comes with Signal", ok & (dt >= 30));
  NEW(q); Channels.InitCondition(q, Flagged, -1, FALSE, 20); flag := FALSE;
  Channels.Spawn(NewWorker(NIL, NIL, 50), FlagLater, 0);
  t0 := Kernel.GetTimer(); ok := Channels.WaitFor(q, 5000); dt := Kernel.GetTimer() - t0;
  Check("a condition tested every 20 ms", ok & (dt >= 50) & (dt < 4000));
  NEW(q); Channels.InitCondition(q, Never, -1, FALSE, 10);
  Check("a condition that never holds: the timeout", ~Channels.WaitFor(q, 50));
  NEW(e); Channels.InitCondition(e, NIL, -1, FALSE, 0);
  w := NewWorker(NIL, NIL, 20); w.cond := e; Channels.Spawn(w, SignalLater, 0);
  Channels.Clear(s); Channels.AddReceive(s, Channels.New(0)); Channels.AddCondition(s, e); Channels.AddTimeout(s, 5000);
  Check("a condition among other cases", Channels.Select(s, TRUE) = 1);
  Channels.Wait
END Conditions;

PROCEDURE Others;
  VAR c, out: Channels.Channel; s: Channels.Selection; i, x, n: LONGINT; ok: BOOLEAN;
BEGIN
  logn := 0;
  Channels.Spawn(NewWorker(NIL, NIL, ORD("A")), Turns, 0); Channels.Spawn(NewWorker(NIL, NIL, ORD("B")), Turns, 0);
  Channels.Wait; log[logn] := 0X;
  Check("two tasks that yield take turns", log = "ABABAB");
  Kernel.EnableGC;  (* the collector is off in the console: on for this check *)
  c := Channels.New(0); out := Channels.New(5);
  FOR i := 1 TO 5 DO Channels.Spawn(NewWorker(c, out, 0), Keeper, 0) END;
  Channels.Yield;
  Garbage; Kernel.GC; Garbage; Kernel.GC;
  FOR i := 1 TO 5 DO Channels.SendInt(c, 0) END;
  n := 0; FOR i := 1 TO 5 DO IF Channels.ReceiveInt(out, x) & (x = Nodes * (Nodes + 1) DIV 2) THEN INC(n) END END;
  Channels.Wait;
  Kernel.DisableGC;
  Check("lists on the stacks of waiting tasks, through collections", n = 5);
  c := Channels.New(0); Channels.Spawn(NewWorker(c, NIL, 0), Sink, 0); Channels.Yield;
  Check("a task waits", Channels.Spawned() = 1);
  Oberon0.Stopped;
  Check("after a stop it is dropped", Channels.Spawned() = 0);
  Channels.Clear(s); Channels.AddSendInt(s, c, 5);
  Check("and its receive forgotten", Channels.Select(s, FALSE) = -1);
  got := 0; Channels.Spawn(NewWorker(c, NIL, 0), Sink, 0); Channels.SendInt(c, 9); Channels.Wait;
  Check("a new task after the stop", got = 9);
  ok := Status(0, "zq_chan0.txt", "zq_chan0e.txt") = 512;
  Check("a deadlock stops the command (status 2)", ok & Has("zq_chan0.txt", "deadlock"));
  ok := Status(1, "zq_chan1.txt", "zq_chan1e.txt") = 512;
  Check("a send on a closed channel stops it", ok & Has("zq_chan1.txt", "send on a closed channel"))
END Others;

PROCEDURE Run*;
BEGIN
  checks := 0; failed := 0;
  Basic; Selects; Descriptors; Conditions; Others;
  Out.String("ChannelsTest: "); Out.Int(checks, 0); Out.String(" checks, "); Out.Int(failed, 0);
  Out.String(" failed"); Out.Ln
END Run;

END ChannelsTest.
