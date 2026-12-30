import AppKit

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments
let option = args.count > 1 ? args[1] : ""
if args.count < 3 && ["--turnaround", "--actions", "--icon", "--overview", "--looks", "--live", "--trace"].contains(option) {
    fputs("Missing output path or live scenario.\n", stderr)
    exit(2)
}
switch option {
case "--turnaround": try Lab.turnaround(args[2])
case "--actions": try Lab.actions(args[2], only: args.count > 3 ? args[3] : nil)
case "--icon": try Lab.icon(args[2])
case "--bench": try Lab.bench()
case "--overview": try Lab.overview(args[2])
case "--looks": try Lab.looks(args[2])
case "--idle": Lab.idle()
case "--trace": try Lab.trace().write(toFile: args[2], atomically: true, encoding: .utf8)
case "--smooth": Lab.smoothness()
case "--live":
    let app = NSApplication.shared, delegate = App()
    app.setActivationPolicy(.accessory); delegate.probe = Probe(Array(args.dropFirst(2)))
    app.delegate = delegate; app.run()
default:
    // one cat at a time
    if let id = Bundle.main.bundleIdentifier, NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 { exit(0) }
    let app = NSApplication.shared, delegate = App()
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    app.run()
}
