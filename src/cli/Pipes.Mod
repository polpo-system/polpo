MODULE Pipes;  (** polpo: channels between loksh processes, over pipes *)

(* A Link joins this process to another one: what is sent to its channel out arrives, in order, at the channel in of
  the other side, and closing out closes the other side's in, as does the end of the other process. Two coroutines of
  Channels carry the values: one reads the pipe and sends to in, the other receives from out and writes to the pipe.
  Both wait in Channels, so the other coroutines of the process run meanwhile. Whole numbers (SendInt) and Data
  messages (bytes) cross to the other process; other messages cannot.

  Start(p, cap) makes a new process with fork: a copy of this one, without the coroutines spawned here, which runs p
  with a link to this one and ends when p returns (status 0), or with a trap or Ctrl+C (status 2). Wait gives its
  status. Exited(l) is a condition for Select that holds once the process has ended. Std(cap) is the link over the
  standard input and output, for loksh commands joined with | in a shell.

  On the wire a value is "I" and a number of 4 bytes, or "D", a length of 4 bytes and the bytes, the numbers with
  their lowest byte first. *)

IMPORT SYSTEM, Kernel, Linux0, Coroutines, Channels, Oberon0, Out;

CONST
  BufLen = 4096;  (* a pipe takes this much at once when select says it can be written *)
  CloExec = 80000H;  (* O_CLOEXEC *)
  NoHang = 1;  (* WNOHANG *)

TYPE
  Bytes* = POINTER TO ARRAY OF CHAR;

  Data* = POINTER TO DataDesc;  (** a message that crosses to another process: len bytes *)
  DataDesc* = RECORD (Channels.MsgDesc)
    len*: LONGINT;
    bytes*: Bytes  (** at least len of them *)
  END;

  Link* = POINTER TO LinkDesc;
  Exit = POINTER TO ExitDesc;
  ExitDesc = RECORD (Channels.ConditionDesc) link: Link END;  (* the process of link has ended *)

  LinkDesc* = RECORD
    in-, out-: Channels.Channel;  (** in: what the other side sends; out: what goes to it *)
    pid-: LONGINT;  (** the process made by Start; 0 for Std *)
    rd, wr: LONGINT;  (* the descriptors, -1 when closed *)
    done: Channels.Channel;  (* the writer sends to it when it has ended *)
    status: LONGINT;  (* of the process, -1 while it runs *)
    exit: Exit;  (* NIL before Exited *)
    pidfd: LONGINT;  (* readable once the process has ended; -1: none *)
    rbuf, wbuf: ARRAY BufLen OF CHAR;
    rpos, rlen, wlen: LONGINT;
    next: Link  (* in the list of the links of this process *)
  END;

  Proc* = PROCEDURE (l: Link);

  Carrier = POINTER TO CarrierDesc;
  CarrierDesc = RECORD (Coroutines.CorDesc) link: Link END;

  Orphan = POINTER TO OrphanDesc;
  OrphanDesc = RECORD pid: LONGINT; next: Orphan END;

VAR
  links: Link;
  orphans: Orphan;  (* processes of links dropped by a stop, not yet waited for *)
  prepared: BOOLEAN;

PROCEDURE Fail(s: ARRAY OF CHAR);
BEGIN
  Out.String("Pipes: "); Out.String(s); Out.Ln; HALT(100)
END Fail;

PROCEDURE CloseFd(VAR fd: LONGINT);
  VAR r: LONGINT;
BEGIN
  IF fd >= 0 THEN r := Linux0.Close0(fd); fd := -1 END
END CloseFd;

PROCEDURE Put4(VAR b: ARRAY OF CHAR; i, x: LONGINT);
BEGIN
  b[i] := CHR(x MOD 256); b[i + 1] := CHR(x DIV 100H MOD 256);
  b[i + 2] := CHR(x DIV 10000H MOD 256); b[i + 3] := CHR(x DIV 1000000H MOD 256)
END Put4;

PROCEDURE Get4(VAR b: ARRAY OF CHAR; i: LONGINT): LONGINT;
  VAR t: LONGINT;
BEGIN
  t := LONG(ORD(b[i + 3])); IF t >= 128 THEN DEC(t, 256) END;
  RETURN ((t * 100H + LONG(ORD(b[i + 2]))) * 100H + LONG(ORD(b[i + 1]))) * 100H + LONG(ORD(b[i]))
END Get4;

(* n bytes from the pipe of l into b[at..]; FALSE at its end or on an error *)
PROCEDURE Get(l: Link; VAR b: ARRAY OF CHAR; at, n: LONGINT): BOOLEAN;
  VAR r, k: LONGINT;
