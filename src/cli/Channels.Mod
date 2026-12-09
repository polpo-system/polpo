MODULE Channels;  (** polpo: channels between coroutines, as in Go: Spawn, Send, Receive, Close, Select, Sleep, and
  waiting for file descriptors and for conditions *)

(* The coroutines started with Spawn (module Coroutines) take turns: one runs until it waits (for a channel, a time or a
  file descriptor) or yields, then the next ready one runs. The main coroutine, the one that runs the command, takes
  part in the same way: while it waits, the others run. All changes of coroutines happen in this module, so the
  spawned ones run only while a coroutine is in one of its procedures: a command that returns leaves them where they
  are, and they go on with the next command that waits here. Wait runs them to their end.

  A channel holds up to cap values (New(cap)); with cap 0 a sender waits until a receiver takes the value. A value is
  a whole number (SendInt, ReceiveInt) and a pointer to an extension of MsgDesc (Send, Receive): each place of a
  channel carries both, and what the sender did not give is 0 or NIL. Close ends a channel: receivers get the values
  left in it, then FALSE.

  When every coroutine waits for a channel and none for a time or a file descriptor, nothing can go on: the deadlock
  is stopped with a trap, as are a send on a closed channel and a second Close. After a stop (Ctrl+C or a trap:
  Oberon0.Stopped) the spawned coroutines are dropped and their stacks given back. *)

IMPORT SYSTEM, Kernel, Linux0, Coroutines, Oberon0, Out;

CONST
  MaxCases* = 16;  (** cases of a Selection at most *)
  RecvCase = 1; SendCase = 2; ReadCase = 3; WriteCase = 4; TimeCase = 5;  (* kinds of cases *)
  CondCase = 6; CondFd = 7; CondTime = 8;  (* a condition case: in the queue of its condition, waiting for its
    descriptor, for its next test *)
  MaxFd = 1024;  (* file descriptors are waited for with select *)

TYPE
  Msg* = POINTER TO MsgDesc;  (** what a channel carries besides a number: an extension of MsgDesc *)
  MsgDesc* = RECORD END;

  Task = POINTER TO TaskDesc;
  Blocked = POINTER TO BlockedDesc;
  Waiter = POINTER TO WaiterDesc;
  Ints = POINTER TO ARRAY OF LONGINT;
  Msgs = POINTER TO ARRAY OF Msg;

  Condition* = POINTER TO ConditionDesc;
  Test* = PROCEDURE (c: Condition): BOOLEAN;

  (** something a coroutine can wait for: an extension of ConditionDesc, set up with InitCondition *)
  ConditionDesc* = RECORD
    test: Test;  (* NIL: Signal alone, or its descriptor or period, lets the waiters go on *)
    fd, period: LONGINT;  (* the descriptor (-1: none), the milliseconds between two tests (0: none) *)
    write, init: BOOLEAN;
    first, last: Waiter  (* the cases waiting for it *)
  END;

  Channel* = POINTER TO ChannelDesc;
  ChannelDesc* = RECORD
    cap, len, first: LONGINT;  (* the values: len of them from first on, in a ring of cap places *)
    ints: Ints; msgs: Msgs;
    closed: BOOLEAN;
    recv, recvLast, send, sendLast: Waiter  (* the cases waiting to receive, to send *)
  END;

  TaskDesc = RECORD
    cor: Coroutines.Coroutine;
    proc: Coroutines.Proc;
    next: Task;  (* in the queue of the ready ones *)
    queued: BOOLEAN;  (* it is there *)
    link: Task  (* in the list of all tasks *)
  END;

  BlockedDesc = RECORD  (* what a waiting coroutine waits for *)
    task: Task;
    gen: LONGINT;  (* a Blocked of an older gen was forgotten by Reset *)
    done, closed, ok: BOOLEAN;  (* done: a case was taken; closed: a send case was ended by Close *)
    case, int: LONGINT; msg: Msg;  (* the case taken, what a receive case got *)
    cases: Waiter
  END;

  WaiterDesc = RECORD  (* a case of a Blocked, in the queue of a channel or in the list of times or descriptors *)
    wait: Blocked;
    case, kind, int, fd, time: LONGINT;
    msg: Msg;  (* int and msg: the value of a send case *)
    ch: Channel;
    cond: Condition;
    next: Waiter;  (* in its queue *)
    also: Waiter  (* the next case of the same Blocked *)
  END;

  Selection* = RECORD  (** the cases of a Select: Clear, then AddReceive, AddSend, ... *)
    n: LONGINT;
    kind, fd, int: ARRAY MaxCases OF LONGINT;
    ch: ARRAY MaxCases OF Channel;
    out: ARRAY MaxCases OF Msg;
    cond: ARRAY MaxCases OF Condition;
    msg-: Msg;  (** what the receive case taken got *)
    value-: LONGINT;
    ok-: BOOLEAN  (** FALSE: the channel was closed and empty *)
  END;

  Fds = ARRAY MaxFd DIV 32 OF SET;

