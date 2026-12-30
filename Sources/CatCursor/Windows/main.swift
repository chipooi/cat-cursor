import WinHost

let args = CommandLine.arguments, option = args.count > 1 ? args[1] : ""

/// The tools need the graphics card but no desk.
func prepare() -> Bool { host_start() == 0 && host_shaders(ShaderText.hlsl, nil) == 0 }
func finish(_ fine: Bool) -> Never {
    if !fine { host_log("failed: " + String(cString: host_error())) }
    exit(fine ? 0 : 1)
}

host_watch_crashes()
switch (option, args.count) {
case ("--guard", 3): host_guard(UInt32(args[2]) ?? 0)
case ("--trace", 3): finish(host_write(wide(args[2]), Lab.trace()) == 0)
case ("--hlsl", 3): finish(host_write(wide(args[2]), ShaderText.hlsl) == 0)
case ("--shaders", 3): finish(prepare() && host_save_shaders(wide(args[2])) == 0)
case ("--actions", 4): finish(prepare() && Lab.actions(args[2], Look(rawValue: args[3]) ?? .tiantian))
case ("--faces", 3): finish(prepare() && Lab.faces(args[2]))
case ("--bench", 3): finish(prepare() && host_write(wide(args[2]), Lab.bench()) == 0)
default:
    if host_already_running() != 0 { exit(0) }      // one cat at a time
    if !App.shared.start() { App.shared.failure(); exit(1) }
}