BEGIN
  WHILE n > 0 DO
    IF l.rpos = l.rlen THEN
      IF (l.rd < 0) OR ~Channels.WaitRead(l.rd, -1) THEN RETURN FALSE END;
      r := Linux0.Read0(l.rd, SYSTEM.ADR(l.rbuf[0]), BufLen);
      IF r > 0 THEN l.rpos := 0; l.rlen := r
      ELSIF (r = 0) OR ~(Linux0.Interrupted0(r) OR Linux0.WouldBlock0(r)) THEN RETURN FALSE
      END
    ELSE
      k := l.rlen - l.rpos; IF k > n THEN k := n END;
      SYSTEM.MOVE(SYSTEM.ADR(l.rbuf[l.rpos]), SYSTEM.ADR(b[at]), k);
      INC(l.rpos, k); INC(at, k); DEC(n, k)
    END
  END;
  RETURN TRUE
END Get;

(* n bytes at adr to the pipe of l; FALSE on an error (the other side has gone) *)
PROCEDURE Write(l: Link; adr, n: LONGINT): BOOLEAN;
  VAR r, k: LONGINT;
BEGIN
  WHILE n > 0 DO
    IF (l.wr < 0) OR ~Channels.WaitWrite(l.wr, -1) THEN RETURN FALSE END;
    k := n; IF k > BufLen THEN k := BufLen END;
    r := Linux0.Write0(l.wr, adr, k);
    IF r > 0 THEN INC(adr, r); DEC(n, r)
    ELSIF ~(Linux0.Interrupted0(r) OR Linux0.WouldBlock0(r)) THEN RETURN FALSE
    END
  END;
  RETURN TRUE
END Write;

PROCEDURE Flush(l: Link): BOOLEAN;
  VAR ok: BOOLEAN;
BEGIN
  ok := Write(l, SYSTEM.ADR(l.wbuf[0]), l.wlen); l.wlen := 0;
  RETURN ok
END Flush;

(* n bytes at adr into the buffer of l, written when it is full *)
PROCEDURE Put(l: Link; adr, n: LONGINT): BOOLEAN;
  VAR k: LONGINT;
BEGIN
  IF l.wlen + n > BufLen THEN
    IF ~Flush(l) THEN RETURN FALSE END;
    IF n > BufLen THEN RETURN Write(l, adr, n) END
  END;
  k := 0; WHILE k < n DO SYSTEM.GET(adr + k, l.wbuf[l.wlen]); INC(l.wlen); INC(k) END;
  RETURN TRUE
END Put;

(* reads the pipe and sends what comes to in; closes in at its end *)
PROCEDURE Reader(me: Coroutines.Coroutine);
  VAR l: Link; h: ARRAY 8 OF CHAR; d: Data; n: LONGINT;
BEGIN
  l := me(Carrier).link;
  LOOP
    IF ~Get(l, h, 0, 5) THEN EXIT END;
    IF h[0] = "I" THEN Channels.SendInt(l.in, Get4(h, 1))
    ELSIF h[0] = "D" THEN
      n := Get4(h, 1); IF n < 0 THEN EXIT END;
      NEW(d); d.len := n; IF n > 0 THEN NEW(d.bytes, n) ELSE NEW(d.bytes, 1) END;
      IF ~Get(l, d.bytes^, 0, n) THEN EXIT END;
      Channels.Send(l.in, d)
    ELSE EXIT  (* not a stream of values *)
    END
  END;
  CloseFd(l.rd); Channels.Close(l.in)
END Reader;

(* receives from out and writes to the pipe; after an error it only takes the values, until out is closed *)
PROCEDURE Writer(me: Coroutines.Coroutine);
  VAR l: Link; s: Channels.Selection; h: ARRAY 8 OF CHAR; d: Data; ok: BOOLEAN; i: LONGINT;
BEGIN
  l := me(Carrier).link; ok := TRUE;
  LOOP
    Channels.Clear(s); Channels.AddReceive(s, l.out);
    i := Channels.Select(s, FALSE);
    IF i < 0 THEN  (* nothing more for now: what was put goes out before waiting *)
      IF ok THEN ok := Flush(l) END;
      i := Channels.Select(s, TRUE)
    END;
    IF ~s.ok THEN EXIT END;
    IF s.msg = NIL THEN
      h[0] := "I"; Put4(h, 1, s.value);
      IF ok THEN ok := Put(l, SYSTEM.ADR(h[0]), 5) END
    ELSIF s.msg IS Data THEN
      d := s.msg(Data); h[0] := "D"; Put4(h, 1, d.len);
      IF ok THEN ok := Put(l, SYSTEM.ADR(h[0]), 5) & ((d.len = 0) OR Put(l, SYSTEM.ADR(d.bytes[0]), d.len)) END
    ELSE Fail("only numbers and Data go to another process")
    END
  END;
  IF ok THEN ok := Flush(l) END;
  CloseFd(l.wr); Channels.SendInt(l.done, 1)
