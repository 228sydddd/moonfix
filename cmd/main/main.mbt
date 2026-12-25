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
    // Serialize in the library's order, without constructing one enormous
    // string. Escaping a large capture can exceed Node's string limit.
    let count = audit.records.length()
    print_rows(count + audit.findings.length(), i => {
      let part = if i < count {
        { ..audit, records: [audit.records[i]], findings: [], }
      } else {
        { ..audit, records: [], findings: [audit.findings[i - count]], }
      }
      @moonfix.capture_audit_jsonl(part)
    })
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
extern "js" fn print_rows(count : Int32, row : (Int32) -> String) -> Unit =
  #| (count, row) => {
  #|   let i = 0;
  #|   function pump() {
  #|     while (i < count) {
  #|       let chunk = "";
  #|       while (i < count && chunk.length < 65536) chunk += row(i++);
  #|       if (!process.stdout.write(chunk)) {
  #|         if (i < count) process.stdout.once("drain", pump);
  #|         return;
  #|       }
  #|     }
  #|   }
  #|   pump();
  #| }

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
