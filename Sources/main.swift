import AppKit
import CoreServices
import ServiceManagement

// MARK: - 스크린샷 저장 위치

enum ScreenshotLocation {
    static let domain = "com.apple.screencapture" as CFString

    /// macOS 26+ 는 `location-screenshot` 를 우선 사용하고, 이전 버전은 `location` 만 사용
    static let readKeys = ["location-screenshot", "location"]
    /// 저장 위치 변경 시 함께 갱신할 키 (`location-last` 는 ⌘⇧5 도구 막대의 "마지막 위치")
    static let writeKeys = ["location", "location-screenshot", "location-last"]

    /// defaults 에 설정된 경로(없으면 nil)
    static func configuredPath() -> String? {
        for key in readKeys {
            if let raw = CFPreferencesCopyAppValue(key as CFString, domain) as? String, !raw.isEmpty {
                return (raw as NSString).expandingTildeInPath
            }
        }
        return nil
    }

    static var desktop: URL {
        FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }

    /// 설정된 경로가 실제로 없는지 (macOS 는 이 경우 데스크탑에 저장)
    static var configuredPathMissing: Bool {
        guard let p = configuredPath() else { return false }
        var isDir: ObjCBool = false
        return !(FileManager.default.fileExists(atPath: p, isDirectory: &isDir) && isDir.boolValue)
    }

    /// 실제로 스크린샷이 저장되는 폴더
    static func current() -> URL {
        if let p = configuredPath(), !configuredPathMissing {
            return URL(fileURLWithPath: p, isDirectory: true).standardizedFileURL
        }
        return desktop.standardizedFileURL
    }

    /// 저장 위치 변경 (nil 이면 기본값=데스크탑으로 초기화)
    static func set(_ url: URL?) {
        for key in writeKeys {
            CFPreferencesSetAppValue(key as CFString, url?.path as CFString?, domain)
        }
        CFPreferencesAppSynchronize(domain)
        // 스크린샷 서비스가 새 설정을 읽도록 재시작
        for name in ["SystemUIServer", "screencaptureui"] {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            task.arguments = [name]
            task.standardError = FileHandle.nullDevice
            task.standardOutput = FileHandle.nullDevice
            try? task.run()
            task.waitUntilExit()
        }
    }
}

// MARK: - 폴더 감시 (FSEvents)

final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let handler: ([String]) -> Void
    let url: URL

    init(url: URL, handler: @escaping ([String]) -> Void) {
        self.url = url
        self.handler = handler
    }

    func start() {
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)

        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let cfPaths = unsafeBitCast(paths, to: NSArray.self)
            var result: [String] = []
            for i in 0..<count {
                let f = Int(flags[i])
                let interesting = kFSEventStreamEventFlagItemCreated
                    | kFSEventStreamEventFlagItemRenamed
                    | kFSEventStreamEventFlagItemModified
                guard f & Int(interesting) != 0,
                      f & Int(kFSEventStreamEventFlagItemIsFile) != 0,
                      let p = cfPaths[i] as? String else { continue }
                result.append(p)
            }
            if !result.isEmpty { watcher.handler(result) }
        }

        let flags = UInt32(kFSEventStreamCreateFlagFileEvents
                           | kFSEventStreamCreateFlagUseCFTypes
                           | kFSEventStreamCreateFlagNoDefer)
        stream = FSEventStreamCreate(kCFAllocatorDefault, callback, &context,
                                     [url.path] as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                     0.2, flags)
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit { stop() }
}

