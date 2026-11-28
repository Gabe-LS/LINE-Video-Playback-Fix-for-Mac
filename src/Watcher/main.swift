// LINE Video Playback Fix: when you open a video in LINE, plays it in Video Player for LINE
// instead of LINE's own player.
//
// How a selection in LINE is handled:
//  * LINE's main app logs "activating connection ... name=LINE.SeekPreviewService"
//    on every video selection. SeekPreviewService (makes seek-bar thumbnails,
//    long-lived, never touched) opens the selected video's cache file 10-160 ms
//    later, well before LINE's player helper (LINE.MediaService) does.
//  * The player helper is frozen the moment a selection is seen, so LINE's own
//    player can't start while the video is being identified.
//  * Cached video: as soon as SeekPreviewService has it open, Video Player for LINE plays
//    it and the player helper is killed (if it shows up later, it's killed on
//    its "create requested", before it can play).
//  * New download: SeekPreviewService doesn't open it; the new cache file
//    appearing is the trigger. Video Player for LINE streams it while it grows. The
//    player helper is frozen and killed once the download is done.
//  * A frozen helper is never resumed: resuming one crashed it in testing.
//    Killing is safe; launchd's 10 s restart throttle then only delays LINE's
//    own (unused) player.
// Video Player for LINE gets a hard link to the cache file, kept outside LINE's container.
// Started by launchd when LINE launches; exits when LINE quits.
import Foundation
import Darwin

let home = NSHomeDirectory()
let CACHE = home + "/Library/Group Containers/VUTU7AKEUR.jp.naver.line.mac/Real/Library/Data/Caches/lmv"
let LINE_EXE = "/Applications/LINE.app/Contents/MacOS/LINE"
let XPC = "/Applications/LINE.app/Contents/XPCServices/"
let HELPER_EXE = XPC + "LINE.MediaService.xpc/Contents/MacOS/LINE.MediaService"
let SEEK_EXE = XPC + "LINE.SeekPreviewService.xpc/Contents/MacOS/LINE.SeekPreviewService"
let NAME = "LINE Video Playback Fix"
let APPDIR = home + "/Library/Application Support/" + NAME
let VIEWER = APPDIR + "/Video Player for LINE.app/Contents/MacOS/Video Player for LINE"
let RUNDIR = home + "/Library/Caches/" + NAME          // hard links; same disk as LINE's cache
let LOGDIR = home + "/Library/Logs/" + NAME
let LOG = LOGDIR + "/watcher.log"

let ARM_WINDOW = 8.0          // after a selection, how long to look for the video
let FD_POLL: useconds_t = 5_000   // how often to check SeekPreviewService's open files
let SAME_VIDEO_AFTER = 0.3    // nothing changed by then -> the open file is the video
let LATE_HELPER_KILL = 15.0   // kill a player helper that starts this long after a takeover
let MAX_FREEZE = 60.0         // cap on keeping the helper frozen during a download
let LINE_POLL: useconds_t = 2_000_000
let STARTUP_GRACE = 30.0      // after launch, how long to wait for LINE before exiting
let LOG_MAX: Int64 = 1_000_000

func now() -> Double { Date().timeIntervalSince1970 }
func ms(_ t0: Double) -> String { String(format: "%.0f ms", (now() - t0) * 1000) }
func short(_ p: String) -> String { String((p as NSString).lastPathComponent.prefix(20)) }

// ---------------------------------------------------------------- log
let logLock = NSLock()
let stamp: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f }()
func log(_ m: String) {
    logLock.lock(); defer { logLock.unlock() }
    let fm = FileManager.default
    if fileSize(LOG) > LOG_MAX {
        try? fm.removeItem(atPath: LOG + ".old"); try? fm.moveItem(atPath: LOG, toPath: LOG + ".old")
    }
    let data = (stamp.string(from: Date()) + " " + m + "\n").data(using: .utf8)!
    if let h = FileHandle(forWritingAtPath: LOG) { h.seekToEndOfFile(); h.write(data); try? h.close() }
    else {
        try? fm.createDirectory(atPath: LOGDIR, withIntermediateDirectories: true)
        fm.createFile(atPath: LOG, contents: data)
    }
}

