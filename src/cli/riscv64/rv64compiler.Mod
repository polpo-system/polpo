MODULE rv64compiler;  (** command-line RISC-V 64 compiler (32-bit addresses), see rcompiler *)
  IMPORT rcompiler;

  PROCEDURE Compile*;
  BEGIN
    rcompiler.SetTarget("RISCV64", "VOPV", "riscv64", rcompiler.riscv64tag); rcompiler.CompileTarget
  END Compile;

  PROCEDURE Help*;
  BEGIN rcompiler.Help
  END Help;

END rv64compiler.
