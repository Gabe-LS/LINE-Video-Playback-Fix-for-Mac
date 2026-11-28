// Video Player for LINE: a minimal AVFoundation video player.
//   Video Player for LINE <file> [--growing] [--replace <pid>]
// Window fitted to 80% of the screen, no controls. A brief on-screen display
// shows the time when seeking, pausing or moving the mouse over the video,
// and the level when changing volume.
// Click / Space: play-pause.  ← →: 2 s.  ↑ ↓: volume 0-150 %.  Esc: close (the only way).
// --growing: the file is still downloading; it is fed to AVFoundation as it
//            grows (playback waits for data instead of stopping).
// --replace: pid of the previous player, closed once this one is on screen.
import AppKit
import AVFoundation
import UniformTypeIdentifiers
import MediaToolbox

var filePath = ""
var growing = false
var replacePid: pid_t = 0
var debug = false        // --debug: print playback position to stderr every second
do {
    var it = CommandLine.arguments.dropFirst().makeIterator()
    while let a = it.next() {
        switch a {
        case "--growing": growing = true
        case "--debug": debug = true
        case "--replace": replacePid = pid_t(it.next() ?? "") ?? 0
        default: filePath = a
        }
    }
}
let t0 = Date()
func mark(_ what: String) {
    if debug { FileHandle.standardError.write(String(format: "[%4.0f ms] %@\n", Date().timeIntervalSince(t0) * 1000, what).data(using: .utf8)!) }
}
if filePath.isEmpty {
    FileHandle.standardError.write("usage: Video Player for LINE <file> [--growing] [--replace <pid>]\n".data(using: .utf8)!)
    exit(2)
}

/// Serves a file that is still being written to AVFoundation. Requests for
/// bytes that haven't arrived yet are kept and answered as the file grows.
final class GrowingFileLoader: NSObject, AVAssetResourceLoaderDelegate {
    let path: String
    let queue = DispatchQueue(label: "growing-file-loader")
    private var pending: [AVAssetResourceLoadingRequest] = []
    private var handle: FileHandle?
    private var total: Int64 = 0
    private var timer: DispatchSourceTimer?

    init(path: String) {
        self.path = path
        super.init()
        handle = FileHandle(forReadingAtPath: path)
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(40))
        t.setEventHandler { [weak self] in self?.service() }
        t.resume()
        timer = t
    }

    func resourceLoader(_ loader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        pending.append(request)          // called on `queue`
        service()
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        pending.removeAll { $0 === request }
    }

    private func service() {
        if total == 0, let t = mp4ExpectedSize(path) { total = t }
        guard total > 0, let h = handle else { return }   // header not downloaded yet
        let avail = fileSize(path)
        pending.removeAll { req in
            if req.isCancelled || req.isFinished { return true }
            if let info = req.contentInformationRequest {
                info.contentType = UTType.mpeg4Movie.identifier
                info.contentLength = total
                info.isByteRangeAccessSupported = true
            }
            guard let dr = req.dataRequest else { req.finishLoading(); return true }
            let end = dr.requestsAllDataToEndOfResource ? total
                                                        : dr.requestedOffset + Int64(dr.requestedLength)
            var served = 0
            while dr.currentOffset < end, dr.currentOffset < avail, served < 8 << 20 {
                let n = Int(min(min(end, avail) - dr.currentOffset, 1 << 20))
                guard (try? h.seek(toOffset: UInt64(dr.currentOffset))) != nil else { break }
                let d = h.readData(ofLength: n)
                if d.isEmpty { break }
                dr.respond(with: d)
                served += d.count
            }
            if dr.currentOffset >= end { req.finishLoading(); return true }
            return false
        }
    }
}

final class VideoWindow: NSWindow {
    override var canBecomeKey: Bool { true }     // borderless windows can't by default
    override var canBecomeMain: Bool { true }
}

func formatTime(_ s: Double) -> String {
    guard s.isFinite, s >= 0 else { return "--:--" }
    let t = Int(s), h = t / 3600, m = t % 3600 / 60, sec = t % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

/// Thin progress bar used by the on-screen display.
final class BarView: NSView {
    var fraction: Double = 0 { didSet { needsDisplay = true } }
    override func draw(_ dirty: NSRect) {
        let r = bounds.height / 2
        NSColor.white.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r).fill()
        var fill = bounds
        fill.size.width = bounds.width * CGFloat(max(0, min(1, fraction)))
        if fill.width > 0 {
            NSColor.white.withAlphaComponent(0.9).setFill()
            NSBezierPath(roundedRect: fill, xRadius: r, yRadius: r).fill()
        }
    }
}

