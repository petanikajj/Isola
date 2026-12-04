import AppKit

let app = NSApplication.shared
// Unit tests run inside this app: no delegate there, or every service would start on the user's real settings and files.
let delegate = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil ? AppDelegate() : nil
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
