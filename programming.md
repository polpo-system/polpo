# Writing Commands for polpo

This note is for those who want to write modules and commands of their own for polpo. It explains
how a command is called and how it gets its parameters, where the compiled objects go, what
happens when a command is stopped, how a command can do several things at once, and how to write
code that the compilers of all eleven ports accept. If Oberon is new to you, read
gentle-introduction.md first; it shows the same things more slowly.

## Modules and commands

An Oberon module is one source file, from MODULE Name; to END Name.; what it exports is marked
with an asterisk. A command is an exported procedure without parameters. Here is a small one:

    MODULE greet;
    IMPORT Texts, Out;

    PROCEDURE Hello*;
      VAR A: Texts.Reader; name: ARRAY 64 OF CHAR;
    BEGIN
      Texts.OpenArgs(A);
      IF ~Texts.Arg(A, name) THEN Out.String("usage: greet.Hello name"); Out.Ln; RETURN END;
      Out.String("hello, "); Out.String(name); Out.Ln
    END Hello;

    END greet.

We compile it and call it:

    bin/x86/loksh compiler.Compile /s greet.Mod
    bin/x86/loksh greet.Hello world

The compiler writes two files, obj/x86/greet.Obj (the code) and obj/x86/greet.Sym (the
interface). The /s lets it write a new symbol file. You need it the first time, and whenever the
exports of the module change; the modules that import a changed module must then be compiled
again, because each of them recorded the interface it was compiled against. (Note: the x86
compiler can also put the interface inside the .Obj, as Native Oberon did, if you give it /i.
Nowadays every port writes a separate .Sym.) Choose names that polpo does not use yet: loksh name
says "module not found" for a free one.

The other ports have their own compilers: acompiler for ARM, a7compiler for ARMv7, rvcompiler for
RISC-V, rv64compiler for RISC-V 64, a64compiler for AArch64, x64compiler for x86-64, mcompiler for
MIPS, pcompiler for PowerPC and kcompiler for the 68020. All of them also run on x86 as cross compilers. A module is loaded the first time one of its
commands is called, or when a module that imports it is loaded; its body (the statements between
BEGIN and END Name.) runs then, once.

Where do the objects go? A compiler writes into obj/<arch>/ of the current directory if there is
one, and otherwise into the polpo directory. The loader looks for obj/<arch>/Name.Obj in the
current directory first and then in polpo's, each time it loads a module. So a project with its
own obj/<arch>/ uses its own objects while you work in it, and polpo's directory stays clean.

### Trying a changed system module in a directory of its own

The same rule lets you replace a module of polpo itself for a while, without touching polpo:
make a directory with an obj/<arch>/ in it, compile your changed copy of the module there (or
copy an object you already have into it), and run loksh in that directory. There, your object
is loaded instead of polpo's; everywhere else polpo's is. When you are done, leave the directory
behind; nothing in polpo has changed, so there is nothing to undo.

    mkdir -p /tmp/try/obj/x86 /tmp/try/obj/arm && cd /tmp/try
    cp ~/polpo/src/cli/arm/OBC.Mod .       # a copy of a module of the ARM compiler, changed
    loksh compiler.Compile OBC.Mod         # its object goes to /tmp/try/obj/x86/OBC.Obj
    loksh acompiler.Compile Test.Mod       # the ARM compiler, with your OBC: /tmp/try/obj/arm/Test.Obj

