import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    // For screen recording: launch with DEMO_FULLSCREEN=1 to cover the whole
    // display as a borderless top-level window. Unlike native fullscreen this
    // creates no Space, so it's reliable across back-to-back launches and the
    // capture region is always the full screen with no desktop/menu-bar leak.
    if ProcessInfo.processInfo.environment["DEMO_FULLSCREEN"] == "1" {
      DispatchQueue.main.async {
        if let screen = NSScreen.main {
          self.styleMask = [.borderless]
          self.setFrame(screen.frame, display: true)
          self.level = .screenSaver
          self.makeKeyAndOrderFront(nil)
        }
      }
    }

    super.awakeFromNib()
  }
}
