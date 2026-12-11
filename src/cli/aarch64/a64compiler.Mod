MODULE a64compiler;  (** command-line AArch64 compiler (32-bit addresses), see rcompiler *)
  IMPORT rcompiler;

  PROCEDURE Compile*;
  BEGIN
    rcompiler.SetTarget("AARCH64", "QOPV", "aarch64", rcompiler.aarch64tag); rcompiler.CompileTarget
  END Compile;

  PROCEDURE Help*;
  BEGIN rcompiler.Help
  END Help;

END a64compiler.