VAR
  main, cur: Task;
  ready, readyLast: Task;  (* the tasks that can go on, in turn *)
  all: Task;  (* the tasks of Spawn that have not ended *)
  live: LONGINT;  (* how many *)
  times, timesLast, fds, fdsLast: Waiter;  (* the cases waiting for a time, for a file descriptor *)
  gen, turn, polls: LONGINT;

PROCEDURE Fail(s: ARRAY OF CHAR);
BEGIN
  Out.String("Channels: "); Out.String(s); Out.Ln; HALT(100)
END Fail;

PROCEDURE MakeReady(t: Task);
BEGIN
  IF ~t.queued THEN
    t.next := NIL; t.queued := TRUE;
    IF ready = NIL THEN ready := t ELSE readyLast.next := t END;
    readyLast := t
  END
END MakeReady;

(* the first ready task, out of the queue *)
PROCEDURE NextReady(): Task;
  VAR t: Task;
BEGIN
  t := ready;
  IF t # NIL THEN
    ready := t.next; IF ready = NIL THEN readyLast := NIL END;
    t.next := NIL; t.queued := FALSE
  END;
  RETURN t
END NextReady;

(* t out of the queue of the ready ones, if it is there *)
PROCEDURE Unready(t: Task);
  VAR p: Task;