/// On-screen display: a small translucent box at the bottom centre with a
/// line of text and an optional bar; fades out after a moment.
final class OSD: NSVisualEffectView {
    private let label = NSTextField(labelWithString: "")
    private let bar = BarView()
    private var hideWork: DispatchWorkItem?

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .hudWindow; blendingMode = .withinWindow; state = .active
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        label.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        addSubview(label); addSubview(bar)
        alphaValue = 0
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    var text: String { label.stringValue }                          // for --debug
    override func hitTest(_ p: NSPoint) -> NSView? { nil }      // clicks go to the video

    func show(_ text: String, fraction: Double? = nil) {
        label.stringValue = text
        bar.isHidden = fraction == nil
        if let f = fraction { bar.fraction = f }
        layoutBox()
        hideWork?.cancel()
        alphaValue = 1
        let w = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup { c in c.duration = 0.3; self?.animator().alphaValue = 0 }
        }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: w)
    }

    private func layoutBox() {
        guard let sv = superview else { return }
        label.sizeToFit()
        let width = max(180, label.frame.width + 32).rounded()
        let height: CGFloat = bar.isHidden ? 36 : 50
        frame = NSRect(x: ((sv.bounds.width - width) / 2).rounded(), y: 24, width: width, height: height)
        let lh = label.frame.height
        label.frame = NSRect(x: 0, y: bar.isHidden ? ((height - lh) / 2).rounded() : height - lh - 9,
                             width: width, height: lh)
        bar.frame = NSRect(x: 16, y: 12, width: width - 32, height: 4)
    }
}

final class VideoView: NSView {
    weak var controller: Controller?
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { if e.clickCount == 1 { controller?.togglePause() } }
    override func keyDown(with e: NSEvent) { if controller?.handleKey(e) != true { super.keyDown(with: e) } }

    // Mouse movement over the video shows the time display.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseMoved(with e: NSEvent) { controller?.showCurrentTime() }
}

