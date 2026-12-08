import AppKit
import CoreServices
import ServiceManagement
import SwiftUI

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

// MARK: - 복사 알림 토스트

enum ToastStyle: String, CaseIterable {
    case none, bottom, menuBar, center

    var title: String {
        switch self {
        case .none: return "표시 안 함"
        case .bottom: return "아래 가운데 (썸네일 + 파일명)"
        case .menuBar: return "메뉴 막대 아이콘 아래 (작게)"
        case .center: return "화면 가운데 (크게)"
        }
    }
}

private let toastFill = Color(white: 0.12).opacity(0.88)

private struct ToastThumb: View {
    let image: NSImage
    let height: CGFloat
    var body: some View {
        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            .frame(width: height * 1.5, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(.white.opacity(0.15)))
    }
}

private struct ToastView: View {
    let style: ToastStyle
    let image: NSImage
    let name: String

    var body: some View {
        content
            .foregroundStyle(.white)
            .padding(24) // 그림자가 잘리지 않도록 여백
            .fixedSize()
    }

    @ViewBuilder private var content: some View {
        switch style {
        case .bottom:
            HStack(spacing: 12) {
                ToastThumb(image: image, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("클립보드에 복사됨").font(.system(size: 13, weight: .semibold))
                    Text(name).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 260, alignment: .leading)
                }
                Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(.green)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(toastFill))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.white.opacity(0.1)))
            .shadow(color: .black.opacity(0.35), radius: 16, y: 6)
        case .menuBar:
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("복사됨").font(.system(size: 12, weight: .medium))
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(toastFill))
            .overlay(Capsule().stroke(.white.opacity(0.1)))
            .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
        case .center:
            VStack(spacing: 10) {
                ToastThumb(image: image, height: 64)
                Text("클립보드에 복사됨").font(.system(size: 13, weight: .semibold))
            }
            .padding(18)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(toastFill))
            .shadow(color: .black.opacity(0.35), radius: 20, y: 8)
        case .none:
            EmptyView()
        }
    }
}

