///|
/// Command line entry point for auditing one local FIX capture.
#cfg(target="js")
fn main {
  let args = command_line_arguments()
  if args.length() != 1 {
    eprintln("usage: moon run cmd/main --target js -- <capture.fix>")
    exit_process(2)
  } else {
    let path = args[0]
    let wire = read_capture(path)
    let audit = @moonfix.audit_capture(wire)
    print_stdout(@moonfix.capture_audit_jsonl(audit))
    if audit.findings.length() > 0 {
      exit_process(1)
    }
  }
}

///|
#cfg(target="js")
extern "js" fn command_line_arguments() -> FixedArray[String] =
  #| () => process.argv.slice(2)

///|
#cfg(target="js")
extern "js" fn read_capture(path : String) -> String =
  #| (path) => {
  #|   const fs = require("node:fs");
  #|   const fd = path === "-" ? 0 : fs.openSync(path, "r");
  #|   try {
  #|     const limit = 64 * 1024 * 1024;
  #|     const buf = Buffer.alloc(65536);
  #|     const chunks = [];
  #|     let total = 0;
  #|     for (;;) {
  #|       const n = fs.readSync(fd, buf, 0, Math.min(buf.length, limit - total + 1), null);
  #|       if (!n) break;
  #|       total += n;
  #|       if (total > limit) throw new Error("capture exceeds 64 MiB limit");
  #|       chunks.push(buf.toString("latin1", 0, n));
  #|     }
  #|     return chunks.join("");
  #|   } finally {
  #|     if (path !== "-") fs.closeSync(fd);
  #|   }
  #| }

///|
#cfg(target="js")
extern "js" fn print_stdout(text : String) -> Unit =
  #| (text) => process.stdout.write(text)

///|
#cfg(target="js")
extern "js" fn eprintln(text : String) -> Unit =
  #| (text) => process.stderr.write(text + "\n")

///|
#cfg(target="js")
extern "js" fn exit_process(code : Int32) -> Unit =
  #| (code) => { process.exitCode = code; }

///|
#cfg(not(target="js"))
fn main {
  ignore(@moonfix.default_parse_limits())
  println("MoonFIX capture file CLI requires the JavaScript target and Node.js")
}