// ---------------------------------------------------------------- libproc
func pids(for exe: String) -> [pid_t] {
    let n = proc_listallpids(nil, 0)
    guard n > 0 else { return [] }
    var buf = [pid_t](repeating: 0, count: Int(n) + 64)
    let got = buf.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
    var path = [CChar](repeating: 0, count: 4096)
    var out: [pid_t] = []
    for pid in buf.prefix(Int(max(got, 0))) where pid > 0 {
        if proc_pidpath(pid, &path, UInt32(path.count)) > 0, String(cString: path) == exe { out.append(pid) }
    }
    return out
}

/// Video cache files a process has open (~0.2 ms per call).
func openCacheFiles(_ pid: pid_t) -> Set<String> {
    let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
    guard size > 0 else { return [] }
    let stride = MemoryLayout<proc_fdinfo>.stride
    var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride + 64)
    let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
    guard got > 0 else { return [] }
    var out = Set<String>()
    let vsize = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
    for fd in fds.prefix(Int(got) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
        var vi = vnode_fdinfowithpath()
        guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &vi, vsize) == vsize else { continue }
        let p = withUnsafeBytes(of: &vi.pvip.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        if p.contains("/Caches/lmv/") { out.insert(p) }
    }
    return out
}

func isStopped(_ pid: pid_t) -> Bool {
    var bi = proc_bsdinfo()
    let sz = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bi, sz) == sz && bi.pbi_status == UInt32(SSTOP)
}

func lineRunning() -> Bool { !pids(for: LINE_EXE).isEmpty }

func executablePath(_ pid: pid_t) -> String? {
    var path = [CChar](repeating: 0, count: 4096)
    return proc_pidpath(pid, &path, UInt32(path.count)) > 0 ? String(cString: path) : nil
}

/// The seek-bar helper is long-lived: remember its pid instead of scanning
/// every process on each selection.
let seekLock = NSLock()
var seekPidCache: pid_t = 0
func seekPid() -> pid_t? {
    seekLock.lock(); defer { seekLock.unlock() }
    if seekPidCache > 0, executablePath(seekPidCache) == SEEK_EXE { return seekPidCache }
    seekPidCache = pids(for: SEEK_EXE).first ?? 0
    return seekPidCache > 0 ? seekPidCache : nil
}

// ---------------------------------------------------------------- cache folder
func cacheFiles() -> Set<String> {
    var out = Set<String>()
    guard let e = FileManager.default.enumerator(atPath: CACHE) else { return out }
    while let rel = e.nextObject() as? String {
        if (e.fileAttributes?[.type] as? FileAttributeType) == .typeRegular { out.insert(CACHE + "/" + rel) }
    }
    return out
}

// ---------------------------------------------------------------- LINE's player helper
func signalName(_ s: Int32) -> String { s == SIGKILL ? "SIGKILL" : s == SIGSTOP ? "SIGSTOP" : "signal \(s)" }

func signalHelpers(_ s: Int32, _ why: String) {
    for pid in pids(for: HELPER_EXE) where kill(pid, s) == 0 {
        log("\(signalName(s)) player helper pid=\(pid) (\(why))")
    }
}

func killFrozenHelpers(_ why: String) {
    for pid in pids(for: HELPER_EXE) where isStopped(pid) && kill(pid, SIGKILL) == 0 {
        log("SIGKILL frozen player helper pid=\(pid) (\(why))")
    }
}

// ---------------------------------------------------------------- shared state
final class State {
    private let lock = NSLock()
    private var _session = 0, _killUntil = 0.0, _downloading = false, _selecting = false, _lastSelect = 0.0
    private var _knownSeekFiles = Set<String>()
    func newSession() -> Int { lock.lock(); defer { lock.unlock() }; _session += 1; _killUntil = 0; return _session }
    var session: Int { lock.lock(); defer { lock.unlock() }; return _session }
    var killUntil: Double {
        get { lock.lock(); defer { lock.unlock() }; return _killUntil }
        set { lock.lock(); _killUntil = newValue; lock.unlock() }
    }
    var downloading: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _downloading }
        set { lock.lock(); _downloading = newValue; lock.unlock() }
    }
    /// A selection is being identified: freeze any player helper that starts.
    var selecting: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _selecting }
        set { lock.lock(); _selecting = newValue; lock.unlock() }
    }
    /// Cache files the seek-bar helper already had open from earlier selections.
    var knownSeekFiles: Set<String> {
        get { lock.lock(); defer { lock.unlock() }; return _knownSeekFiles }
        set { lock.lock(); _knownSeekFiles = newValue; lock.unlock() }
    }
    /// True if this selection event isn't a duplicate of one <100 ms ago.
    func acceptSelect(at t: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if t - _lastSelect < 0.1 { return false }
        _lastSelect = t; return true
    }
}
let state = State()