final class Controller: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let player = early.player
    var window: VideoWindow?
    var playerLayer: AVPlayerLayer?
    var osd: OSD?
    var pendingSeek: Double?        // target of a seek still in progress
    var observations: [NSKeyValueObservation] = []
    var revealed = false
    var userPaused = false

    func applicationDidFinishLaunching(_ n: Notification) {
        mark("app launched")
        Task { @MainActor in
            let size = await early.videoSize.value
            mark("video size known")
            self.setUp(videoSize: size)
        }
    }

    func setUp(videoSize: CGSize) {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        let scale = min(vf.width * 0.8 / videoSize.width, vf.height * 0.8 / videoSize.height)
        let w = (videoSize.width * scale).rounded(), h = (videoSize.height * scale).rounded()
        let frame = NSRect(x: (vf.midX - w / 2).rounded(), y: (vf.midY - h / 2).rounded(), width: w, height: h)

        // A normal (titled) window gets macOS's standard rounded corners and
        // shadow; its title bar is made invisible and inert below.
        let win = VideoWindow(contentRect: frame, styleMask: [.titled, .fullSizeContentView],
                              backing: .buffered, defer: false)
        win.setFrame(frame, display: false)
        win.title = "Video Player for LINE"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            win.standardWindowButton(b)?.isHidden = true
        }
        // The invisible title bar would still catch clicks, drags and
        // double-click-to-zoom at the top of the video: remove it entirely.
        win.standardWindowButton(.closeButton)?.superview?.superview?.isHidden = true
        win.backgroundColor = .black
        win.isReleasedWhenClosed = false
        win.hasShadow = true
        win.delegate = self
        win.isRestorable = false                // never write "Saved Application State"
        win.alphaValue = 0                      // on screen but invisible until the first frame is ready

        let view = VideoView(frame: NSRect(origin: .zero, size: frame.size))
        view.controller = self
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        // The video lives in its own layer-hosting view so the on-screen
        // display can sit above it.
        let pl = AVPlayerLayer(player: player)
        pl.videoGravity = .resizeAspect
        let videoHost = NSView(frame: view.bounds)
        videoHost.autoresizingMask = [.width, .height]
        videoHost.layer = pl
        videoHost.wantsLayer = true
        view.addSubview(videoHost)
        let osd = OSD(frame: .zero)
        view.addSubview(osd)
        win.contentView = view
        win.makeFirstResponder(view)
        window = win; playerLayer = pl; self.osd = osd

        let item = early.item                   // already loading since process start
        win.orderFront(nil)

        observations.append(pl.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] l, _ in
            if l.isReadyForDisplay { DispatchQueue.main.async { self?.reveal() } }
        })
        observations.append(item.observe(\.status, options: [.new]) { it, _ in
            if it.status == .failed {
                FileHandle.standardError.write("Video Player for LINE: cannot play: \(String(describing: it.error))\n".data(using: .utf8)!)
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        })
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.reveal() }   // safety net
    }

    /// Show the window with its first frame already drawn, bring it to the
    /// front, start playback, then close the previous player.
    func reveal() {
        guard !revealed, let win = window else { return }
        revealed = true
        mark("first frame ready -> window shown")
        win.alphaValue = 1
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        player.play()
        if growing {
            Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.keepPlaying() }
        }
        NSCursor.setHiddenUntilMouseMoves(true)
        if replacePid > 0 { closePreviousWhenVisible(win) }
        if debug {
            // Self-test of the on-screen display: simulate a seek, then a volume change.
            let report: (String) -> Void = { [weak self] what in
                guard let o = self?.osd else { return }
                FileHandle.standardError.write("osd[\(what)] text=\"\(o.text)\" alpha=\(o.alphaValue) frame=\(NSStringFromRect(o.frame)) window=\(win.windowNumber)\n".data(using: .utf8)!)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.seek(by: 2); report("after seek") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in self?.changeVolume(by: 0); report("after volume") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { report("2 s later") }
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                guard let p = self?.player else { return }
                let s = String(format: "pos=%.2f rate=%.1f stalled=%@ size=%@ volume=%d%% tap-float32=%@ tap-frames=%d\n",
                               p.currentTime().seconds, p.rate,
                               p.timeControlStatus == .waitingToPlayAtSpecifiedRate ? "yes" : "no",
                               NSStringFromSize(self?.window?.frame.size ?? .zero), volumePercent,
                               volume.isFloat32 ? "yes" : "no", volume.framesProcessed)
                FileHandle.standardError.write(s.data(using: .utf8)!)
            }
        }
    }

    /// Close the previous player only once this window is really on screen
    /// (the window server shows it a few frames after we ask), so there is
    /// never a moment with neither window visible.
    func closePreviousWhenVisible(_ win: NSWindow, deadline: Date = Date().addingTimeInterval(0.5)) {
        let id = CGWindowID(win.windowNumber)
        let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]]
        let onScreen = (info?.first?[kCGWindowIsOnscreen as String] as? Bool) ?? false
        let alpha = (info?.first?[kCGWindowAlpha as String] as? Double) ?? 0
        if (onScreen && alpha >= 1) || Date() > deadline {
            kill(replacePid, SIGTERM)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.005) { [weak self] in
                self?.closePreviousWhenVisible(win, deadline: deadline)
            }
        }
    }

    var atEnd: Bool {
        guard let d = player.currentItem?.duration, d.isNumeric else { return false }
        return player.currentTime().seconds >= d.seconds - 0.05
    }

    var duration: Double {
        guard let d = player.currentItem?.duration, d.isNumeric else { return .nan }
        return d.seconds
    }

    func showTime(_ t: Double) {
        let d = duration
        osd?.show(formatTime(t) + " / " + formatTime(d), fraction: d > 0 ? t / d : 0)
    }

    func showCurrentTime() { showTime(pendingSeek ?? player.currentTime().seconds) }

    func togglePause() {
        if player.rate == 0 {
            if atEnd { player.seek(to: .zero) }    // at the end: play again from the start
            userPaused = false
            player.play()
            showTime(atEnd ? 0 : player.currentTime().seconds)
        } else {
            userPaused = true
            player.pause()
            showTime(player.currentTime().seconds)
        }
    }

    /// While downloading, AVFoundation pauses itself when it runs out of data;
    /// resume as soon as more has arrived (unless you paused it).
    func keepPlaying() {
        guard !userPaused, player.rate == 0, !atEnd, let it = player.currentItem,
              it.status == .readyToPlay, !it.isPlaybackBufferEmpty else { return }
        player.play()
    }

    func seek(by seconds: Double) {
        // Repeated presses build on the previous target, not on the position
        // the player reports while it is still seeking.
        var t = max(0, (pendingSeek ?? player.currentTime().seconds) + seconds)
        if duration.isFinite { t = min(t, duration) }
        pendingSeek = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) {
            [weak self] _ in DispatchQueue.main.async { if self?.pendingSeek == t { self?.pendingSeek = nil } }
        }
        showTime(t)
    }

    /// Volume in % (0-150), remembered for the next video.
    func changeVolume(by step: Int) {
        let v = max(0, min(150, volumePercent + step))
        volumePercent = v
        UserDefaults.standard.set(v, forKey: "volumePercent")
        volume.gain = Float(v) / 100
        osd?.show("Volume \(v)%", fraction: Double(v) / 150)
    }

    func handleKey(_ e: NSEvent) -> Bool {
        switch e.keyCode {
        case 53: NSApp.terminate(nil)               // Esc
        case 49: togglePause()                      // Space
        case 123: seek(by: -2)                      // ←
        case 124: seek(by: 2)                       // →
        case 126: changeVolume(by: 10)              // ↑
        case 125: changeVolume(by: -10)             // ↓
        default: return false
        }
        return true
    }

    func windowWillClose(_ n: Notification) { NSApp.terminate(nil) }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

    // No menu on purpose: without one there is no ⌘Q / ⌘W; Esc is the only way to close.
}