END Writer;

PROCEDURE NewLink(rd, wr, cap, pid: LONGINT): Link;
  VAR l: Link; c: Carrier;
BEGIN
  NEW(l); l.rd := rd; l.wr := wr; l.pid := pid; l.status := -1; l.exit := NIL; l.pidfd := -1;
  l.in := Channels.New(cap); l.out := Channels.New(cap); l.done := Channels.New(1);
  l.rpos := 0; l.rlen := 0; l.wlen := 0;
  l.next := links; links := l;
  NEW(c); c.link := l; Channels.Spawn(c, Reader, 0);
  NEW(c); c.link := l; Channels.Spawn(c, Writer, 0);
  RETURN l
END NewLink;

(* after a stop: the links are closed, so that their processes see the end; those are waited for later *)
PROCEDURE Stopped;
  VAR l: Link; o: Orphan;
BEGIN
  l := links;
  WHILE l # NIL DO
    CloseFd(l.rd); CloseFd(l.wr); CloseFd(l.pidfd);
    IF (l.pid > 0) & (l.status < 0) THEN NEW(o); o.pid := l.pid; o.next := orphans; orphans := o END;
    l := l.next
  END;
  links := NIL
END Stopped;

(* the processes of dropped links that have ended *)
PROCEDURE Reap;
  VAR o, p: Orphan; st, r: LONGINT;
BEGIN
  o := orphans; p := NIL;
  WHILE o # NIL DO
    r := Linux0.Waitpid0(o.pid, SYSTEM.ADR(st), NoHang);
    IF r # 0 THEN IF p = NIL THEN orphans := o.next ELSE p.next := o.next END
    ELSE p := o
    END;
    o := o.next
  END
END Reap;

PROCEDURE Prepare;
  VAR r: LONGINT;
BEGIN
  IF ~prepared THEN r := Linux0.IgnoreSignal(Linux0.SIGPIPE); prepared := TRUE END;  (* writes to a closed pipe fail *)
  Oberon0.OnStop(Stopped);
  Reap
END Prepare;

(* the loop of the kernel in a child: after a trap or Ctrl+C the process ends *)
PROCEDURE ChildStopped;
BEGIN
  Linux0.Exit0(2)
END ChildStopped;

PROCEDURE ToErr(VAR s: ARRAY OF CHAR; len: LONGINT);
  VAR r: LONGINT;
BEGIN
  IF len > 0 THEN r := Linux0.Write0(2, SYSTEM.ADR(s[0]), len) END
END ToErr;

(** Close: closes out and waits until what was sent to it has been written *)
PROCEDURE Close*(l: Link);
  VAR x: LONGINT;
BEGIN
  IF ~Channels.Closed(l.out) THEN Channels.Close(l.out) END;
  IF Channels.ReceiveInt(l.done, x) THEN Channels.Close(l.done) END
END Close;

(** Start: a new process (fork) runs p with a link to this one, and ends when p returns. Values wait in up to cap places
  of each channel of the link. Only the main coroutine may start a process *)
PROCEDURE Start*(p: Proc; cap: LONGINT): Link;
  VAR a, b: ARRAY 2 OF LONGINT; pid: LONGINT; l: Link;
BEGIN
  IF ~Channels.Main() THEN Fail("Start in a spawned coroutine") END;
  Prepare;
  IF Linux0.Pipe0(SYSTEM.ADR(a[0]), CloExec) < 0 THEN Fail("no pipe") END;
  IF Linux0.Pipe0(SYSTEM.ADR(b[0]), CloExec) < 0 THEN CloseFd(a[0]); CloseFd(a[1]); Fail("no pipe") END;
  pid := Linux0.Fork0();
  IF pid < 0 THEN CloseFd(a[0]); CloseFd(a[1]); CloseFd(b[0]); CloseFd(b[1]); Fail("no new process") END;
  IF pid = 0 THEN  (* the child: a[0] to read, b[1] to write *)
    CloseFd(a[1]); CloseFd(b[0]);
    l := links; WHILE l # NIL DO CloseFd(l.rd); CloseFd(l.wr); CloseFd(l.pidfd); l := l.next END;
    links := NIL; orphans := NIL;
    Channels.Drop; Kernel.InstallLoop(ChildStopped); Out.writer := NIL;
    l := NewLink(a[0], b[1], cap, 0);
    p(l);
    Close(l); Linux0.Exit0(0)
  END;
  CloseFd(a[0]); CloseFd(b[1]);
  RETURN NewLink(b[0], a[1], cap, pid)