// ---------------------------------------------------------------- Video Player for LINE launcher
final class Viewer {
    private let lock = NSLock()
    private var proc: Process?
    private var n = 0

    func play(_ path: String, growing: Bool) {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.createDirectory(atPath: RUNDIR, withIntermediateDirectories: true)
        n += 1
        var link = RUNDIR + "/v\(n).mp4"
        unlink(link)
        if Darwin.link(path, link) != 0 {
            log("hard link failed (errno \(errno)); using cache path directly"); link = path
        }
        var args = [link]
        if growing { args.append("--growing") }
        let old = proc
        if let o = old, o.isRunning { args += ["--replace", String(o.processIdentifier)] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: VIEWER)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice       // stderr goes to launchd's error log
        do { try p.run(); proc = p } catch { log("could not start Video Player for LINE: \(error)") }
        // The new player closes the old one once its first frame is on screen;
        // this is only a fallback in case it never gets that far.
        if let o = old {
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) { if o.isRunning { o.terminate() } }
        }
        removeLinks(except: link)
    }

    func stop() {
        lock.lock()
        if let p = proc, p.isRunning { p.terminate() }
        proc = nil
        lock.unlock()
        removeLinks(except: nil)
    }

    private func removeLinks(except keep: String?) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: RUNDIR)) ?? [] where name.hasSuffix(".mp4") {
            let p = RUNDIR + "/" + name
            if p != keep { unlink(p) }
        }
    }
}
let viewer = Viewer()

// ---------------------------------------------------------------- per-selection logic
func playCached(_ path: String, _ tSel: Double, _ how: String) {
    log("cached \(short(path))… -> Video Player for LINE (\(ms(tSel)) after selection, \(how))")
    viewer.play(path, growing: !mp4Complete(path))
    state.killUntil = now() + LATE_HELPER_KILL
    signalHelpers(SIGKILL, "Video Player for LINE took over")
}

func playDownload(_ path: String, _ tSel: Double, _ session: Int) {
    log("new download \(short(path))… -> Video Player for LINE streaming (\(ms(tSel)) after selection)")
    state.killUntil = 0
    state.downloading = true                         // helpers stay frozen; download continues
    state.selecting = false
    viewer.play(path, growing: true)
    let t0 = now()
    while now() - t0 < MAX_FREEZE, state.session == session, !mp4Complete(path) { usleep(100_000) }
    state.downloading = false
    if state.session == session {
        let done = mp4Complete(path)
        log("download \(done ? "complete" : "not finished") after \(String(format: "%.1f", now() - t0))s")
        state.killUntil = now() + LATE_HELPER_KILL
        signalHelpers(SIGKILL, "download done")
    }
}