/// Audio gain read by the audio tap on the audio thread. AVPlayer's own volume
/// stops at 100 %, so volume (0-150 %) is applied to the samples directly.
final class Volume {
    var gain: Float = 1
    var isFloat32 = false
    var framesProcessed = 0     // for --debug
}
let volume = Volume()
var volumePercent: Int = {
    let v = UserDefaults.standard.object(forKey: "volumePercent") as? Int ?? 100
    return max(0, min(150, v))
}()
volume.gain = Float(volumePercent) / 100

/// Attach an audio tap that multiplies samples by `volume.gain` (clipped to
/// the valid range, so boosts above 100 % can't overflow).
func installVolumeTap(on item: AVPlayerItem, track: AVAssetTrack) {
    var callbacks = MTAudioProcessingTapCallbacks(
        version: kMTAudioProcessingTapCallbacksVersion_0,
        clientInfo: Unmanaged.passUnretained(volume).toOpaque(),
        init: { _, clientInfo, storageOut in storageOut.pointee = clientInfo },
        finalize: nil,
        prepare: { tap, _, format in
            let v = Unmanaged<Volume>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
            let f = format.pointee
            v.isFloat32 = f.mFormatID == kAudioFormatLinearPCM
                && (f.mFormatFlags & kAudioFormatFlagIsFloat) != 0 && f.mBitsPerChannel == 32
        },
        unprepare: nil,
        process: { tap, frames, _, buffers, framesOut, flagsOut in
            guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut) == noErr else { return }
            let v = Unmanaged<Volume>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
            v.framesProcessed += Int(framesOut.pointee)
            let g = v.gain
            guard g != 1, v.isFloat32 else { return }
            for b in UnsafeMutableAudioBufferListPointer(buffers) {
                guard let data = b.mData else { continue }
                let n = Int(b.mDataByteSize) / MemoryLayout<Float>.size
                let samples = data.bindMemory(to: Float.self, capacity: n)
                for i in 0..<n { samples[i] = max(-1, min(1, samples[i] * g)) }
            }
        })
    var tap: MTAudioProcessingTap?
    guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
                                     kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr,
          let tap else { return }
    let params = AVMutableAudioMixInputParameters(track: track)
    params.audioTapProcessor = tap
    let mix = AVMutableAudioMix()
    mix.inputParameters = [params]
    item.audioMix = mix
}

/// Starts opening and decoding the video at process start, so AVFoundation's
/// preparation overlaps AppKit's own startup instead of following it.
final class EarlyLoad {
    let asset: AVURLAsset
    let item: AVPlayerItem
    let player = AVPlayer()
    var loader: GrowingFileLoader?
    let videoSize: Task<CGSize, Never>
    init() {
        if growing {
            var c = URLComponents(); c.scheme = "lineplayer"; c.path = filePath
            asset = AVURLAsset(url: c.url!)
            let l = GrowingFileLoader(path: filePath)
            asset.resourceLoader.setDelegate(l, queue: l.queue)
            loader = l
        } else {
            asset = AVURLAsset(url: URL(fileURLWithPath: filePath))
        }
        item = AVPlayerItem(asset: asset)
        player.actionAtItemEnd = .pause
        // Still downloading: start as soon as the first frames are there instead
        // of waiting until AVFoundation predicts no stall (Controller resumes
        // playback by itself whenever it runs dry and more data arrives).
        if growing { player.automaticallyWaitsToMinimizeStalling = false }
        player.replaceCurrentItem(with: item)
        let a = asset
        videoSize = Task {
            if let track = try? await a.loadTracks(withMediaType: .video).first,
               let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform) {
                let r = CGRect(origin: .zero, size: natural).applying(transform)
                return CGSize(width: abs(r.width), height: abs(r.height))
            }
            return CGSize(width: 1280, height: 720)
        }
        let it = item
        Task {
            if let track = try? await a.loadTracks(withMediaType: .audio).first {
                await MainActor.run { installVolumeTap(on: it, track: track) }
            }
        }
    }
}
let early = EarlyLoad()

let app = NSApplication.shared
let controller = Controller()
app.delegate = controller
app.setActivationPolicy(.accessory)   // no Dock icon
app.run()