This works for any module that is loaded from an object file, and for every port (obj/arm,
obj/riscv and so on, with that port's loksh). Three things to keep in mind:

- The modules linked into loksh itself are not loaded from objects: Linux0, Kernel, Root,
  Modules0 and loksh (on x86 also Files). To try a change of one of them you build a new loksh.
- Keep the interface. If your copy exports something different, every module that imports it
  must be compiled into the same directory too; otherwise loading stops with "imports
  incompatible version". A changed body with the same exports needs nothing else.
- A module is loaded once per loksh process and then stays. After compiling, start a new loksh
  (an interactive one keeps the old module), and start it in the directory with your objects.

The compilers write their output there as well, into obj/<arch>/ of the current directory when it
exists, so make one for every port you compile for; a test module compiled there then does not
end up in polpo either.

## Looking at module interfaces

To see what a module exports without reading its source, ask the browser. It reads the interface
from the module's symbol file:

    $ bin/x86/loksh browser.ShowDef fs
    DEFINITION fs;

        IMPORT
            Linux0, Kernel, Files, Root, Texts, Objects, Modules, Modules0, Objects0, Display, Fonts, Reals, Texts0,
            Oberon0, Out;

        PROCEDURE Cd*;
        PROCEDURE Cp*;
        ...
    END fs.

For a library you see its types, variables and procedures with their parameters:

    $ bin/x86/loksh browser.ShowDef Oberon0
    DEFINITION Oberon0;
        ...
        TYPE
            Cleanup* = PROCEDURE;
            ParList* = POINTER TO ParRec;
            ParRec* = RECORD
                text*: Texts0.Text;
                pos*: LONGINT;
            END;
        ...
        PROCEDURE OnStop*(p: Cleanup);
        PROCEDURE Stopped*;
        ...

browser.ShowDef module /e also writes out the fields a record inherits from its base types (without
/e an extension shows only as RECORD (Base)), and /d adds the offsets of record fields, the
addresses of variables and the offsets of parameters. The module can be given as a path too,
browser.ShowDef src/cli/net.Mod, and browser.Help lists the commands and options. In the desktop,
the browser of the port shows the definition of a selected module name in a viewer:
XBrowser.ShowDef ^ on x86, ABrowser.ShowDef ^ on ARM, RBrowser.ShowDef ^ on ARMv7, RISC-V, MIPS,
PowerPC and the 68020.
They write the same text as the console browser.

Every port has its own console browser, with the same commands, reading the symbol files of its
port: qemu-riscv32 bin/riscv/loksh browser.ShowDef fs shows the RISC-V interface. The definitions
are the same on all ports except for the IMPORT line (on x86 it lists every module in the symbol
file's module table, elsewhere only the modules the interface refers to), and except for the few
modules that differ between ports, as Linux0 and Kernel.

The code a compiler made can be read as instructions with the decoder of the port, a desktop
command that opens a viewer: VDecoder.Obj fs on RISC-V, M2Decoder.Obm on MIPS, A32Decoder.Obj on
ARMv7, KDecoder.Obj on the 68020. KDecoder.File fs fs.dec writes the same text into a file and
also works in the console. The decoders show the blocks of the object file (imports, exports,
commands, constants, the objects used from other modules), then the code procedure by procedure;
with \r they add the variables of each procedure from the reference block.

## Parameters and output

A command reads its parameters itself. Texts.OpenArgs(A) opens them, and Texts.Arg(A, s) gives one
after the other: blanks separate them, quotes ("...") keep blanks inside one, and the end of the
line or a ~ ends them. Arg returns FALSE when there are no more. In the desktop, Module.Command
args ~ written in a text calls the same command with the same parameters, so a console command
works in both worlds.

Write output with Out: Out.String, Out.Int(x, width), Out.Char, Out.Ln, Out.Hex(x) (a blank and 8
hexadecimal digits), Out.Real, Out.LongReal and their fixed-point forms Out.RealFix and
Out.LongRealFix, as in ETH Oberon. Out.HexDigits(x, n) writes x as an unsigned hexadecimal number of
at least n digits, with leading zeros and without a blank, 8 digits for n <= 0, as Out.Hex(x, n)
does in OO2C; the modules polpo shares with voc use it. It writes to the terminal, and in
the desktop into System.Log a line at a time (the rest of a line comes when the command has ended);
in the desktop Out.Open sends it to a viewer of its own instead, until Out.Close. Out.writer, a
procedure variable, is where the output goes: NIL, the default, is the terminal, and the desktop
points it at System.Log; a command that must know whether it runs in the desktop can test it, as
portia does. The same Out serves the modules polpo shares with voc. The older console module out
writes through Out and is deprecated; it remains for packages that still import it.

In reads the parameters of the command (In.Open, then In.Int, In.Name, In.String, In.Real, and
In.Done to see whether they were there), in the console from the command line and in the desktop
from the text after the command; ^ instead of the parameters takes the latest selection, * the
marked viewer, both only in the desktop. Strings (conversions between numbers, dates and strings)
works in both too. A program that uses Out, Texts.Arg or In, and asks no questions runs unchanged
in the console and in the desktop. Reading the terminal itself (stdin, as the shell does) and
writing to it directly work only in the console.

Texts, imported above for OpenArgs and Arg, is also Show, ShowPlain, ReplaceIn, DeleteLines and the
rest of the ETH text interface, and it needs Display and Fonts, although nothing opens a window
before the desktop starts. The older module texts has the same OpenArgs, Arg, Show, ShowPlain,
Replace (its name for ReplaceIn: in Texts, Replace is the ETH procedure on a live text) and
DeleteLines, and the same types, since both take them from Texts0; it lacks the parts tied to the
viewers of the desktop, and needs neither Display nor Fonts.

Every console session loads Texts, Display and Fonts, because the shell imports Texts, and so do
most console commands. With the shell, oberon and system importing texts instead, a console
session holds these bytes of modules after it has started (system.ShowModules, the line TOTAL;
measured with polpo 1.5):

    port            with Texts   with texts    less
    x86                 227725       184138   43587
    ARM                 287888       225124   62764
    ARMv7               273528       219152   54376
    RISC-V              251104       202464   48640
    MIPS, MIPS BE       260624       209888   50736
    PowerPC             270336       218280   52056

That is a fifth less. The resident memory of the process changes little, because loksh takes its
heap when it starts and loads the modules into it: 16692 kB against 16632 kB on x86. The saving
lasts until a module that imports Texts is loaded, and fs, tar, net, the compilers and most other
console commands import it; each of them uses only what texts has. building.md tells how to build
a console that keeps to texts. A package meant for such a console imports texts and depends on
console-base; for a package that depends on console, which is almost every package, Texts costs
nothing further.

When the parameters are missing or wrong, print a line usage: module.Command ... that says what the
command does. Options are words that start with a slash, after the command or after its
parameters, as in compiler.Compile /s file, portia.Install /y name, browser.ShowDef Oberon0 /e or
fs.Ls /l. (A few older commands also take options starting with -, as grep -i.) Since paths can
start with a slash too, accept only the option words your command knows. A console module should
also have a Help command that describes its commands, with examples; loksh module alone lists the
commands of a module and points to module.Help.

(Remarks: console modules have lowercase names, as net, fs, gzip and tar; desktop modules are
capitalised, as System, Edit and ZipTool. A tool meant for both worlds is usually three modules:
Xxx0 with the work and no console or desktop imports, xxx with the console commands, and Xxx with
the desktop commands. A plain text tools/Xxx.Tool describes it, with commands to click.)

## How loksh runs commands

loksh Module.Command args runs one command and exits. loksh alone is an interactive shell, and
loksh < file runs the commands of a file, one per line. All commands of such a session run in the
same process. Loaded modules and their global variables stay from one command to the next, and so
does the current directory: after fs.Cd, plain file names are looked up there first and then on
the search path of polpo.

## Linux programs of their own

program.Make makes a static Linux program of modules: one file that runs without loksh and without
the polpo directory.

    loksh program.Make hello.Mod
    ./hello

Each name after the options is a source, which is compiled first (with /s, into obj/<arch>/ of the
current directory, which Make creates when it is missing), or the name of a module compiled
before. The last one is the program. Its body runs when the program starts, after the bodies of
the modules it imports, and the program ends after it. With /main Module.Command the program calls
the command instead, and the command gets the program's arguments as its parameters, the way
loksh Module.Command args gives them. So the console commands become programs:

    loksh program.Make /main fs.Ls /out ls
    ./ls obj/x86

/out names the file; without it the program has the name of its module. /arch makes the program
for another port with that port's compiler and linker; the cross compilers run on x86:

    loksh program.Make /arch riscv /out hello.rv hello.Mod
    qemu-riscv32 ./hello.rv

The program holds the modules it imports, directly or through others, and no more. A hello on Out
is about 135 KB, fs.Ls as a program about 250 KB on x86. Modules that are not linked in can still
be loaded if the program imports Modules (Oberon0 does, and so do Texts and most console
commands); they come from obj/<arch>/ of the polpo directory, found as loksh finds it. A trap is
shown on the standard error with the procedures on the stack, as in loksh, and the program then
ends with exit status 2. Kernel.Shutdown(1) ends it at once with status 0. loksh writes its trace
into Kernel.Log of the current directory; a program writes none.

Make writes a start module, ProgMain, compiles it and links the program with it, and deletes it
again. ProgMain imports progstart, whose body installs the trap handler before the other modules
start, the program's module and Kernel, and its body ends with Kernel.Shutdown(1). The linkers
(linker for x86, alinker for ARM, rlinker for the ROP2 ports) load the imports of the modules
they are given themselves, imports first, from obj/<arch>/ of the current directory and then from
polpo's.

## When a command is stopped

A command can stop early in two ways. Someone stops it: Ctrl+C in the terminal where loksh runs,
or in the desktop Ctrl+Pause (Break) or Ctrl+Alt+C. Or it traps: a NIL pointer, an index out of
range, a failed ASSERT, HALT(n), a division by zero, a stack that overflows.

(Note: the desktop notices Ctrl+Pause and Ctrl+Alt+C when the command reads the keyboard or the
clock, through Input.Available, Input.Read or Oberon.Time. A loop that does neither can only be
stopped by Ctrl+C in the terminal, which interrupts it at once. Ctrl+Alt+P pauses a command
instead of stopping it; desktop.md describes that.)

Then the kernel abandons the command and goes back to the shell's prompt (or to the desktop,
which shows a Trap viewer with the procedures and their variables). In the console the trap is
shown on the standard error: what it was, the procedures that were running, the last one first,
each with its pc in the code of its module, and the command that finds the statement:

    TRAP 7: index out of range
      Test.Index  pc 32
      Test.Run  pc 90
      Oberon0.Call  pc 2062
      shell.Run  pc 6714
    compiler.Compile /f 32 <the source of Test> shows the statement (compile it with the options of its object)

and the shell prints

    loksh: the command stopped (Ctrl+C or a trap; Kernel.Log has the registers)

A stack that overflows (recursion without end, or very large local variables) is reported by the kernel
itself, on the standard error in the console and in the desktop: there is no stack left for the
usual handler, so the kernel runs on a stack of its own for the signal and writes

    TRAP -14: stack overflow
      Test.Recurse  pc 152
      Test.Recurse  pc 206
      Test.Recurse  pc 206
      ...

and the command stops as after any trap. The number is that of the memory fault on the port. On x86
and ARM the report lists up to 16 procedures; on the other ports it names only the procedure in
which the stack ran out.

Compiling with /f and a pc writes no object; the compiler names the line and column of the
statement whose code holds the pc:

    loksh compiler.Compile /f 32 Test.Mod
    Test.Mod:9:11: pc 32

The pc of a procedure that called another is that of its call (one byte before the return
address), so /f finds the call statement for it too. The source and the options (/2, /x) must be
those the object was compiled from, since the search compiles the module again. compiler.Compile
is the native compiler of each port; the cross compilers (acompiler, a7compiler, rvcompiler,
mcompiler, mbcompiler, pcompiler) take /f the same way. Kernel.Log keeps the registers and the
other details the kernel writes.

Oberon has no exceptions and no unwinding. The stopped command does not go on, and its remaining
statements, including any closing it meant to do, never run. Its modules stay loaded, and its
global variables keep their values; memory is collected later as usual. But files it had open and
sockets it was using stay open. Run as loksh Module.Command or loksh < file, loksh exits with
status 2 after a trap, so that scripts can tell a command failed.

### Closing what a stopped command left open

A command that holds something the system does not free by itself registers a procedure with
Oberon0.OnStop: typically a listening socket, a connection, or a temporary file to delete. When
the command is stopped, the shell calls the registered procedures, and so does the desktop when it
comes back from a trap. Keep what is to be closed in global variables, because the stopped
command's local variables are gone by then.

    MODULE server;
    IMPORT Sockets, Oberon := Oberon0, Out;

    VAR listener: Sockets.Socket;  (* global: still there when the command is stopped *)

    PROCEDURE Close;  (* closes what Serve holds; nothing when there is nothing *)
    BEGIN
      IF listener # NIL THEN Sockets.Close(listener); listener := NIL END
    END Close;

    PROCEDURE Serve*;
    BEGIN
      Close;                  (* a leftover of an earlier run, if Close was not called *)
      Oberon.OnStop(Close);   (* called if Serve is stopped *)
      listener := Sockets.Listen(Sockets.Inet6, 8080, 8);
      ...                     (* serve; Ctrl+C may stop it anywhere *)
      Close                   (* the normal end *)
    END Serve;

    END server.

OnStop(p) registers p only once, however often it is called, so calling it at the start of every
run is fine. p stays registered after the command ends normally and runs after any later stop;
it must therefore do nothing when there is nothing to close (check for NIL, and set to NIL after
closing). It has no parameters and runs after the stack of the stopped command is gone, so it may
use only global variables. If p itself traps, it is not called again, and at most 16 procedures
can be registered at once. net.Echo works this way: Ctrl+C closes its listening socket and its
connection at once, so the port is free again.

## Tasks in the desktop

The desktop does one thing at a time. A command clicked in a viewer runs until it returns, and in
the meantime the desktop handles no mouse and no keys. Work that is to go on while we work, such as
playing sound, a clock, or a connection that waits for data, is done by a task: a procedure the
desktop calls again and again whenever it has nothing else to do. Here is a small one that writes a
line into System.Log every second:

    MODULE Ticker;
    IMPORT Oberon, Input, Texts;

    VAR task: Oberon.Task; W: Texts.Writer; n: LONGINT;

    PROCEDURE Tick(me: Oberon.Task);
    BEGIN
      INC(n); Texts.WriteString(W, "tick "); Texts.WriteInt(W, n, 0); Texts.WriteLn(W);
      Texts.Append(Oberon.Log, W.buf);
      me.time := Oberon.Time() + Input.TimeUnit    (* the next call in a second *)
    END Tick;

    PROCEDURE Start*;
    BEGIN
      IF task = NIL THEN
        NEW(task); task.handle := Tick; task.safe := FALSE; task.time := Oberon.Time();
        Oberon.Install(task)
      END
    END Start;

    PROCEDURE Stop*;
    BEGIN
      IF task # NIL THEN Oberon.Remove(task); task := NIL END
    END Stop;

    BEGIN Texts.OpenWriter(W)
    END Ticker.

We compile it, start the desktop, and click Ticker.Start in any viewer:

    bin/x86/loksh compiler.Compile /s Ticker.Mod
    bin/x86/loksh System.Init

System.Log gets tick 1, tick 2 and so on, one a second, while we go on typing and scrolling;
Ticker.Stop ends it. Start installs the task with Oberon.Install. The desktop's loop calls the
task's handler when no input is waiting and the time in the field time has come; time counts
Input.TimeUnit ticks a second, as Oberon.Time does. So Tick, after its work, sets the time of its
next call. (Note: a handler that leaves the time in the past is called again in every round of
the loop and keeps the processor busy.) A handler must not wait: it does a little and returns,
since we notice delays of more than about 100 ms. A task whose handler traps is removed, unless its
field safe is TRUE. The garbage collector is a task too.

While a command runs, no task runs, because the loop is not running. If we click a compilation
while the ticker is on, no tick comes until the compilation is done. A task that feeds a device
stops for that time as well. Player.Play (package sound-desktop) is built this way: it opens the
sound device, installs a task and returns at once. The task decodes 16 KB of the file at a time
and gives the device as much as it takes without waiting (the device is opened with O_NONBLOCK);
the device holds up to 250 ms of sound and plays it by itself. A command that runs longer, such as
a compilation or portia.Install, leaves the device without data: the sound stops, and goes on from
the same place when the command returns. A command that runs long can let the tasks run now and
then by calling Oberon.CallTask, which calls the next task in turn if its time has come.

The console has no such loop: loksh runs one command after the other, and a console command does
its work before it returns. sound.Play returns when the file has played.

## Doing several things at once

A command often has to look after several things at the same time: a server talks with many
clients, a picture moves while the user types, one part of a program makes values while another
part uses them. polpo has three tools for this.

- Coroutines (module Coroutines): procedures that can stop in the middle and go on later. They let
  one loksh process switch between several activities.
- Channels (module Channels): coroutines that run on their own and pass values to each other, in the
  style of the goroutines and channels of Go. Most programs need only this module.
- Processes (module Pipes): several loksh processes that pass values over pipes, for work that
  should run on several processor cores at the same time.

All three work in the console and in the desktop, on every port.

## Coroutines

An ordinary procedure runs from its beginning to its end, and when it returns, its local variables
are gone. A coroutine is a procedure that can stop in the middle, let another one run, and later go
on from where it stopped, with its local variables as they were. For this each coroutine has a
stack of its own. The command itself runs as a coroutine too; it is called main.

Coroutines (base package coroutines) has the interface of Native Oberon: Init(c, P, size) gives the
coroutine c the procedure P and a stack of size bytes (64 KB at least), Start(c) runs it for the
first time, and Transfer(c) stops the running coroutine and lets c go on. Here a coroutine computes
squares and hands each one to main:

    MODULE Squares;
    IMPORT Coroutines, Out;

    VAR gen: Coroutines.Coroutine; value: LONGINT;

    PROCEDURE Count(me: Coroutines.Coroutine);
      VAR i: LONGINT;
    BEGIN
      FOR i := 1 TO 5 DO value := i * i; Coroutines.Transfer(Coroutines.main) END
    END Count;

    PROCEDURE Run*;
      VAR i: LONGINT;
    BEGIN
      NEW(gen); Coroutines.Init(gen, Count, 0); Coroutines.Start(gen);
      FOR i := 1 TO 5 DO Out.Int(value, 4); Coroutines.Transfer(gen) END;
      Out.Ln
    END Run;

    END Squares.

Squares.Run writes 1 4 9 16 25. Step by step: Start runs Count, which sets value to 1 and transfers
to main. Main goes on after Start, writes 1 and transfers to gen. Count goes on after its Transfer,
its variable i as it left it: the loop takes the next i, sets value to 4 and transfers to main, and so
on. When Count returns, the coroutine has ended and main goes on; an ended coroutine cannot be
transferred to again.

Only one coroutine runs at a time, and control changes only at Transfer and Start. So coroutines
share module variables without locks: between two changes nothing else runs. The garbage collector
scans the stack of every coroutine, so a pointer that only a waiting coroutine holds in a local
variable keeps its object. A trap in a coroutine ends it; in the shell and in the desktop main goes
on as after any trap.

The stacks lie outside the heap, and a stack is given back when its coroutine ends. Local
variables can be as large as the stack: a procedure with 3 MB of them runs in a coroutine made with
Init(c, P, 4000000), and only the pages a stack uses take memory. Below each stack are 64 KB that
cannot be touched, and a procedure whose frame is larger than a page writes to each of its pages
from the top down when it starts: a coroutine that needs more stack than it got stops with a stack
overflow, the trap ends it, and main goes on.

With Transfer alone each coroutine has to know which one runs next. Channels takes this over.

## Channels

### Coroutines that pass values

Channels (base package channels) starts coroutines and passes values between them. Spawn(c, P,
size) makes c a coroutine that runs P(c); c first runs when the running coroutine waits. A channel is a queue between coroutines: SendInt(ch, x) puts the number x into it,
and ReceiveInt(ch, x) takes the next number out. When nothing is there, ReceiveInt waits, and while
it waits the other coroutines run. Squares with a channel:

    MODULE Squares2;
    IMPORT Coroutines, Channels, Out;

    TYPE Counter = POINTER TO RECORD (Coroutines.CorDesc) out: Channels.Channel END;

    PROCEDURE Count(me: Coroutines.Coroutine);
      VAR i: LONGINT;
    BEGIN
      FOR i := 1 TO 5 DO Channels.SendInt(me(Counter).out, i * i) END;
      Channels.Close(me(Counter).out)
    END Count;

    PROCEDURE Run*;
      VAR c: Counter; x: LONGINT;
    BEGIN
      NEW(c); c.out := Channels.New(0); Channels.Spawn(c, Count, 0);
      WHILE Channels.ReceiveInt(c.out, x) DO Out.Int(x, 4) END;
      Out.Ln
    END Run;

    END Squares2.

In order: main spawns Count and calls ReceiveInt. The channel is empty, so main waits and Count
runs. Count sends 1; a channel made with New(0) holds nothing, so the value goes straight to the
waiting main, and Count waits at its next send until main receives again. The two take turns until
Count closes the channel: ReceiveInt then returns FALSE, and the loop of main ends.

A spawned coroutine gets what it needs through its record: Counter extends Coroutines.CorDesc with
the channel, and Count finds it with me(Counter).

### Places, Close and messages

New(cap) makes a channel with cap places. A sender waits only while all places are taken, a
receiver only while all are empty; with cap 0 every value is handed over directly, and sender and
receiver meet. Close(ch) says that no more values will come: receivers get the values left in the
channel, then FALSE (with 0 or NIL). Len(ch) and Cap(ch) tell how many values are in a channel and
how many fit.

A channel carries whole numbers (SendInt, ReceiveInt) or messages (Send, Receive): a message is a
pointer to an extension of Channels.MsgDesc, so any record can travel. Here three coroutines form a
pipeline: Words sends words, Upper turns them into capitals, and main writes them:

    MODULE Shout;
    IMPORT Coroutines, Channels, Out;

    TYPE
      Word = POINTER TO WordDesc;
      WordDesc = RECORD (Channels.MsgDesc) s: ARRAY 32 OF CHAR END;
      Stage = POINTER TO StageDesc;
      StageDesc = RECORD (Coroutines.CorDesc) in, out: Channels.Channel END;

    PROCEDURE Send(c: Channels.Channel; s: ARRAY OF CHAR);
      VAR w: Word;
    BEGIN
      NEW(w); COPY(s, w.s); Channels.Send(c, w)
    END Send;

    PROCEDURE Words(me: Coroutines.Coroutine);  (* three words, then the end *)
    BEGIN
      Send(me(Stage).out, "one"); Send(me(Stage).out, "two"); Send(me(Stage).out, "three");
      Channels.Close(me(Stage).out)
    END Words;

    PROCEDURE Upper(me: Coroutines.Coroutine);  (* the words of in, in capitals, to out *)
      VAR st: Stage; m: Channels.Msg; i: INTEGER;
    BEGIN
      st := me(Stage);
      WHILE Channels.Receive(st.in, m) DO
        i := 0; WHILE m(Word).s[i] # 0X DO m(Word).s[i] := CAP(m(Word).s[i]); INC(i) END;
        Channels.Send(st.out, m)
      END;
      Channels.Close(st.out)
    END Upper;

    PROCEDURE Run*;
      VAR a, b: Stage; m: Channels.Msg;
    BEGIN
      NEW(a); a.out := Channels.New(0); Channels.Spawn(a, Words, 0);
      NEW(b); b.in := a.out; b.out := Channels.New(0); Channels.Spawn(b, Upper, 0);
      WHILE Channels.Receive(b.out, m) DO Out.String(m(Word).s); Out.Ln END
    END Run;

    END Shout.

Shout.Run writes ONE, TWO and THREE. Each stage closes its output when its input is closed, so the
end travels down the pipeline.

### Waiting for one of several things

Select waits for whichever of several things comes first. A Channels.Selection collects the cases:
Clear(s) empties it, then AddReceive(s, ch), AddSend(s, ch, m), AddSendInt(s, ch, x), AddRead(s, fd),
AddWrite(s, fd) and AddTimeout(s, ms) add cases, numbered from 0 in that order. Select(s, TRUE) waits
until a case can go on, takes it and returns its number; a receive case leaves what it got in
s.value, s.msg and s.ok. Here main waits at most one second for an answer:

    MODULE Ask;
    IMPORT Coroutines, Channels, Out;

    TYPE Helper = POINTER TO RECORD (Coroutines.CorDesc) answer: Channels.Channel; delay: LONGINT END;

    PROCEDURE Think(me: Coroutines.Coroutine);
    BEGIN
      Channels.Sleep(me(Helper).delay); Channels.SendInt(me(Helper).answer, 42)
    END Think;

    PROCEDURE Try(delay: LONGINT);
      VAR h: Helper; s: Channels.Selection;
    BEGIN
      NEW(h); h.answer := Channels.New(1); h.delay := delay; Channels.Spawn(h, Think, 0);
      Channels.Clear(s); Channels.AddReceive(s, h.answer); Channels.AddTimeout(s, 1000);
      IF Channels.Select(s, TRUE) = 0 THEN Out.String("the answer: "); Out.Int(s.value, 0)
      ELSE Out.String("no answer within a second")
      END;
      Out.Ln
    END Try;

    PROCEDURE Run*;
    BEGIN
      Try(300); Try(3000);
      Channels.Wait  (* the slow helper still has to send *)
    END Run;

    END Ask.

Ask.Run writes "the answer: 42" and then "no answer within a second". Sleep(ms) waits a time, as
Think does. Select(s, FALSE) does not wait: it returns -1 when no case can go on. When several cases
can go on, each gets its turn. A case on the channel NIL never comes; setting a channel variable to
NIL switches its case off, for instance after the channel was closed.

### Sockets, pipes and the terminal

A coroutine must not wait in a system call such as read: the whole process would stop, the other
coroutines with it. WaitRead(fd, ms) and WaitWrite(fd, ms) wait until a file descriptor can be read
or written (at most ms milliseconds; below 0 without a limit), and meanwhile the others run. When no
coroutine can go on, loksh waits in one select call for all the descriptors and times at once. Here
a server sends every client back what it sends, each client on a coroutine of its own:

    MODULE Echo;
    IMPORT Coroutines, Channels, Sockets, Oberon0, In, Out;

    TYPE Client = POINTER TO RECORD (Coroutines.CorDesc) s: Sockets.Socket END;

    VAR listener: Sockets.Socket;

    PROCEDURE Serve(me: Coroutines.Coroutine);  (* one client, until it leaves *)
      VAR s: Sockets.Socket; buf: ARRAY 512 OF CHAR; n: LONGINT;
    BEGIN
      s := me(Client).s;
      LOOP
        IF ~Channels.WaitRead(s.fd, -1) THEN EXIT END;
        n := Sockets.Receive(s, buf, LEN(buf));
        IF (n <= 0) OR (Sockets.Send(s, buf, n) < 0) THEN EXIT END
      END;
      Sockets.Close(s)
    END Serve;

    PROCEDURE Stopped;  (* Ctrl+C: the port is free again *)
    BEGIN
      Sockets.Close(listener)
    END Stopped;

    (** Echo.Run port: every client gets back what it sends, many clients at once *)
    PROCEDURE Run*;
      VAR c: Client; peer: Sockets.Address; port, p: LONGINT;
    BEGIN
      In.Open; In.LongInt(port);
      listener := Sockets.Listen(Sockets.Inet4, port, 8);
      IF listener = NIL THEN Out.String("cannot listen"); Out.Ln; RETURN END;
      Oberon0.OnStop(Stopped);
      LOOP
        IF Channels.WaitRead(listener.fd, -1) THEN
          NEW(c); c.s := Sockets.Accept(listener, peer, p);
          IF c.s # NIL THEN Channels.Spawn(c, Serve, 0) END
        END
      END
    END Run;

    END Echo.

`loksh Echo.Run 9000` serves until Ctrl+C, and several clients (`nc localhost 9000`) can talk with
it at once. Oberon0.OnStop (see "When a command is stopped") closes the listening socket after
Ctrl+C, so that the port is free for the next run.

### Waiting for a condition

Sometimes a coroutine has to wait for a state: the shop has an item, a file has appeared, a process
has ended. A condition describes such a state for Select. It extends Channels.ConditionDesc with what
the state needs, and InitCondition(c, test, fd, write, period) gives it a test: a procedure that tells
whether the condition holds, and that may take what it found, here an item. Its waiters test it
again when the code that changed the state calls Signal(c), when the file descriptor fd can be read
(or written, with write; -1 for none), and every period milliseconds (0 for never). AddCondition(s,
c) adds it to a Selection, and WaitFor(c, ms) waits for it alone:

    MODULE Stock;
    IMPORT Coroutines, Channels, Out;

    TYPE
      Shelf = POINTER TO ShelfDesc;
      ShelfDesc = RECORD (Channels.ConditionDesc) items: LONGINT END;
      Buyer = POINTER TO RECORD (Coroutines.CorDesc) id: LONGINT END;

    VAR shelf: Shelf;

    PROCEDURE Take(c: Channels.Condition): BOOLEAN;  (* the test: takes an item if there is one *)
    BEGIN
      IF c(Shelf).items > 0 THEN DEC(c(Shelf).items); RETURN TRUE END;
      RETURN FALSE
    END Take;

    PROCEDURE Buy(me: Coroutines.Coroutine);
      VAR got: BOOLEAN;
    BEGIN
      got := Channels.WaitFor(shelf, 1000);  (* at most a second *)
      Out.String("buyer "); Out.Int(me(Buyer).id, 0);
      IF got THEN Out.String(" got an item") ELSE Out.String(" went home") END;
      Out.Ln
    END Buy;

    PROCEDURE Run*;
      VAR i: LONGINT; b: Buyer;
    BEGIN
      NEW(shelf); shelf.items := 0; Channels.InitCondition(shelf, Take, -1, FALSE, 0);
      FOR i := 1 TO 3 DO NEW(b); b.id := i; Channels.Spawn(b, Buy, 0) END;
      Channels.Sleep(100);
      shelf.items := 2; Channels.Signal(shelf);  (* two items come *)
      Channels.Wait
    END Run;

    END Stock.

Stock.Run writes "buyer 1 got an item", "buyer 2 got an item" and, a second later, "buyer 3 went
home". Signal tests the condition for each waiting buyer in turn, so the two items go to the first
two. A test must not wait itself: it runs inside Channels, on the stack of whichever coroutine is
running. Where a state can change without anyone calling Signal, the condition gets a period: a file
that appears is then noticed within period milliseconds. A channel would do for this shop as well,
with one value for each item; a condition fits a state that no queue holds.

### The rules

- Coroutines take turns. One runs until it waits in Channels (in Receive, in Send to a full
  channel, in Select, Sleep, WaitRead or Wait) or calls Yield. Between two waits nothing else runs,
  so coroutines share variables without locks; a loop that never waits keeps the others from
  running.
- Wait lets main wait until every spawned coroutine has ended. A command that returns earlier
  leaves its coroutines where they are, and they go on when a later command in the same loksh
  waits in Channels.
- When every coroutine waits for a channel and none for a time or a file descriptor, nothing can
  happen any more: Channels writes "deadlock" and stops the command with a trap. A send on a closed
  channel and a second Close stop it too.
- After a stop (Ctrl+C, or a trap in main or in a spawned coroutine) the spawned coroutines are
  dropped and their stacks given back.
- A spawned coroutine has a stack of 64 KB unless Spawn is given more. A procedure with large local
  variables needs a coroutine with a large stack.

### In the desktop

The desktop runs in main. An Oberon task that calls Channels.Step again and again lets spawned
coroutines run in the background: Step runs those that can go on, and those whose time or file
descriptor came, until each waits again, and does not wait itself. CoStars, in the package
project-oberon-demos, makes each of its stars a coroutine this way.

## Processes

The coroutines of one loksh never run at the same time, so they use one processor core. Pipes (base
package pipes) carries channels between loksh processes, which run on as many cores as there are. A
Pipes.Link has two channels: what this process sends to out arrives, in order, at in of the other
process, and closing out closes the other side's in, as does the end of the other process. Whole
numbers (SendInt) cross, and Pipes.Data messages, which hold bytes: Pipes.String("text") makes one
and Pipes.GetString(d, s) reads it back. Other messages cannot cross. Two spawned coroutines of the
link carry the values, so a coroutine that waits for a link lets the others run, and Select works on
the channels of a link as on any others.

Pipes.Start(P, cap) makes a new process, a copy of this one made with fork, which runs P(l) with a
link l to this one and ends when P returns; each channel of the link holds cap values. Pipes.Wait(l)
closes out, waits until the process has ended and returns its exit status: 0 when P returned, 2 after
a trap or Ctrl+C. Pipes.Exited(l) is that end as a condition, for a Select that also waits for the
values of the link or for a time; values the process sent just before its end can come after it, and
in is closed after the last of them. Here four processes add up ranges of numbers at the same time:

    MODULE Sums;
    IMPORT Channels, Pipes, Out;

    PROCEDURE Add(l: Pipes.Link);  (* in the new process *)
      VAR a, b, s: LONGINT;
    BEGIN
      IF Channels.ReceiveInt(l.in, a) & Channels.ReceiveInt(l.in, b) THEN
        s := 0; WHILE a <= b DO INC(s, a); INC(a) END;
        Channels.SendInt(l.out, s)
      END
    END Add;

    PROCEDURE Run*;
      VAR w: ARRAY 4 OF Pipes.Link; i, x, sum: LONGINT;
    BEGIN
      FOR i := 0 TO 3 DO
        w[i] := Pipes.Start(Add, 0);
        Channels.SendInt(w[i].out, i * 10000 + 1); Channels.SendInt(w[i].out, (i + 1) * 10000)
      END;
      sum := 0;
      FOR i := 0 TO 3 DO
        IF Channels.ReceiveInt(w[i].in, x) THEN INC(sum, x) END;
        IF Pipes.Wait(w[i]) # 0 THEN Out.String("a process failed"); Out.Ln END
      END;
      Out.Int(sum, 0); Out.Ln
    END Run;

    END Sums.

The new process has the modules of this one, with the same values in their variables, but none of
the coroutines spawned here and no link other than its own. Only main can call Start.

Pipes.Std(cap) is the link over the standard input and output, for loksh commands joined in a shell.
A command that sends ends with Pipes.Close(l), which closes out and waits until everything has been
written:

    MODULE Relay;
    IMPORT Channels, Pipes, In, Out;

    (** Relay.Send n: the numbers 1 to n to the standard output *)
    PROCEDURE Send*;
      VAR l: Pipes.Link; i, n: LONGINT;
    BEGIN
      In.Open; In.LongInt(n); l := Pipes.Std(0);
      FOR i := 1 TO n DO Channels.SendInt(l.out, i) END;
      Pipes.Close(l)
    END Send;

    (** Relay.Sum: the sum of the numbers that come from the standard input *)
    PROCEDURE Sum*;
      VAR l: Pipes.Link; x, sum: LONGINT;
    BEGIN
      l := Pipes.Std(0); sum := 0;
      WHILE Channels.ReceiveInt(l.in, x) DO INC(sum, x) END;
      Out.Int(sum, 0); Out.Ln
    END Sum;

    END Relay.

`loksh Relay.Send 1000 | loksh Relay.Sum` writes 500500. Out writes to the standard error once
Pipes.Std was called, so that its text does not mix with the values on the standard output.

## Windows of their own

A desktop program can put any frame into an X11 window of its own: Windows.Open(F, title, W, H)
opens a window of W x H with the title and makes F fill it; it returns the window, a viewer, or
NIL (no X11, more than 16 windows, larger than the screen). Windows.Close(V) closes it, and so does
the close button of the window manager, when the desktop is idle. The frame works there as in a
viewer of the desktop: it gets the mouse, the keyboard and the broadcasts. The window shows an
area below the screen (y < 0), so the frame's coordinates are negative there; frames that draw
only inside their own rectangle need not know. Underneath, Display.OpenWindow makes the X11 window
and Viewers.OpenFree a viewer outside the tracks. Windows.Run(V) after Open makes a command a program of
its own when it runs without the desktop (from a shell): the desktop's loop runs for the windows
alone, its screen is not shown (System.Init shows it with Display.ShowMain), and loksh ends when
the last window closes; in the desktop Run returns at once. Windows.OpenText shows the use with a
text frame; DocWindows (in the package gadgets) does it for gadget documents.

## Files

Files.Old(name) opens a file. A plain name (without a slash) is looked up in the current directory
first and then on the search path of polpo: its directory, share/, tools/ and fonts/. (Note: so in
tests use names that cannot be in polpo's directory, or full paths; otherwise a test may find a
file of polpo by accident.) Files.New(name) makes a file in memory, and Files.Register(f) writes
it under its name; Files.Close(f) writes the changes of a file opened with Old. The module fs
(fs.Cd, fs.Ls, fs.Cp and so on) works on directories and files with their names as Linux takes
them, while Files accepts letters, digits, ., /, _ and -, and a name must not begin with a digit.

Files.Old maps the file into memory, shared and writable, and the mapping stays until the garbage
collector frees the File; Files.ReleaseRead closes the descriptor and keeps the mapping. While a
file is mapped that way, Linux does not run it: execve fails with "text file busy" (ETXTBSY). A
command that makes a program and starts it, or looks into it first, reads it with Linux0 instead
(Openat0 with ORDonly, Read0, Close0), as program.Make and ProgramTest do.

## Code that compiles on all ports

polpo has nine compilers, and they do not all accept the same language. The ARM compiler is an
Oberon-1 compiler with some Oberon-2 added, the x86 one knows most of Oberon-2, the ROP2 compilers
(ARMv7, AArch64, x86-64, RISC-V 32 and 64, MIPS, PowerPC, 68020) something in between. All of them take type-bound procedures
(the x86 compiler with the option /2), super calls (r.Proc^()), WITH with several guards and an ELSE,
and read-only exports (-), which other modules can read but not change. A module that keeps to the
following compiles with all of them:

    declarations (CONST, TYPE, VAR) come before the procedures, in modules and in procedures;

    a procedure is declared before its first call, or declared in advance with PROCEDURE ^P(...);
    only the x86 compiler takes a call of a procedure declared further down;

    a function returns a basic type or a pointer, never a record or an array;

    the read-only mark (-) only on variables and record fields: the ARM compiler refuses it on
    constants, types and procedures;

    SET has 32 elements;

    EXIT only inside LOOP, and HALT(100) (the ports accept different ranges of trap numbers);

    identifiers (module names too) shorter than 32 characters, string constants shorter than 256
    characters, and less than 16 KB of them in a module; at most 2047 exported variables,
    procedures and records in a module;

    an array is assigned to an array of the same type, or of the same element type and length (as in
    Oberon-07), never from an open array; COPY is for strings only, it stops at the first 0X;

    DIV and MOD only with a divisor > 0, as in Oberon-07: a constant divisor <= 0 does not
    compile (err 237), a variable one stops the program (trap 10). For a negative dividend
    they round down: -7 DIV 2 = -4, -7 MOD 2 = 1, the remainder is never negative.

Real literals are converted exactly and rounded to the nearest REAL or LONGREAL, the ends of the
range and the denormal numbers included; a literal that is not 0 but rounds to 0 is an error.

HUGEINT is a 64-bit integer on every port. The compilers keep it in two words and compile its
operations into calls of the module HugeInt (src/common/HugeInt.Mod), which a module using HUGEINT
imports without naming it; arithmetic on LONGINT stays faster. A literal that does not fit a LONGINT
is a HUGEINT: decimal above 2147483647, or hexadecimal with 9 to 16 digits (0FFFFFFFFH is still the
LONGINT -1, and 0FFFFFFFFFFFFFFFFH is -1). LONG of a LONGINT gives a HUGEINT and SHORT of a HUGEINT
its low 32 bits; the smaller integer types and constants mix with HUGEINT in expressions,
assignments and parameters, and HUGEINT mixes with REAL and LONGREAL. ABS, ODD, ASH, INC, DEC, MIN,
MAX and SIZE take it, and functions may return it. It cannot index an array, select a CASE, count a
FOR loop or be an element of a SET, and SYSTEM.VAL takes it only as a variable.

(Note: ORD(ch) is an INTEGER, 16 bits, on x86, so ORD(ch) * 256 can overflow there without a trap;
write LONG(ORD(ch)) * 256. FOR loops are fine on all five compilers.)

Test on the other ports with qemu: compile with the port's compiler, then run, for example,
qemu-arm bin/arm/loksh Module.Command, qemu-riscv32 bin/riscv/loksh ... or
qemu-mipsel bin/mips/loksh ....

Modules written for voc, the Oberon compiler that translates to C, reach the operating system
through voc's modules Platform, Args and Heap. polpo has them, with the same names and parameters,
for the procedures such modules use: Platform.Time, Delay, GetClock, GetTimeOfDay, GetEnv, getEnv,
SetInterruptHandler, Exit, Read and the terminal states that crt uses, Args.argc, Get, GetInt, Pos,
GetEnv and getEnv, and Heap.InstallTermHandler. The header of
src/cli/Platform.Mod lists where they differ from voc: polpo's clock is UTC, and a program whose
interrupt handler returns ends as after a trap. In voc, HALT(n) ends the program with the exit
status n; on polpo HALT is a trap, so such code calls Platform.Exit(n). Your own modules use
Kernel, Linux0 and Files instead.

## Full screen console programs

crt, taken from voc, is the module for programs that use the whole terminal: games, menus, editors.
GotoXY(x, y) puts the cursor at column x and line y, counted from 1; ClrScr clears the screen, ClrEol
the rest of the line. TextColor and TextBackground choose among the 16 colours from crt.Black to
crt.White (crt.Blink added makes the text blink), HighVideo, LowVideo and NormVideo the brightness.
ScreenWidth() and ScreenHeight() give the size of the terminal, 80 and 24 if there is none, and
Delay(ms) waits.

The keyboard is read after crt.Open(). KeyPressed() tells whether a key has come, without waiting;
ReadKey() waits for the next key and returns its character code, or one of crt.KeyUp, KeyDown,
KeyLeft, KeyRight, KeyHome, KeyEnd, KeyPgUp, KeyPgDn, KeyIns, KeyDel and KeyF1 to KeyF12. Open puts
the terminal into raw mode: no echo, no line editing, and Ctrl+C arrives as the key 3 and does not
stop the command. crt.Close gives the terminal its settings back, and it is called by itself
when the program ends or the command is stopped by a trap. Open returns FALSE when the standard input
is no terminal (a pipe or a file), and in the desktop, which has no terminal.

```
MODULE Keys;  (* loksh Keys.Run: the codes of the keys pressed, until Escape or Ctrl+C *)
IMPORT crt, Out;

PROCEDURE Run*;
VAR key: INTEGER;
BEGIN
  IF crt.Open() THEN
    crt.ClrScr;
    Out.String("Press keys; Escape or Ctrl+C exits."); Out.Ln;
    LOOP
      IF crt.KeyPressed() THEN
        key := crt.ReadKey();
        IF (key = crt.KeyEsc) OR (key = 3) THEN EXIT END;
        crt.GotoXY(1, 3); crt.ClrEol; Out.Int(key, 0)
      END;
      crt.Delay(10)
    END;
    crt.Close
  END
END Run;

END Keys.
```

The example looks for a key every 10 ms, as a game does between the steps of its picture; a program
that only waits for keys calls ReadKey alone. VT100 writes the escape sequences that crt uses, and
has more: the cursor moved by lines and columns, lines inserted and deleted, scrolling. crt is the
same file as in voc, and VT100 differs from voc's only in its IMPORT line, so programs written for
voc with them compile unchanged.

## Packages

To make a module installable with portia, it needs a recipe in the package tree arden
(github.com/polpo-system/arden). portia reads the copy in arden/ that portia.Sync downloads. To
change the tree, work in a git clone of it (for example ../arden), and try your change before you
push it with PORTIA_TREE=../arden. The modules of polpo itself are described by tools/base.toml of
the tree and generated with loksh genarden.Run ../arden, which also writes the lists of the base
system, portia.base.<arch>, into polpo. Other packages live in their own repositories in the
polpo-system organisation, with their sources pinned by commit and checked by sums. The readme
tells more under "portia, the package manager".