/// 토스트 카드 영역만 클릭·호버를 받는 뷰 (그림자 여백은 클릭이 아래 창으로 통과)
private final class ToastClickView: NSView {
    var onClick: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    private let inset: CGFloat = 24

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return bounds.insetBy(dx: inset, dy: inset).contains(local) ? self : nil
    }

    override func mouseDown(with event: NSEvent) { onClick?() }

    override func resetCursorRects() {
        addCursorRect(bounds.insetBy(dx: inset, dy: inset), cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds.insetBy(dx: inset, dy: inset),
                                       options: [.mouseEnteredAndExited, .activeAlways],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

final class ToastController {
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    /// anchor: 메뉴 막대 아이콘의 화면 좌표 (menuBar 스타일에서 사용)
    /// duration: 표시 시간(초). 마우스를 올려 두면 사라지지 않음
    /// onClick: 토스트를 클릭했을 때 (nil 이면 클릭 무시)
    func show(style: ToastStyle, image: NSImage, name: String, anchor: NSRect?,
              duration: TimeInterval, onClick: (() -> Void)?) {
        guard style != .none else { return }
        hideWork?.cancel()
        panel?.orderOut(nil)

        let host = NSHostingView(rootView: ToastView(style: style, image: image, name: name))
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        let container = ToastClickView(frame: host.frame)
        container.addSubview(host)

        let panel = NSPanel(contentRect: host.frame,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.contentView = container
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = onClick == nil
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.setFrameOrigin(origin(for: style, size: size, anchor: anchor))
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        self.panel = panel

        container.onClick = { [weak self, weak panel] in
            onClick?()
            if let panel { self?.hide(panel, fade: 0.15) }
        }
        container.onHover = { [weak self, weak panel] inside in
            guard let self, let panel, self.panel === panel else { return }
            if inside {
                self.hideWork?.cancel()
                NSAnimationContext.runAnimationGroup { $0.duration = 0.1; panel.animator().alphaValue = 1 }
            } else {
                self.scheduleHide(panel, after: 1.0)
            }
        }

        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
        scheduleHide(panel, after: duration)
    }

    private func scheduleHide(_ panel: NSPanel, after delay: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self, weak panel] in
            guard let panel else { return }
            self?.hide(panel, fade: 0.3)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func hide(_ panel: NSPanel, fade: TimeInterval) {
        if self.panel === panel { hideWork?.cancel() }
        panel.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ $0.duration = fade; panel.animator().alphaValue = 0 },
                                             completionHandler: { [weak self] in
            panel.orderOut(nil)
            if self?.panel === panel { self?.panel = nil }
        })
    }

    private func origin(for style: ToastStyle, size: NSSize, anchor: NSRect?) -> NSPoint {
        if style == .menuBar, let anchor,
           let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) {
            // 아이콘 바로 아래 가운데, 화면 밖으로 나가지 않게
            var x = anchor.midX - size.width / 2
            x = min(max(x, screen.frame.minX), screen.frame.maxX - size.width)
            return NSPoint(x: x, y: anchor.minY - size.height + 16)
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        let vf = screen?.visibleFrame ?? .zero
        switch style {
        case .center:
            return NSPoint(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2)
        default: // bottom (menuBar 인데 아이콘 위치를 모를 때도 여기로)
            return NSPoint(x: vf.midX - size.width / 2, y: vf.minY + 40 - 24)
        }
    }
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
    private let toast = ToastController()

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
    private var toastStyle: ToastStyle {
        get { ToastStyle(rawValue: defaults.string(forKey: "toastStyle") ?? "") ?? .bottom }
        set { defaults.set(newValue.rawValue, forKey: "toastStyle") }
    }
    static let toastDurations: [TimeInterval] = [1, 1.5, 2, 3, 5, 10]
    private var toastDuration: TimeInterval {
        get { (defaults.object(forKey: "toastDuration") as? Double) ?? 1.5 }
        set { defaults.set(newValue, forKey: "toastDuration") }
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

    /// 캡처를 미리보기 앱으로 연다. 원본이 휴지통으로 갔으면 그 파일을, 그것도 없으면 임시 파일을 연다.
    private static func openInPreview(original: URL, trashed: URL?, data: Data) {
        let fm = FileManager.default
        var target = [original, trashed].compactMap { $0 }.first { fm.fileExists(atPath: $0.path) }
        if target == nil {
            let dir = fm.temporaryDirectory.appendingPathComponent("CopyScreenshot", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let tmp = dir.appendingPathComponent(original.lastPathComponent)
            if (try? data.write(to: tmp)) != nil { target = tmp }
        }
        guard let target else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        if let preview = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") {
            NSWorkspace.shared.open([target], withApplicationAt: preview, configuration: config)
        } else {
            NSWorkspace.shared.open(target)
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
        var trashedURL: URL?
        if deleteAfterCopy, pb.data(forType: .png) != nil || pb.data(forType: .tiff) != nil {
            do {
                var result: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &result)
                trashedURL = result as URL?
            } catch {
                NSLog("CopyScreenshot: 파일 삭제 실패 \(url.path): \(error.localizedDescription)")
            }
        }

        toast.show(style: toastStyle, image: image,
                   name: url.deletingPathExtension().lastPathComponent,
                   anchor: statusItemFrame(), duration: toastDuration) {
            Self.openInPreview(original: url, trashed: trashedURL, data: data)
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
        let toastItem = NSMenuItem(title: "복사 알림", action: nil, keyEquivalent: "")
        let toastMenu = NSMenu()
        for style in ToastStyle.allCases {
            let item = NSMenuItem(title: style.title, action: #selector(selectToastStyle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = style.rawValue
            item.state = style == toastStyle ? .on : .off
            toastMenu.addItem(item)
            if style == .none { toastMenu.addItem(.separator()) }
        }
        toastMenu.addItem(.separator())
        let durationHeader = NSMenuItem(title: "표시 시간", action: nil, keyEquivalent: "")
        durationHeader.isEnabled = false
        toastMenu.addItem(durationHeader)
        for d in Self.toastDurations {
            let item = NSMenuItem(title: "\(d.formatted())초", action: #selector(selectToastDuration(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = d
            item.state = d == toastDuration ? .on : .off
            item.isEnabled = toastStyle != .none
            item.indentationLevel = 1
            toastMenu.addItem(item)
        }
        toastMenu.autoenablesItems = false
        toastItem.submenu = toastMenu
        menu.addItem(toastItem)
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

    @objc private func selectToastDuration(_ sender: NSMenuItem) {
        guard let d = sender.representedObject as? TimeInterval else { return }
        toastDuration = d
    }

    @objc private func selectToastStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let style = ToastStyle(rawValue: raw) else { return }
        toastStyle = style
        // 고른 스타일을 바로 미리 보여줌
        if style != .none, let preview = NSApp.applicationIconImage {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self else { return }
                self.toast.show(style: style, image: preview, name: "미리 보기", anchor: self.statusItemFrame(),
                                duration: self.toastDuration, onClick: nil)
            }
        }
    }

    /// 메뉴 막대 아이콘의 화면 좌표
    private func statusItemFrame() -> NSRect? {
        guard let button = statusItem.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }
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