BEGIN
  IF ~t.queued THEN RETURN END;
  IF ready = t THEN
    ready := t.next; IF ready = NIL THEN readyLast := NIL END
  ELSIF ready # NIL THEN
    p := ready; WHILE (p.next # NIL) & (p.next # t) DO p := p.next END;
    IF p.next = t THEN p.next := t.next; IF readyLast = t THEN readyLast := p END END
  END;
  t.next := NIL; t.queued := FALSE
END Unready;

(* t runs; returns when the running coroutine runs again. The main coroutine also runs again when a task ends, and may
  be in the queue of the ready ones then *)
PROCEDURE SwitchTo(t: Task);
BEGIN
  IF t # cur THEN
    cur := t;
    IF t = main THEN Coroutines.Transfer(Coroutines.main) ELSE Coroutines.Transfer(t.cor) END;
    Unready(cur)
  END
END SwitchTo;

(* is the case w still waited for? *)
PROCEDURE Pending(w: Waiter): BOOLEAN;
BEGIN
  RETURN ~w.wait.done & (w.wait.gen = gen)
END Pending;

PROCEDURE Append(VAR first, last: Waiter; w: Waiter);
BEGIN
  w.next := NIL;
  IF first = NIL THEN first := w ELSE last.next := w END;
  last := w
END Append;

(* w out of the queue first..last, if it is there *)
PROCEDURE Unlink(VAR first, last: Waiter; w: Waiter);
  VAR p: Waiter;
BEGIN
  IF first = w THEN
    first := w.next; IF first = NIL THEN last := NIL END
  ELSIF first # NIL THEN
    p := first; WHILE (p.next # NIL) & (p.next # w) DO p := p.next END;
    IF p.next = w THEN p.next := w.next; IF last = w THEN last := p END END
  END;
  w.next := NIL
END Unlink;

(* the first case of the queue that is still waited for, taken out of it; NIL if there is none *)
PROCEDURE Take(VAR first, last: Waiter): Waiter;
  VAR w: Waiter;
BEGIN
  w := first;
  WHILE (w # NIL) & ~Pending(w) DO w := w.next END;
  IF w = NIL THEN
    first := NIL; last := NIL
  ELSE
    first := w.next; IF first = NIL THEN last := NIL END;
    w.next := NIL
  END;
  RETURN w
END Take;

(* the case w is taken: its coroutine can go on *)
PROCEDURE Complete(w: Waiter);
  VAR x: Blocked;
BEGIN
  x := w.wait; x.done := TRUE; x.case := w.case; MakeReady(x.task)
END Complete;

(* the cases of x out of their queues *)
PROCEDURE Unwait(x: Blocked);
  VAR w: Waiter;
BEGIN
  w := x.cases;
  WHILE w # NIL DO
    IF w.kind = RecvCase THEN IF w.ch # NIL THEN Unlink(w.ch.recv, w.ch.recvLast, w) END
    ELSIF w.kind = SendCase THEN IF w.ch # NIL THEN Unlink(w.ch.send, w.ch.sendLast, w) END
    ELSIF (w.kind = TimeCase) OR (w.kind = CondTime) THEN Unlink(times, timesLast, w)
    ELSIF w.kind = CondCase THEN Unlink(w.cond.first, w.cond.last, w)
    ELSE Unlink(fds, fdsLast, w)
    END;
    w := w.also
  END
END Unwait;

(* does the condition c hold? Without a test it holds whenever it is asked, after its descriptor, its period or Signal *)
PROCEDURE Holds(c: Condition): BOOLEAN;
BEGIN
  RETURN (c.test = NIL) OR c.test(c)
END Holds;

(* is the case w waiting to write to its descriptor? *)
PROCEDURE Writes(w: Waiter): BOOLEAN;
BEGIN
  RETURN (w.kind = WriteCase) OR (w.kind = CondFd) & w.cond.write
END Writes;

PROCEDURE ClearFds(VAR rd, wr: Fds);
  VAR i: LONGINT;
BEGIN
  i := 0; WHILE i < LEN(rd) DO rd[i] := {}; wr[i] := {}; INC(i) END
END ClearFds;

(* is fd ready to be read (write: written) after a select into rd and wr that returned r? A failed select (a closed
  descriptor) has each one tried alone: one with an error counts as ready, the read or write will tell *)
PROCEDURE FdReady(fd: LONGINT; write: BOOLEAN; r: LONGINT; VAR rd, wr: Fds): BOOLEAN;
BEGIN
  IF r > 0 THEN
    IF write THEN RETURN (fd MOD 32) IN wr[fd DIV 32] ELSE RETURN (fd MOD 32) IN rd[fd DIV 32] END
  ELSIF r < 0 THEN RETURN Linux0.Poll0(fd, write, 0) # 0
  ELSE RETURN FALSE
  END
END FdReady;

(* waits up to ms milliseconds (below 0: as long as it takes) for the times and file descriptors waited for, and makes
  ready the coroutines whose case came; FALSE if none is waited for *)
PROCEDURE Poll(ms: LONGINT): BOOLEAN;
  VAR rd, wr: Fds; tv: ARRAY 2 OF LONGINT; w, n: Waiter; r, max, now, d, t: LONGINT; any: BOOLEAN;
BEGIN
  any := FALSE; now := Kernel.GetTimer();
  w := times;
  WHILE w # NIL DO
    IF Pending(w) THEN
      any := TRUE; d := w.time - now; IF d < 0 THEN d := 0 END;
      IF (ms < 0) OR (d < ms) THEN ms := d END
    END;
    w := w.next
  END;
  ClearFds(rd, wr); max := 0; w := fds;
  WHILE w # NIL DO
    IF Pending(w) THEN
      any := TRUE;
      IF Writes(w) THEN INCL(wr[w.fd DIV 32], w.fd MOD 32) ELSE INCL(rd[w.fd DIV 32], w.fd MOD 32) END;
      IF w.fd >= max THEN max := w.fd + 1 END
    END;
    w := w.next
  END;
  IF ~any THEN RETURN FALSE END;
  t := 0;
  IF ms >= 0 THEN tv[0] := ms DIV 1000; tv[1] := ms MOD 1000 * 1000; t := SYSTEM.ADR(tv[0]) END;
  IF (max > 0) OR (ms # 0) THEN r := Linux0.Select0(max, SYSTEM.ADR(rd[0]), SYSTEM.ADR(wr[0]), 0, t) ELSE r := 0 END;
  w := fds;
  WHILE w # NIL DO
    n := w.next;
    IF Pending(w) & FdReady(w.fd, Writes(w), r, rd, wr) & ((w.kind # CondFd) OR Holds(w.cond)) THEN
      Unlink(fds, fdsLast, w); Complete(w)
    END;
    w := n
  END;
  now := Kernel.GetTimer(); w := times;
  WHILE w # NIL DO
    n := w.next;
    IF Pending(w) & (w.time - now <= 0) THEN
      IF (w.kind # CondTime) OR Holds(w.cond) THEN Unlink(times, timesLast, w); Complete(w)
      ELSE w.time := now + w.cond.period  (* tested again after its period *)
      END
    END;
    w := n
  END;
  RETURN TRUE
END Poll;

(* the running coroutine waits, or has put itself into the queue of the ready ones: the next one runs. Returns when this
  one runs again, or, for the main coroutine, when a task has ended *)
PROCEDURE Schedule;
  VAR t: Task; b: BOOLEAN;
BEGIN
  LOOP
    IF (times # NIL) OR (fds # NIL) THEN
      INC(polls); IF (ready = NIL) OR (polls MOD 64 = 0) THEN b := Poll(0) END
    END;
    t := NextReady();
    IF t # NIL THEN SwitchTo(t); EXIT
    ELSIF ~Poll(-1) THEN
      Fail("deadlock: every coroutine waits for a channel")
    END
  END
END Schedule;

(* after a stop: the tasks are dropped and their stacks given back, what was waited for is forgotten *)
PROCEDURE Reset;
  VAR t: Task;
BEGIN
  t := all;
  WHILE t # NIL DO Coroutines.Discard(t.cor); t := t.link END;
  t := ready; WHILE t # NIL DO t.queued := FALSE; t := t.next END;
  all := NIL; live := 0; ready := NIL; readyLast := NIL;
  times := NIL; timesLast := NIL; fds := NIL; fdsLast := NIL;
  INC(gen); cur := main
END Reset;

(* the first procedure of a task *)
PROCEDURE Body(me: Coroutines.Coroutine);
  VAR t, p: Task;
BEGIN
  t := cur;
  t.proc(me);
  DEC(live);
  IF all = t THEN all := t.link
  ELSE
    p := all; WHILE (p # NIL) & (p.link # t) DO p := p.link END;
    IF p # NIL THEN p.link := t.link END
  END;
  cur := main  (* Coroutines goes on with the main coroutine *)
END Body;

(** Spawn: c, which Spawn initialises, runs p(c) on a stack of size bytes (at least 64 KB); it starts when the running
  coroutine waits or yields. To give it parameters, extend Coroutines.CorDesc *)
PROCEDURE Spawn*(c: Coroutines.Coroutine; p: Coroutines.Proc; size: LONGINT);
  VAR t: Task;
BEGIN
  Oberon0.OnStop(Reset);
  NEW(t); t.cor := c; t.proc := p;
  Coroutines.Init(c, Body, size);
  t.link := all; all := t; INC(live);
  MakeReady(t)
END Spawn;

(** Yield: the coroutines that are ready run before the running one goes on *)
PROCEDURE Yield*;
BEGIN
  MakeReady(cur); Schedule; Unready(cur)
END Yield;

(** Step: the spawned coroutines that can go on run, those whose time or file descriptor came too, until each waits
  again; Step itself does not wait. An Oberon task of the desktop that calls it again and again lets them run in the
  background *)
PROCEDURE Step*;
  VAR b: BOOLEAN;
BEGIN
  IF cur # main THEN Fail("Step in a spawned coroutine") END;
  IF (times # NIL) OR (fds # NIL) THEN b := Poll(0) END;
  Yield
END Step;

(** Wait: the main coroutine waits until every spawned coroutine has ended *)
PROCEDURE Wait*;
BEGIN
  IF cur # main THEN Fail("Wait in a spawned coroutine") END;
  WHILE live > 0 DO Schedule END
END Wait;

(** Main: is the running coroutine the main one? *)
PROCEDURE Main*(): BOOLEAN;
BEGIN
  RETURN cur = main
END Main;

(** Drop: the spawned coroutines are dropped as after a stop (in the child of a fork, they are copies of the parent's) *)
PROCEDURE Drop*;
BEGIN
  IF cur # main THEN Fail("Drop in a spawned coroutine") END;
  Reset
END Drop;

(** Spawned: how many coroutines of Spawn have not ended *)
PROCEDURE Spawned*(): LONGINT;
BEGIN
  RETURN live
END Spawned;

(** New: a channel that holds up to cap values *)
PROCEDURE New*(cap: LONGINT): Channel;
  VAR c: Channel;
BEGIN
  IF cap < 0 THEN Fail("capacity below 0") END;
  NEW(c); c.cap := cap; c.len := 0; c.first := 0; c.closed := FALSE;
  IF cap > 0 THEN NEW(c.ints, cap); NEW(c.msgs, cap) END;
  RETURN c
END New;

(** Len: how many values c holds *)
PROCEDURE Len*(c: Channel): LONGINT;
BEGIN
  RETURN c.len
END Len;

(** Cap: how many values c can hold *)
PROCEDURE Cap*(c: Channel): LONGINT;
BEGIN
  RETURN c.cap
END Cap;

(** Closed: has c been closed? *)
PROCEDURE Closed*(c: Channel): BOOLEAN;
BEGIN
  RETURN c.closed
END Closed;

(** Clear: s without cases *)
PROCEDURE Clear*(VAR s: Selection);
BEGIN
  s.n := 0; s.msg := NIL; s.value := 0; s.ok := FALSE
END Clear;

PROCEDURE Add(VAR s: Selection; kind: LONGINT; c: Channel; fd, x: LONGINT; m: Msg);
BEGIN
  IF s.n = MaxCases THEN Fail("more than MaxCases cases") END;
  IF ((kind = ReadCase) OR (kind = WriteCase)) & ((fd < 0) OR (fd >= MaxFd)) THEN Fail("file descriptor out of range") END;
  s.kind[s.n] := kind; s.ch[s.n] := c; s.fd[s.n] := fd; s.int[s.n] := x; s.out[s.n] := m; s.cond[s.n] := NIL;
  INC(s.n)
END Add;

(** AddReceive: a case that receives from c; NIL: one that never comes. The cases are numbered from 0 on, in the order
  they are added *)
PROCEDURE AddReceive*(VAR s: Selection; c: Channel);
BEGIN
  Add(s, RecvCase, c, 0, 0, NIL)
END AddReceive;

(** AddSend: a case that sends m to c *)
PROCEDURE AddSend*(VAR s: Selection; c: Channel; m: Msg);
BEGIN
  Add(s, SendCase, c, 0, 0, m)
END AddSend;

(** AddSendInt: a case that sends x to c *)
PROCEDURE AddSendInt*(VAR s: Selection; c: Channel; x: LONGINT);
BEGIN
  Add(s, SendCase, c, 0, x, NIL)
END AddSendInt;

(** AddRead: a case that comes when the file descriptor fd (below 1024) can be read, or has an error *)
PROCEDURE AddRead*(VAR s: Selection; fd: LONGINT);
BEGIN
  Add(s, ReadCase, NIL, fd, 0, NIL)
END AddRead;

(** AddWrite: a case that comes when fd can be written, or has an error *)
PROCEDURE AddWrite*(VAR s: Selection; fd: LONGINT);
BEGIN
  Add(s, WriteCase, NIL, fd, 0, NIL)
END AddWrite;

(** AddTimeout: a case that comes after ms milliseconds *)
PROCEDURE AddTimeout*(VAR s: Selection; ms: LONGINT);
BEGIN
  Add(s, TimeCase, NIL, ms, 0, NIL)
END AddTimeout;

(** InitCondition: c is tested by test (NIL: it holds whenever it is asked); its waiters test it again when the
  descriptor fd (-1: none, else below 1024) can be read (write: written), every period milliseconds (0: not by time),
  and when Signal(c) is called. A descriptor should be ready only when the test may have changed; the test must not
  wait in Channels *)
PROCEDURE InitCondition*(c: Condition; test: Test; fd: LONGINT; write: BOOLEAN; period: LONGINT);
BEGIN
  IF fd >= MaxFd THEN Fail("file descriptor out of range") END;
  IF fd < 0 THEN fd := -1 END;
  IF period < 0 THEN period := 0 END;
  c.test := test; c.fd := fd; c.write := write; c.period := period; c.init := TRUE; c.first := NIL; c.last := NIL
END InitCondition;

(** AddCondition: a case that comes when c holds *)
PROCEDURE AddCondition*(VAR s: Selection; c: Condition);
BEGIN
  IF ~c.init THEN Fail("a condition without InitCondition") END;
  Add(s, CondCase, NIL, 0, 0, NIL); s.cond[s.n - 1] := c
END AddCondition;

(** Signal: what c tests may have changed: its waiters test it again, and those for whom it holds go on (without a
  test, all of them) *)
PROCEDURE Signal*(c: Condition);
  VAR w, n: Waiter;
BEGIN
  w := c.first;
  WHILE w # NIL DO
    n := w.next;
    IF ~Pending(w) THEN Unlink(c.first, c.last, w)
    ELSIF Holds(c) THEN Unlink(c.first, c.last, w); Complete(w)
    END;
    w := n
  END
END Signal;

(* takes case i of s if it can go on now; rd and wr: the descriptors that are ready *)
PROCEDURE Try(VAR s: Selection; i: LONGINT; VAR rd, wr: Fds): BOOLEAN;
  VAR c: Channel; w: Waiter; j: LONGINT;
BEGIN
  c := s.ch[i];
  IF s.kind[i] = RecvCase THEN
    IF c = NIL THEN RETURN FALSE END;
    IF c.len > 0 THEN
      j := c.first; s.value := c.ints[j]; s.msg := c.msgs[j]; s.ok := TRUE;
      c.msgs[j] := NIL; c.first := (j + 1) MOD c.cap; DEC(c.len);
      w := Take(c.send, c.sendLast);
      IF w # NIL THEN  (* the first waiting sender's value takes the free place *)
        j := (c.first + c.len) MOD c.cap; c.ints[j] := w.int; c.msgs[j] := w.msg; INC(c.len); Complete(w)
      END;
      RETURN TRUE
    END;
    w := Take(c.send, c.sendLast);
    IF w # NIL THEN s.value := w.int; s.msg := w.msg; s.ok := TRUE; Complete(w); RETURN TRUE END;
    IF c.closed THEN s.value := 0; s.msg := NIL; s.ok := FALSE; RETURN TRUE END;
    RETURN FALSE
  ELSIF s.kind[i] = SendCase THEN
    IF c = NIL THEN RETURN FALSE END;
    IF c.closed THEN Fail("send on a closed channel") END;
    w := Take(c.recv, c.recvLast);
    IF w # NIL THEN w.wait.int := s.int[i]; w.wait.msg := s.out[i]; w.wait.ok := TRUE; Complete(w); RETURN TRUE END;
    IF c.len < c.cap THEN
      j := (c.first + c.len) MOD c.cap; c.ints[j] := s.int[i]; c.msgs[j] := s.out[i]; INC(c.len);
      RETURN TRUE
    END;
    RETURN FALSE
  ELSIF s.kind[i] = ReadCase THEN RETURN (s.fd[i] MOD 32) IN rd[s.fd[i] DIV 32]
  ELSIF s.kind[i] = WriteCase THEN RETURN (s.fd[i] MOD 32) IN wr[s.fd[i] DIV 32]
  ELSIF s.kind[i] = CondCase THEN RETURN (s.cond[i].test # NIL) & s.cond[i].test(s.cond[i])
  ELSE RETURN s.fd[i] <= 0
  END
END Try;

(* the descriptors of the cases of s that are ready now, into rd and wr *)
PROCEDURE ReadyFds(VAR s: Selection; VAR rd, wr: Fds);
  VAR tv: ARRAY 2 OF LONGINT; i, max, r, fd: LONGINT; cr, cw: Fds;
BEGIN
  ClearFds(rd, wr); max := 0; i := 0;
  WHILE i < s.n DO
    fd := s.fd[i];
    IF s.kind[i] = ReadCase THEN INCL(rd[fd DIV 32], fd MOD 32); IF fd >= max THEN max := fd + 1 END
    ELSIF s.kind[i] = WriteCase THEN INCL(wr[fd DIV 32], fd MOD 32); IF fd >= max THEN max := fd + 1 END
    END;
    INC(i)
  END;
  IF max > 0 THEN
    tv[0] := 0; tv[1] := 0;
    r := Linux0.Select0(max, SYSTEM.ADR(rd[0]), SYSTEM.ADR(wr[0]), 0, SYSTEM.ADR(tv[0]));
    IF r <= 0 THEN
      ClearFds(cr, cw); i := 0;
      WHILE i < s.n DO
        fd := s.fd[i];
        IF (s.kind[i] = ReadCase) & FdReady(fd, FALSE, r, rd, wr) THEN INCL(cr[fd DIV 32], fd MOD 32)
        ELSIF (s.kind[i] = WriteCase) & FdReady(fd, TRUE, r, rd, wr) THEN INCL(cw[fd DIV 32], fd MOD 32)
        END;
        INC(i)
      END;
      rd := cr; wr := cw
    END
  END
END ReadyFds;

(** Select: takes a case of s that can go on now and returns its number; when several can, each gets its turn. When
  none can: waits until one can if wait, else returns -1. A receive case leaves what it got in s.msg, s.value, s.ok *)
PROCEDURE Select*(VAR s: Selection; wait: BOOLEAN): LONGINT;
  VAR rd, wr: Fds; x: Blocked; w: Waiter; c: Channel; i, k, start, now: LONGINT;
BEGIN
  ReadyFds(s, rd, wr);
  start := 0; IF s.n > 0 THEN start := turn MOD s.n; INC(turn) END;
  k := 0;
  WHILE k < s.n DO
    i := (start + k) MOD s.n;
    IF Try(s, i, rd, wr) THEN RETURN i END;
    INC(k)
  END;
  IF ~wait THEN RETURN -1 END;
  NEW(x); x.task := cur; x.gen := gen; x.done := FALSE; x.closed := FALSE; x.cases := NIL;
  now := Kernel.GetTimer(); i := 0;
  WHILE i < s.n DO
    NEW(w); w.wait := x; w.case := i; w.kind := s.kind[i]; c := s.ch[i]; w.ch := c;
    w.int := s.int[i]; w.msg := s.out[i]; w.fd := s.fd[i];
    IF w.kind = RecvCase THEN IF c # NIL THEN Append(c.recv, c.recvLast, w) END
    ELSIF w.kind = SendCase THEN IF c # NIL THEN Append(c.send, c.sendLast, w) END
    ELSIF w.kind = TimeCase THEN w.time := now + w.fd; Append(times, timesLast, w)
    ELSIF w.kind = CondCase THEN
      w.cond := s.cond[i]; Append(w.cond.first, w.cond.last, w);
      IF w.cond.fd >= 0 THEN  (* and for its descriptor *)
        w.also := x.cases; x.cases := w;
        NEW(w); w.wait := x; w.case := i; w.kind := CondFd; w.cond := s.cond[i]; w.fd := w.cond.fd;
        Append(fds, fdsLast, w)
      END;
      IF w.cond.period > 0 THEN  (* and for its next test *)
        w.also := x.cases; x.cases := w;
        NEW(w); w.wait := x; w.case := i; w.kind := CondTime; w.cond := s.cond[i];
        w.time := now + w.cond.period; Append(times, timesLast, w)
      END
    ELSE Append(fds, fdsLast, w)
    END;
    w.also := x.cases; x.cases := w;
    INC(i)
  END;
  WHILE ~x.done DO Schedule END;
  Unwait(x);
  i := x.case;
  IF s.kind[i] = SendCase THEN
    IF x.closed THEN Fail("send on a closed channel") END
  ELSIF s.kind[i] = RecvCase THEN
    s.msg := x.msg; s.value := x.int; s.ok := x.ok
  END;
  RETURN i
END Select;

(** Send: m to c; waits while c is full (or, with cap 0, until a receiver takes it) *)
PROCEDURE Send*(c: Channel; m: Msg);
  VAR s: Selection; i: LONGINT;
BEGIN
  Clear(s); AddSend(s, c, m); i := Select(s, TRUE)
END Send;

(** SendInt: x to c, as Send *)
PROCEDURE SendInt*(c: Channel; x: LONGINT);
  VAR s: Selection; i: LONGINT;
BEGIN
  Clear(s); AddSendInt(s, c, x); i := Select(s, TRUE)
END SendInt;

(** Receive: the next value of c into m, waiting for one; FALSE (and NIL) when c is closed and empty *)
PROCEDURE Receive*(c: Channel; VAR m: Msg): BOOLEAN;
  VAR s: Selection; i: LONGINT;
BEGIN
  Clear(s); AddReceive(s, c); i := Select(s, TRUE); m := s.msg;
  RETURN s.ok
END Receive;

(** ReceiveInt: the next value of c into x, as Receive *)
PROCEDURE ReceiveInt*(c: Channel; VAR x: LONGINT): BOOLEAN;
  VAR s: Selection; i: LONGINT;
BEGIN
  Clear(s); AddReceive(s, c); i := Select(s, TRUE); x := s.value;
  RETURN s.ok
END ReceiveInt;

(** Close: no more values are sent to c; the waiting receivers get FALSE *)
PROCEDURE Close*(c: Channel);
  VAR w: Waiter;
BEGIN
  IF c.closed THEN Fail("close of a closed channel") END;
  c.closed := TRUE;
  w := Take(c.recv, c.recvLast);
  WHILE w # NIL DO
    w.wait.int := 0; w.wait.msg := NIL; w.wait.ok := FALSE; Complete(w);
    w := Take(c.recv, c.recvLast)
  END;
  w := Take(c.send, c.sendLast);
  WHILE w # NIL DO w.wait.closed := TRUE; Complete(w); w := Take(c.send, c.sendLast) END
END Close;

(** Sleep: the running coroutine waits ms milliseconds, while the others run *)
PROCEDURE Sleep*(ms: LONGINT);
  VAR s: Selection; i: LONGINT;
BEGIN
  Clear(s); AddTimeout(s, ms); i := Select(s, TRUE)
END Sleep;

(** WaitRead: waits up to ms milliseconds (below 0: as long as it takes) until fd can be read or has an error; FALSE
  after ms *)
PROCEDURE WaitRead*(fd, ms: LONGINT): BOOLEAN;
  VAR s: Selection;
BEGIN
  Clear(s); AddRead(s, fd);
  IF Select(s, FALSE) = 0 THEN RETURN TRUE END;  (* ready now: before a timeout that is due too *)
  IF ms >= 0 THEN AddTimeout(s, ms) END;
  RETURN Select(s, TRUE) = 0
END WaitRead;

(** WaitWrite: as WaitRead, until fd can be written *)
PROCEDURE WaitWrite*(fd, ms: LONGINT): BOOLEAN;
  VAR s: Selection;
BEGIN
  Clear(s); AddWrite(s, fd);
  IF Select(s, FALSE) = 0 THEN RETURN TRUE END;
  IF ms >= 0 THEN AddTimeout(s, ms) END;
  RETURN Select(s, TRUE) = 0
END WaitWrite;

(** WaitFor: waits up to ms milliseconds (below 0: as long as it takes) until c holds; FALSE after ms *)
PROCEDURE WaitFor*(c: Condition; ms: LONGINT): BOOLEAN;
  VAR s: Selection;
BEGIN
  Clear(s); AddCondition(s, c);
  IF Select(s, FALSE) = 0 THEN RETURN TRUE END;
  IF ms >= 0 THEN AddTimeout(s, ms) END;
  RETURN Select(s, TRUE) = 0
END WaitFor;

BEGIN
  NEW(main); main.cor := Coroutines.main; cur := main
END Channels.
