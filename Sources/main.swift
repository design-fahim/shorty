import AppKit
import Carbon
import Foundation
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?

    private var statusItem: NSStatusItem!
    private var overlay: OverlayController?
    private var settingsWindow: NSWindow?
    private var resultPanel: NSPanel?
    private var progressPanel: NSPanel?
    private var pendingUploadPNG: Data?
    private var hotKeyRef: EventHotKeyRef?

    // Settings controls
    private var clientIDField: NSTextField!
    private var clientSecretField: NSTextField!
    private var accountLabel: NSTextField!
    private var connectButton: NSButton!

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        buildStatusItem()
        registerHotKey()
        if !UserDefaults.standard.bool(forKey: "hasLaunchedBefore") {
            UserDefaults.standard.set(true, forKey: "hasLaunchedBefore")
            showSettings()
        }
    }

    // MARK: Menu bar

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "camera.viewfinder",
                                   accessibilityDescription: "Shorty")
        }
        let menu = NSMenu()
        let capture = NSMenuItem(title: "Screenshot নাও  (⌘⇧9)",
                                 action: #selector(captureClicked), keyEquivalent: "")
        capture.target = self
        menu.addItem(capture)
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Settings — Google Drive connect",
                                  action: #selector(settingsClicked), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Shorty বন্ধ করো",
                              action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        statusItem.menu = menu
    }

    @objc private func captureClicked() { startCapture() }
    @objc private func settingsClicked() { showSettings() }

    // MARK: Global hotkey ⌘⇧9

    private func registerHotKey() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { AppDelegate.shared?.startCapture() }
            return noErr
        }, 1, &eventType, nil, nil)
        let hotKeyID = EventHotKeyID(signature: OSType(0x53485459), id: 1) // 'SHTY'
        RegisterEventHotKey(UInt32(kVK_ANSI_9), UInt32(cmdKey | shiftKey),
                            hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    // MARK: Capture flow

    func startCapture() {
        Task { @MainActor in
            do {
                let frozen = try await ScreenCapturer.captureDisplayUnderMouse()
                let controller = OverlayController(frozen: frozen) { [weak self] action in
                    self?.overlay = nil
                    self?.handle(action)
                }
                overlay = controller
                controller.show()
            } catch {
                showAlert(title: "Screenshot নেওয়া যায়নি",
                          message: "\(error.localizedDescription)\n\nSystem Settings → Privacy & Security → Screen Recording-এ Shorty-কে allow করে app আবার চালু করো।")
            }
        }
    }

    private func handle(_ action: ShotAction) {
        switch action {
        case .cancelled:
            break
        case .copy(let image):
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([image])
        case .save(let pngData):
            savePNG(pngData)
        case .print(let image):
            let view = NSImageView(image: image)
            view.frame = CGRect(origin: .zero, size: image.size)
            NSPrintOperation(view: view).run()
        case .upload(let pngData, _):
            upload(pngData)
        }
    }

    private func savePNG(_ pngData: Data) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = ShotRenderer.fileName()
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try pngData.write(to: url) } catch {
                self.showAlert(title: "Save হয়নি", message: error.localizedDescription)
            }
        }
    }

    // MARK: Drive upload → link panel (Copy / Open)

    private func upload(_ pngData: Data) {
        guard GoogleAuth.shared.isConnected, !GoogleAuth.shared.clientID.isEmpty else {
            pendingUploadPNG = pngData
            showSettings()
            showAlert(title: "আগে Google Drive connect করো",
                      message: "Screenshot ready আছে। Account connect হলেই এটা নিজে নিজে Drive-এ upload হয়ে link আসবে।")
            return
        }
        showProgress("Google Drive-এ upload হচ্ছে…")
        Task { @MainActor in
            do {
                let shot = try await DriveClient.shared.upload(
                    pngData: pngData, fileName: ShotRenderer.fileName())
                hideProgress()
                // Lightshot-এর মতো link সাথে সাথে clipboard-এও থাকে।
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(shot.link, forType: .string)
                showResult(link: shot.link)
            } catch {
                hideProgress()
                showAlert(title: "Upload হয়নি", message: error.localizedDescription)
            }
        }
    }

    private func showProgress(_ text: String) {
        hideProgress()
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 300, height: 70),
                            styleMask: [.titled, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = "Shorty"
        panel.level = .floating
        let spinner = NSProgressIndicator(frame: CGRect(x: 20, y: 22, width: 24, height: 24))
        spinner.style = .spinning
        spinner.startAnimation(nil)
        let label = NSTextField(labelWithString: text)
        label.frame = CGRect(x: 56, y: 26, width: 230, height: 20)
        panel.contentView?.addSubview(spinner)
        panel.contentView?.addSubview(label)
        panel.center()
        panel.orderFront(nil)
        progressPanel = panel
    }

    private func hideProgress() {
        progressPanel?.orderOut(nil)
        progressPanel = nil
    }

    private func showResult(link: String) {
        resultPanel?.orderOut(nil)
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 480, height: 150),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "Shorty — Drive link ready"
        panel.level = .floating
        panel.isReleasedWhenClosed = false

        let status = NSTextField(labelWithString:
            "✓ Drive-এ upload হয়েছে · anyone with the link দেখতে পারবে · link copy করা আছে")
        status.frame = CGRect(x: 20, y: 108, width: 440, height: 20)
        status.font = NSFont.systemFont(ofSize: 12, weight: .medium)

        let field = NSTextField(string: link)
        field.frame = CGRect(x: 20, y: 70, width: 440, height: 26)
        field.isEditable = false
        field.isSelectable = true

        let copyButton = NSButton(title: "Copy link", target: self,
                                  action: #selector(copyResultLink(_:)))
        copyButton.frame = CGRect(x: 20, y: 20, width: 110, height: 32)
        copyButton.bezelStyle = .rounded
        copyButton.keyEquivalent = "\r"
        copyButton.identifier = NSUserInterfaceItemIdentifier(link)

        let openButton = NSButton(title: "Open", target: self,
                                  action: #selector(openResultLink(_:)))
        openButton.frame = CGRect(x: 140, y: 20, width: 110, height: 32)
        openButton.bezelStyle = .rounded
        openButton.identifier = NSUserInterfaceItemIdentifier(link)

        let doneButton = NSButton(title: "Done", target: self,
                                  action: #selector(closeResultPanel))
        doneButton.frame = CGRect(x: 350, y: 20, width: 110, height: 32)
        doneButton.bezelStyle = .rounded

        for view in [status, field, copyButton, openButton, doneButton] {
            panel.contentView?.addSubview(view)
        }
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(CGPoint(x: frame.maxX - 500, y: frame.maxY - 170))
        } else {
            panel.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        resultPanel = panel
    }

    @objc private func copyResultLink(_ sender: NSButton) {
        guard let link = sender.identifier?.rawValue else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(link, forType: .string)
        sender.title = "Copied ✓"
    }

    @objc private func openResultLink(_ sender: NSButton) {
        guard let link = sender.identifier?.rawValue, let url = URL(string: link) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func closeResultPanel() {
        resultPanel?.orderOut(nil)
        resultPanel = nil
    }

    // MARK: Settings

    func showSettings() {
        if let settingsWindow {
            refreshSettings()
            NSApp.activate(ignoringOtherApps: true)
            settingsWindow.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 540, height: 490),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Shorty Settings"
        window.isReleasedWhenClosed = false
        let content = window.contentView!

        func label(_ text: String, y: CGFloat, size: CGFloat = 13,
                   weight: NSFont.Weight = .regular) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: text)
            field.frame = CGRect(x: 24, y: y, width: 492, height: 40)
            field.font = NSFont.systemFont(ofSize: size, weight: weight)
            content.addSubview(field)
            return field
        }

        _ = label("Shorty — screenshot, mark, Drive link", y: 448, size: 17, weight: .semibold)
        _ = label("Hotkey: ⌘⇧9  ·  অথবা menu bar-এর camera icon থেকে “Screenshot নাও”।\nCloud মানে তোমার নিজের Google Drive — আলাদা server নেই।",
                  y: 398)

        accountLabel = label("", y: 360, weight: .medium)

        _ = label("Google OAuth Client ID (একবারই লাগবে — README-তে ধাপ দেওয়া আছে):", y: 328)
        clientIDField = NSTextField(frame: CGRect(x: 24, y: 296, width: 492, height: 26))
        clientIDField.placeholderString = "1234567890-xxxx.apps.googleusercontent.com"
        clientIDField.stringValue = GoogleAuth.shared.clientID
        content.addSubview(clientIDField)

        _ = label("Client Secret (Desktop client বানালে Console-এই পাবে):", y: 264)
        clientSecretField = NSTextField(frame: CGRect(x: 24, y: 232, width: 492, height: 26))
        clientSecretField.placeholderString = "GOCSPX-…"
        clientSecretField.stringValue = GoogleAuth.shared.clientSecret
        content.addSubview(clientSecretField)

        connectButton = NSButton(title: "Save করে Google Drive connect করো",
                                 target: self, action: #selector(connectClicked))
        connectButton.frame = CGRect(x: 24, y: 192, width: 300, height: 34)
        connectButton.bezelStyle = .rounded
        connectButton.keyEquivalent = "\r"
        content.addSubview(connectButton)

        let disconnect = NSButton(title: "Disconnect", target: self,
                                  action: #selector(disconnectClicked))
        disconnect.frame = CGRect(x: 336, y: 192, width: 120, height: 34)
        disconnect.bezelStyle = .rounded
        content.addSubview(disconnect)

        let console = NSButton(title: "Google Cloud Console খোলো", target: self,
                               action: #selector(openConsoleClicked))
        console.frame = CGRect(x: 24, y: 146, width: 240, height: 32)
        console.bezelStyle = .rounded
        content.addSubview(console)

        let permission = NSButton(title: "Screen Recording permission", target: self,
                                  action: #selector(openPermissionClicked))
        permission.frame = CGRect(x: 276, y: 146, width: 240, height: 32)
        permission.bezelStyle = .rounded
        content.addSubview(permission)

        _ = label("Permission note: প্রথম screenshot-এ macOS Screen Recording allow চাইবে।\nAllow করার পর Shorty একবার বন্ধ করে আবার চালু করতে হতে পারে।",
                  y: 92, size: 12)
        _ = label("Privacy: Shorty শুধু নিজের তৈরি করা file-ই Drive-এ দেখতে পারে (drive.file scope)।\nUpload করা প্রতিটা screenshot-এর link anyone-with-the-link viewable হয়।",
                  y: 36, size: 12)

        window.center()
        settingsWindow = window
        refreshSettings()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func refreshSettings() {
        guard accountLabel != nil else { return }
        if GoogleAuth.shared.isConnected {
            let email = GoogleAuth.shared.accountEmail ?? "Google account"
            accountLabel.stringValue = "✓ Connect করা আছে: \(email)  ·  Drive folder: Shorty"
            connectButton.title = "আবার connect করো / account বদলাও"
        } else {
            accountLabel.stringValue = "Google Drive এখনো connect করা নেই।"
            connectButton.title = "Save করে Google Drive connect করো"
        }
    }

    @objc private func connectClicked() {
        GoogleAuth.shared.clientID = clientIDField.stringValue
        GoogleAuth.shared.clientSecret = clientSecretField.stringValue
        guard !GoogleAuth.shared.clientID.isEmpty else {
            showAlert(title: "Client ID লাগবে",
                      message: "README-র ধাপ অনুযায়ী Google Cloud Console থেকে Desktop app type-এর OAuth Client ID বানিয়ে এখানে বসাও।")
            return
        }
        connectButton.isEnabled = false
        Task { @MainActor in
            do {
                try await GoogleAuth.shared.signIn()
                connectButton.isEnabled = true
                refreshSettings()
                if let pending = pendingUploadPNG {
                    pendingUploadPNG = nil
                    settingsWindow?.orderOut(nil)
                    upload(pending)
                } else {
                    showAlert(title: "Connect হয়ে গেছে ✓",
                              message: "এখন ⌘⇧9 চেপে screenshot নাও, mark করো, cloud button-এ click করলেই Drive link আসবে।")
                }
            } catch {
                connectButton.isEnabled = true
                showAlert(title: "Connect হয়নি", message: error.localizedDescription)
            }
        }
    }

    @objc private func disconnectClicked() {
        GoogleAuth.shared.signOut()
        refreshSettings()
    }

    @objc private func openConsoleClicked() {
        NSWorkspace.shared.open(URL(string: "https://console.cloud.google.com/apis/credentials")!)
    }

    @objc private func openPermissionClicked() {
        if let url = URL(string:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Helpers

    private func showAlert(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "ঠিক আছে")
        alert.runModal()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