// MARK: - 앱

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "gif", "bmp", "pdf"]
    private let defaults = UserDefaults.standard
    private var statusItem: NSStatusItem!
    private var watcher: FolderWatcher?
    private var handled: [String: Date] = [:]
    /// 감시 시작 시점에 이미 있던 파일 (복사 대상에서 제외)
    private var existingFiles: Set<String> = []

    private var enabled: Bool {
        get { defaults.object(forKey: "enabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "enabled") }
    }
    private var screenshotsOnly: Bool {
        get { defaults.object(forKey: "screenshotsOnly") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "screenshotsOnly") }
    }
    private var playSound: Bool {
        get { defaults.object(forKey: "playSound") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "playSound") }
    }
    /// 클립보드에 복사한 뒤 캡처 파일을 휴지통으로 이동
    private var deleteAfterCopy: Bool {
        get { defaults.object(forKey: "deleteAfterCopy") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "deleteAfterCopy") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateIcon()
        restartWatcher()

        // 시스템 설정에서 저장 위치가 바뀌는 경우 대비
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            self?.restartWatcherIfLocationChanged()
        }
    }

    // MARK: 감시

    private func restartWatcherIfLocationChanged() {
        if watcher?.url != ScreenshotLocation.current() { restartWatcher() }
    }

    private func restartWatcher() {
        watcher?.stop()
        let url = ScreenshotLocation.current()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        existingFiles = Set(names.map { $0.precomposedStringWithCanonicalMapping })
        let w = FolderWatcher(url: url) { [weak self] paths in self?.handle(paths: paths) }
        w.start()
        watcher = w
    }

    private func handle(paths: [String]) {
        guard enabled, let folder = watcher?.url else { return }
        for path in paths {
            let url = URL(fileURLWithPath: path)
            let name = url.lastPathComponent
            debugLog("event \(path) exists=\(FileManager.default.fileExists(atPath: path)) handled=\(handled[path] != nil) parentMatch=\(url.deletingLastPathComponent().standardizedFileURL.path == folder.path) folder=\(folder.path)")
            guard !name.hasPrefix("."),
                  url.deletingLastPathComponent().standardizedFileURL.path == folder.path,
                  imageExtensions.contains(url.pathExtension.lowercased()),
                  handled[path] == nil,
                  FileManager.default.fileExists(atPath: path) else { continue }

            // 감시 시작 전부터 있던 파일, 오래 전에 수정된 파일은 무시
            guard !existingFiles.contains(name.precomposedStringWithCanonicalMapping) else { continue }
            let attrs = try? FileManager.default.attributesOfItem(atPath: path)
            let modified = (attrs?[.modificationDate] as? Date) ?? Date()
            let created = (attrs?[.creationDate] as? Date) ?? Date()
            debugLog("  attrs=\(attrs != nil) modified=\(modified) created=\(created)")
            guard Date().timeIntervalSince(max(modified, created)) < 60 || attrs == nil else { continue }

            handled[path] = Date()
            // 파일 쓰기가 끝나도록 잠깐 대기 후 복사
            copyWhenReady(url: url, attempt: 0)
        }
        let cutoff = Date().addingTimeInterval(-300)
        handled = handled.filter { $0.value > cutoff }
    }

    private func copyWhenReady(url: URL, attempt: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            debugLog("  try copy attempt=\(attempt) \(url.lastPathComponent)")
            if self.screenshotsOnly && !Self.isScreenCapture(url) {
                // 메타데이터가 늦게 붙을 수 있으니 몇 번 재시도
                if attempt < 8 { self.copyWhenReady(url: url, attempt: attempt + 1) }
                return
            }
            guard let data = try? Data(contentsOf: url), !data.isEmpty,
                  let image = NSImage(data: data), image.isValid else {
                if attempt < 8 { self.copyWhenReady(url: url, attempt: attempt + 1) }
                return
            }
            self.copy(image: image, data: data, url: url)
        }
    }

    private static func isScreenCapture(_ url: URL) -> Bool {
        let attr = "com.apple.metadata:kMDItemIsScreenCapture"
        let size = getxattr(url.path, attr, nil, 0, 0, 0)
        if size > 0 { return true }
        // 이름 기반 보조 판별 (스크린샷 / Screenshot / Screen Shot)
        let name = url.lastPathComponent.lowercased()
        return name.hasPrefix("스크린샷") || name.hasPrefix("screenshot") || name.hasPrefix("screen shot")
    }

    private func copy(image: NSImage, data: Data, url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        if url.pathExtension.lowercased() == "png" {
            item.setData(data, forType: .png)
        } else if let tiff = image.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) {
            item.setData(png, forType: .png)
        }
        if let tiff = image.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        pb.writeObjects([item])

        if playSound { NSSound(named: "Pop")?.play() }
        flashIcon()

        // 클립보드에 실제로 담긴 것을 확인한 뒤에만 파일 삭제 (휴지통으로 이동 → 복구 가능)
        if deleteAfterCopy, pb.data(forType: .png) != nil || pb.data(forType: .tiff) != nil {
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            } catch {
                NSLog("CopyScreenshot: 파일 삭제 실패 \(url.path): \(error.localizedDescription)")
            }
        }
    }

    // MARK: 아이콘

    private func updateIcon() {
        let symbol = enabled ? "camera.viewfinder" : "camera.metering.none"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Copy Screenshot")
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.appearsDisabled = !enabled
    }

    private func flashIcon() {
        let image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "복사됨")
        image?.isTemplate = true
        statusItem.button?.image = image
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.updateIcon() }
    }

    // MARK: 메뉴

    func menuNeedsUpdate(_ menu: NSMenu) {
        restartWatcherIfLocationChanged()
        menu.removeAllItems()

        let header = NSMenuItem(title: "스크린샷 자동 클립보드 복사", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let current = watcher?.url ?? ScreenshotLocation.current()
        let folder = NSMenuItem(title: "저장 위치: \(displayPath(current))", action: nil, keyEquivalent: "")
        folder.isEnabled = false
        folder.toolTip = current.path
        menu.addItem(folder)
        if ScreenshotLocation.configuredPathMissing, let p = ScreenshotLocation.configuredPath() {
            let warn = NSMenuItem(title: "⚠︎ 설정된 폴더가 없어 데스크탑에 저장 중", action: #selector(createMissingFolder), keyEquivalent: "")
            warn.target = self
            warn.toolTip = "클릭하면 폴더를 만듭니다: \(p)"
            menu.addItem(warn)
        }
        let change = NSMenuItem(title: "저장 위치 변경…", action: #selector(changeLocation), keyEquivalent: "l")
        change.target = self
        menu.addItem(change)
        let reset = NSMenuItem(title: "기본 위치(데스크탑)로 재설정", action: #selector(resetLocation), keyEquivalent: "")
        reset.target = self
        reset.isEnabled = ScreenshotLocation.configuredPath() != nil
        menu.addItem(reset)
        menu.addItem(.separator())

        menu.addItem(toggle("자동 복사 켜기", enabled, #selector(toggleEnabled)))
        menu.addItem(toggle("스크린샷 파일만 복사", screenshotsOnly, #selector(toggleScreenshotsOnly)))
        menu.addItem(toggle("복사 후 캡처 파일 삭제 (휴지통으로)", deleteAfterCopy, #selector(toggleDeleteAfterCopy)))
        menu.addItem(toggle("복사 시 소리", playSound, #selector(togglePlaySound)))
        menu.addItem(toggle("로그인 시 자동 실행", SMAppService.mainApp.status == .enabled, #selector(toggleLoginItem)))
        menu.addItem(.separator())

        let open = NSMenuItem(title: "스크린샷 폴더 열기", action: #selector(openFolder), keyEquivalent: "o")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())

        let quit = NSMenuItem(title: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    private func toggle(_ title: String, _ on: Bool, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = on ? .on : .off
        return item
    }

    @objc private func toggleEnabled() { enabled.toggle(); updateIcon() }
    @objc private func toggleScreenshotsOnly() { screenshotsOnly.toggle() }
    @objc private func togglePlaySound() { playSound.toggle() }
    @objc private func toggleDeleteAfterCopy() { deleteAfterCopy.toggle() }

    @objc private func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "로그인 항목 설정 실패"
            alert.informativeText = "\(error.localizedDescription)\n앱을 /Applications 또는 ~/Applications 로 옮긴 뒤 다시 시도해 주세요."
            alert.runModal()
        }
    }

    private func displayPath(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var p = url.path
        let icloud = home + "/Library/Mobile Documents/com~apple~CloudDocs"
        if p.hasPrefix(icloud) { p = "iCloud Drive" + p.dropFirst(icloud.count) }
        else if p.hasPrefix(home) { p = "~" + p.dropFirst(home.count) }
        return p
    }

    @objc private func changeLocation() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "스크린샷 저장 위치 선택"
        panel.prompt = "선택"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = watcher?.url
        guard panel.runModal() == .OK, let url = panel.url else { return }
        ScreenshotLocation.set(url)
        restartWatcher()
    }

    @objc private func resetLocation() {
        ScreenshotLocation.set(nil)
        restartWatcher()
    }

    @objc private func createMissingFolder() {
        guard let p = ScreenshotLocation.configuredPath() else { return }
        do {
            try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
            ScreenshotLocation.set(URL(fileURLWithPath: p))
            restartWatcher()
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    @objc private func openFolder() {
        if let url = watcher?.url { NSWorkspace.shared.open(url) }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()


/// `defaults write com.local.copyscreenshot debugLog -bool true` 로 켜면 ~/Library/Logs/CopyScreenshot.log 에 기록
func debugLog(_ message: @autoclosure () -> String) {
    guard UserDefaults.standard.bool(forKey: "debugLog") else { return }
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/CopyScreenshot.log")
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(message())\n"
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
    else { try? line.write(to: url, atomically: true, encoding: .utf8) }
}
