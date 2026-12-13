import AppKit

_ = ChmDocumentController()   // the first instance becomes NSDocumentController.shared
let delegate = AppDelegate()
let app = NSApplication.shared
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