func onSelect(_ tSel: Double) {
    let session = state.newSession()
    state.selecting = true
    let seek = seekPid()
    let beforeSeek = seek.map(openCacheFiles) ?? []
    // Freeze LINE's player at once so it can't start while we identify the
    // video. A frozen helper is only ever killed later, never resumed.
    signalHelpers(SIGSTOP, "video selected: keep LINE's player still")
    let beforeFiles = cacheFiles()
    if now() - tSel > 0.05 { log("slow: selection snapshot took \(ms(tSel))") }
    let known = state.knownSeekFiles
    var closed = Set<String>()
    var provisional: String?
    var n = 0
    func takeCached(_ f: String, _ how: String) {
        state.selecting = false
        state.knownSeekFiles = [f]
        playCached(f, tSel, how)
    }
    while now() - tSel < ARM_WINDOW, state.session == session {
        if provisional == nil, let seek = seek {
            let cur = openCacheFiles(seek)
            closed.formUnion(beforeSeek.subtracting(cur))
            let fresh = cur.subtracting(beforeSeek).union(cur.intersection(closed))
            if let f = fresh.sorted().first { return takeCached(f, "seek-bar helper opened it") }
            // Opened before our snapshot: anything it holds that isn't from an
            // earlier selection is the new video.
            if let f = cur.subtracting(known).sorted().first { return takeCached(f, "seek-bar helper has it open") }
            if !cur.isEmpty, closed.isEmpty, now() - tSel > SAME_VIDEO_AFTER {
                provisional = cur.sorted().first!            // same video selected again
                takeCached(provisional!, "same video again")
                // keep watching for a new download in case that guess was wrong
            }
        }
        n += 1
        if n % 5 == 0, let f = cacheFiles().subtracting(beforeFiles).sorted().first {   // ~every 25 ms
            state.knownSeekFiles = (seek.map(openCacheFiles) ?? []).union([f])
            return playDownload(f, tSel, session)
        }
        usleep(FD_POLL)
    }
    if provisional == nil, state.session == session {
        state.selecting = false
        log("no video found for this selection after \(ms(tSel))")
        killFrozenHelpers("no video found")          // frozen helpers can't be resumed safely
    }
}

// ---------------------------------------------------------------- LINE's log events
func handleEvent(_ line: Data) {
    guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
          let msg = obj["eventMessage"] as? String else { return }
    if msg.contains("create requested") {
        let pid = (obj["processID"] as? NSNumber)?.int32Value ?? 0
        guard pid > 0 else { return }
        if state.selecting || state.downloading {
            if kill(pid, SIGSTOP) == 0 { log("SIGSTOP player helper pid=\(pid) (started during a selection or download)") }
        } else if now() < state.killUntil {
            if kill(pid, SIGKILL) == 0 { log("SIGKILL player helper pid=\(pid) (started late; Video Player for LINE is playing)") }
        }
    } else if msg.contains("activating connection"), msg.contains("name=LINE.SeekPreviewService") {
        let t = now()
        guard state.acceptSelect(at: t) else { return }
        log("video selected in LINE")
        Thread.detachNewThread { onSelect(t) }
    }
}

var logStream: Process?
func startLogStream() -> Process {
    let predicate = "(process == \"LINE\" AND eventMessage CONTAINS \"activating connection\" "
                  + "AND eventMessage CONTAINS \"name=LINE.SeekPreviewService\") OR "
                  + "(process == \"LINE.MediaService\" AND eventMessage CONTAINS \"create requested\")"
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/log")
    p.arguments = ["stream", "--style", "ndjson", "--predicate", predicate]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { log("could not start log stream: \(error)") }
    Thread.detachNewThread {
        let h = pipe.fileHandleForReading
        var buf = Data()
        while true {
            let d = h.availableData
            if d.isEmpty { break }                        // stream ended
            buf.append(d)
            while let i = buf.firstIndex(of: 0x0A) {
                handleEvent(buf.subdata(in: buf.startIndex..<i))
                buf.removeSubrange(buf.startIndex...i)
            }
        }
    }
    return p
}

// ---------------------------------------------------------------- main
func cleanup() {
    killFrozenHelpers("watcher exit")               // never resume: killing is safe
    viewer.stop()
    if let s = logStream, s.isRunning { s.terminate() }
}

func mainLoop() {
    let t0 = now()
    while !lineRunning() {
        if now() - t0 > STARTUP_GRACE { exit(0) }    // LINE isn't running: nothing to do
        sleep(1)
    }
    log("LINE is running -> watching for video selections")
    _ = cacheFiles()                                 // warm up access to LINE's cache folder
    state.knownSeekFiles = seekPid().map(openCacheFiles) ?? []
    while lineRunning() {
        let s = startLogStream()
        logStream = s
        while lineRunning(), s.isRunning { usleep(LINE_POLL) }
        if s.isRunning { s.terminate() } else { log("log stream ended unexpectedly -> restarting it") }
    }
    log("LINE quit -> exiting")
}

var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT, SIGHUP] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler { cleanup(); exit(0) }
    src.resume()
    signalSources.append(src)
}
Thread.detachNewThread { mainLoop(); cleanup(); exit(0) }
dispatchMain()