END Start;

(* the test of Exited: has the process ended? Its status is kept *)
PROCEDURE Ended(c: Channels.Condition): BOOLEAN;
  VAR l: Link; st, r: LONGINT;
BEGIN
  l := c(Exit).link;
  IF (l.pid <= 0) OR (l.status >= 0) THEN RETURN TRUE END;
  st := 0; r := Linux0.Waitpid0(l.pid, SYSTEM.ADR(st), NoHang);
  IF r = l.pid THEN
    IF st MOD 128 = 0 THEN l.status := st DIV 256 MOD 256 ELSE l.status := 128 + st MOD 128 END
  ELSIF r < 0 THEN l.status := 255
  ELSE RETURN FALSE
  END;
  CloseFd(l.pidfd);
  RETURN TRUE
END Ended;

(** Exited: a condition (Channels.AddCondition, WaitFor) that holds once the process of l has ended; at once for Std.
  Values it sent may still be on their way to l.in then: they come, and l.in is closed after them. The process is
  waited for through a descriptor (pidfd) where the kernel has it, else tested every 20 ms *)
PROCEDURE Exited*(l: Link): Channels.Condition;
BEGIN
  IF l.exit = NIL THEN
    NEW(l.exit); l.exit.link := l;
    IF l.pid > 0 THEN l.pidfd := Linux0.PidfdOpen0(l.pid, 0) END;
    IF l.pidfd >= 0 THEN Channels.InitCondition(l.exit, Ended, l.pidfd, FALSE, 0)
    ELSE l.pidfd := -1; Channels.InitCondition(l.exit, Ended, -1, FALSE, 20)
    END
  END;
  RETURN l.exit
END Exited;

(** Wait: closes out (Close), then waits until the process of l has ended and returns its exit status: 0 when p
  returned, 2 after a trap, 128 + n after signal n; 0 for Std *)
PROCEDURE Wait*(l: Link): LONGINT;
  VAR k: Link;
BEGIN
  Close(l);
  IF Channels.WaitFor(Exited(l), -1) THEN END;
  IF links = l THEN links := l.next
  ELSE k := links; WHILE (k # NIL) & (k.next # l) DO k := k.next END; IF k # NIL THEN k.next := l.next END
  END;
  IF l.pid > 0 THEN RETURN l.status ELSE RETURN 0 END
END Wait;

(** Std: the link over the standard input and output (loksh A.Send | loksh B.Receive). What Out writes goes to the
  standard error from then on, so that it does not mix with the values *)
PROCEDURE Std*(cap: LONGINT): Link;
BEGIN
  Prepare;
  IF Out.writer = NIL THEN Out.writer := ToErr END;
  RETURN NewLink(0, 1, cap, 0)
END Std;

(** NewData: a Data of len bytes *)
PROCEDURE NewData*(len: LONGINT): Data;
  VAR d: Data;
BEGIN
  NEW(d); d.len := len; IF len > 0 THEN NEW(d.bytes, len) ELSE NEW(d.bytes, 1) END;
  RETURN d
END NewData;

(** String: a Data with the characters of s up to 0X *)
PROCEDURE String*(s: ARRAY OF CHAR): Data;
  VAR d: Data; n: LONGINT;
BEGIN
  n := 0; WHILE (n < LEN(s)) & (s[n] # 0X) DO INC(n) END;
  d := NewData(n); IF n > 0 THEN SYSTEM.MOVE(SYSTEM.ADR(s[0]), SYSTEM.ADR(d.bytes[0]), n) END;
  RETURN d
END String;

(** GetString: the bytes of d into s, ended by 0X, cut when s is shorter *)
PROCEDURE GetString*(d: Data; VAR s: ARRAY OF CHAR);
  VAR n: LONGINT;
BEGIN
  n := d.len; IF n > LEN(s) - 1 THEN n := LEN(s) - 1 END;
  IF n > 0 THEN SYSTEM.MOVE(SYSTEM.ADR(d.bytes[0]), SYSTEM.ADR(s[0]), n) END;
  s[n] := 0X
END GetString;

END Pipes.
