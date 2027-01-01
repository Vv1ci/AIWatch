import Cocoa
import Darwin
import Network

struct Settings: Decodable {
  let mixedPort: UInt16
  let tunIPv4: String
  let initialRegion: String
}
let baseSettings: Settings = {
  guard let url = Bundle.main.url(forResource: "settings", withExtension: "json"),
    let data = try? Data(contentsOf: url),
    let value = try? JSONDecoder().decode(Settings.self, from: data),
    value.mixedPort > 0, ["SG", "JP", "US"].contains(value.initialRegion),
    inet_addr(value.tunIPv4) != INADDR_NONE
  else {
    fputs("Invalid or missing settings.json\n", stderr)
    exit(2)
  }
  return value
}()
var settings: Settings {
  guard let current = runtime.current else { return baseSettings }
  return Settings(
    mixedPort: current.port, tunIPv4: current.address, initialRegion: baseSettings.initialRegion)
}
let apps = ["Gemini", "Claude"]
let home = NSHomeDirectory()
let defaults = UserDefaults.standard
func processes() -> [Int32: String] {
  var ids = [Int32](repeating: 0, count: 8192)
  let n = proc_listallpids(&ids, Int32(ids.count * 4))
  var result = [Int32: String]()
  var buf = [CChar](repeating: 0, count: 4096)
  for pid in ids.prefix(max(0, min(Int(n), ids.count))) where pid > 1 {
    guard proc_pidpath(pid, &buf, 4096) > 0 else { continue }
    let p = String(cString: buf)
    for a in apps {
      let suffix = "/Applications/" + a + ".app/Contents/"
      if p.hasPrefix(suffix) || p.hasPrefix(home + suffix) {
        result[pid] = p
      }
    }
  }
  return result
}
func readCommand(_ file: String, _ args: [String]) -> String {
  let p = Process()
  let pipe = Pipe()
  p.executableURL = URL(fileURLWithPath: file)
  p.arguments = args
  p.standardOutput = pipe
  p.standardError = FileHandle.nullDevice
  do { try p.run() } catch { return "" }
  let data = pipe.fileHandleForReading.readDataToEndOfFile()
  p.waitUntilExit()
  return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : ""
}
func portOpen(_ port: UInt16 = settings.mixedPort) -> Bool {
  let fd = socket(AF_INET, SOCK_STREAM, 0)
  guard fd >= 0 else { return false }
  defer { close(fd) }
  _ = fcntl(fd, F_SETFL, O_NONBLOCK)
  var addr = sockaddr_in()
  addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
  addr.sin_family = sa_family_t(AF_INET)
  addr.sin_port = port.bigEndian
  addr.sin_addr.s_addr = inet_addr("127.0.0.1")
  let r = withUnsafePointer(to: &addr) { ptr in
    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
    }
  }
  if r == 0 { return true }
  guard errno == EINPROGRESS else { return false }
  var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
  var err: Int32 = 0
  var len = socklen_t(4)
  return poll(&p, 1, 60) > 0 && getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0 && err == 0
}
func tunnelDevice(_ ip: String = settings.tunIPv4) -> String? {
  var head: UnsafeMutablePointer<ifaddrs>?
  guard getifaddrs(&head) == 0, head != nil else { return nil }
  defer { freeifaddrs(head) }
  var cur = head
  while let ptr = cur {
    let i = ptr.pointee
    cur = i.ifa_next
    guard let addr = i.ifa_addr, addr.pointee.sa_family == AF_INET,
      String(cString: i.ifa_name).hasPrefix("utun"), i.ifa_flags & UInt32(IFF_UP) != 0
    else { continue }
    var host = [CChar](repeating: 0, count: 64)
    if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, 64, nil, 0, NI_NUMERICHOST) == 0
      && String(cString: host) == ip
    {
      return String(cString: i.ifa_name)
    }
  }
  return nil
}
func tunnel() -> Bool { tunnelDevice() != nil }
func routeDevice(_ ip: String) -> String? {
  let out = readCommand("/sbin/route", ["-n", "get"] + (ip.contains(":") ? ["-inet6"] : []) + [ip])
  return out.components(separatedBy: "interface: ").dropFirst().first?.split(whereSeparator: {
    $0.isWhitespace
  }).first.map(String.init)
}
let countries = ["SG", "JP", "US"]
let countryNames = ["新加坡", "日本", "美国"]
let cities = ["洛杉矶", "丹佛", "芝加哥", "纽约", "凤凰城", "安克雷奇", "檀香山"]
let americanZones = [
  "America/Los_Angeles", "America/Denver", "America/Chicago", "America/New_York", "America/Phoenix",
  "America/Anchorage", "Pacific/Honolulu",
]
func targetZone(_ country: String, _ city: Int) -> String {
  switch country {
  case "JP": return "Asia/Tokyo"
  case "US": return americanZones[city]
  default: return "Asia/Singapore"
  }
}
final class RegionPicker: NSView {
  let country = NSPopUpButton(frame: NSRect(x: 0, y: 66, width: 300, height: 26))
  let city = NSPopUpButton(frame: NSRect(x: 0, y: 34, width: 300, height: 26))
  let preview = NSTextField(labelWithString: "")
  init(_ code: String, _ index: Int) {
    super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 94))
    country.addItems(withTitles: countryNames)
    country.selectItem(at: countries.firstIndex(of: code) ?? 0)
    city.addItems(withTitles: cities)
    city.selectItem(at: index)
    preview.frame = NSRect(x: 4, y: 4, width: 296, height: 21)
    for box in [country, city] {
      box.target = self
      box.action = #selector(updateZone)
      addSubview(box)
    }
    addSubview(preview)
    updateZone()
  }
  required init?(coder: NSCoder) { fatalError() }
  @objc func updateZone() {
    let code = countries[country.indexOfSelectedItem]
    city.isHidden = code != "US"
    preview.stringValue = "启动时区 · " + targetZone(code, city.indexOfSelectedItem)
  }
}

func readTZ(_ pid: Int32) -> String {
  var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
  var size = 0
  guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4, size < 8_000_000 else { return "无法读取" }
  var bytes = [UInt8](repeating: 0, count: size)
  guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return "无法读取" }
  let argc = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
  guard argc > 0, argc < size else { return "无法读取" }
  var pos = 4
  func field() -> ArraySlice<UInt8>? {
    guard pos < size, let end = bytes[pos..<size].firstIndex(of: 0) else { return nil }
    defer { pos = end + 1 }
    return bytes[pos..<end]
  }
  guard field() != nil else { return "无法读取" }
  while pos < size && bytes[pos] == 0 { pos += 1 }
  for _ in 0..<argc { if field() == nil { return "无法读取" } }
  while let value = field(), !value.isEmpty {
    if value.starts(with: [84, 90, 61]) {
      let tz = String(decoding: value.dropFirst(3).prefix(80), as: UTF8.self)
      return TimeZone(identifier: tz) != nil ? tz : "无效 TZ"
    }
  }
  return "未设置 TZ"
}
func clientZones() -> [(String, String)] {
  let all = processes()
  return apps.flatMap { name -> [(String, String)] in
    let suffix = "/Applications/" + name + ".app/Contents/MacOS/" + name
    return all.filter { $0.value == suffix || $0.value == home + suffix }.map {
      (name, readTZ($0.key))
    }
  }
}
func zoneIssue(_ rows: [(String, String)], _ clientZone: String) -> String? {
  let bad = rows.filter { $0.1 != clientZone }.map { $0.0 + " " + $0.1 }
  return bad.isEmpty ? nil : bad.joined(separator: "、") + "，请退出后从菜单重开"
}
func inspect(_ region: String, _ strict: Bool, _ expected: String) -> String? {
  if strict, let issue = zoneIssue(clientZones(), expected) { return issue }
  guard let dev = tunnelDevice(), routeDevice("1.1.1.1") == dev else { return "IPv4 未走 Clash" }
  let dns = Set(
    readCommand("/usr/sbin/scutil", ["--dns"]).split(separator: "\n").compactMap {
      line -> String? in
      let fields = line.split(whereSeparator: { $0.isWhitespace })
      return fields.first?.hasPrefix("nameserver[") == true ? fields.last.map(String.init) : nil
    })
  if dns.isEmpty { return "无法核实 DNS 路由" }
  for ip in dns {
    guard ip.utf8.count < 100, !ip.hasPrefix("-"), routeDevice(ip) == dev else {
      return "DNS 路由未确认走 Clash"
    }
  }
  return ipv6Issue(dev)
}
func assessIPv6(_ dev: String, _ devices: [String?], _ table: String) -> String? {
  if let outside = devices.compactMap({ $0 }).first(where: { $0 != dev }) {
    return "公网 IPv6 走 " + outside + "，未走 " + dev
  }
  guard table.contains("Destination") else { return "无法核实 IPv6 路由表" }
  let rows = table.split(separator: "\n").map { $0.split(whereSeparator: { $0.isWhitespace }) }
    .filter { $0.count >= 4 }
  let ranges = Set(
    rows.filter { String($0[3]) == dev && !$0[2].contains("I") }.map { String($0[0]) })
  let covered =
    ranges.contains("2000::/3") || ranges.contains("::/1")
    || (ranges.contains("2000::/4") && ranges.contains("3000::/4")) || ranges.contains("::/2")
    || ranges.contains("::/0")
  for f in rows where f[0] == "default" && !f[2].contains("I") && String(f[3]) != dev {
    if !covered || devices.contains(nil) { return "IPv6 默认出口 " + String(f[3]) + "，未确认接管" }
  }
  return nil
}
func ipv6Issue(_ dev: String) -> String? {
  let paths = ["2606:4700:4700::1111", "2001:4860:4860::8888", "2a00:1450:4001::1"].map {
    routeDevice($0)
  }
  return assessIPv6(dev, paths, readCommand("/usr/sbin/netstat", ["-rn", "-f", "inet6"]))
}
func location(_ proxy: Bool) -> String {
  guard tunnel() else { return "" }
  let opts =
    proxy ? ["--noproxy", "", "-x", "http://127.0.0.1:\(settings.mixedPort)"] : ["--noproxy", "*"]
  let s = readCommand(
    "/usr/bin/curl",
    ["-q", "-fsS", "--max-time", "5"] + opts + ["https://www.cloudflare.com/cdn-cgi/trace"])
  return s.split(separator: "\n").first(where: { $0.hasPrefix("loc=") }).map {
    String($0.dropFirst(4))
  } ?? ""
}
func check() -> String {
  guard tunnel() else { return "未检测到 Clash TUN" }
  let route = readCommand("/sbin/route", ["-n", "get", "1.1.1.1"])
  guard route.contains("interface: utun") else { return "系统路由异常" }
  final class Probe { var value = "" }
  let proxy = Probe()
  let system = Probe()
  DispatchQueue.concurrentPerform(iterations: 2) { index in
    if index == 0 { proxy.value = location(true) } else { system.value = location(false) }
  }
  guard proxy.value.count == 2 else { return "代理出口检测超时或失败" }
  guard system.value.count == 2 else { return "系统出口检测超时或失败" }
  guard proxy.value == system.value else { return "出口不一致 " + proxy.value + " / " + system.value }
  return proxy.value
}
final class BadgeView: NSView {
  var action: (() -> Void)?
  var origin = NSPoint.zero
  var moved = false
  let label = "AI"
  var color = NSColor.systemOrange { didSet { if color != oldValue { needsDisplay = true } } }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) {
    origin = NSEvent.mouseLocation
    moved = false
  }
  override func mouseDragged(with event: NSEvent) {
    let p = NSEvent.mouseLocation
    if !moved && hypot(p.x - origin.x, p.y - origin.y) < 3 { return }
    moved = true
    window?.performDrag(with: event)
    savePosition()
  }
  func savePosition() {
    guard let w = window else { return }
    let frame = (w.screen ?? NSScreen.main)?.visibleFrame ?? w.frame
    w.setFrameOrigin(
      NSPoint(
        x: max(frame.minX, min(w.frame.minX, frame.maxX - w.frame.width)),
        y: max(frame.minY, min(w.frame.minY, frame.maxY - w.frame.height))))
    defaults.set(NSStringFromPoint(w.frame.origin), forKey: "badgeOrigin")
  }
  override func mouseUp(with event: NSEvent) { if !moved { action?() } }
  override func rightMouseDown(with event: NSEvent) { action?() }
  override func draw(_ dirtyRect: NSRect) {
    NSColor(white: 0.10, alpha: 0.94).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 13, yRadius: 13).fill()
    color.setFill()
    NSBezierPath(ovalIn: NSRect(x: 9, y: 9, width: 8, height: 8)).fill()
    (label as NSString).draw(
      at: NSPoint(x: 22, y: 5.5),
      withAttributes: [
        .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white,
      ])
  }
}
class Guard: NSObject, NSApplicationDelegate, NSMenuDelegate {
  var detecting = false, detectAfter = Date.distantPast
  var diagnostic: String?
  let loginItem = NSMenuItem(), networkItem = NSMenuItem()
  let zoneItems = [NSMenuItem(), NSMenuItem()]
  func menuWillOpen(_ menu: NSMenu) {
    updateLoginTitle()
    networkItem.title = runtime.current?.summary ?? "尚未连接内核"
    repairItem.isHidden = repairing || !reason.contains("IPv6")
    let rows = clientZones()
    for (i, name) in apps.enumerated() {
      let values = rows.filter { $0.0 == name }.map { $0.1 }
      zoneItems[i].title = name + " · " + (values.isEmpty ? "未运行" : values.joined(separator: " / "))
    }
  }
  var badge: NSPanel!
  let face = BadgeView(frame: NSRect(x: 0, y: 0, width: 46, height: 26))
  func makeBadge() {
    badge = NSPanel(
      contentRect: face.bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    badge.isOpaque = false
    badge.backgroundColor = .clear
    badge.level = .floating
    badge.hidesOnDeactivate = false
    badge.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    badge.contentView = face
    face.action = { [weak self] in
      guard let s = self else { return }
      s.menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: s.face)
    }
    if let f = NSScreen.main?.visibleFrame {
      var p = NSPoint(x: f.maxX - 67, y: f.maxY - 51)
      if let saved = defaults.string(forKey: "badgeOrigin") {
        let q = NSPointFromString(saved)
        if NSScreen.screens.contains(where: {
          $0.visibleFrame.contains(NSRect(origin: q, size: face.frame.size))
        }) {
          p = q
        }
      }
      badge.setFrameOrigin(p)
    }
    badge.orderFrontRegardless()
  }
  var item: NSStatusItem!
  let menu = NSMenu(), info = NSMenuItem(), count = NSMenuItem()
  let monitor = NWPathMonitor()
  var held = [Int32: String]()
  var auditBusy = false
  var auditNext = Date.distantPast
  let strictItem = NSMenuItem()
  var strict = defaults.bool(forKey: "strictZone")
  @objc func toggleZone() {
    strict.toggle()
    defaults.set(strict, forKey: "strictZone")
    strictItem.state = strict ? .on : .off
    retry()
  }
  var ready = false, sleeping = false, busy = false, failures = false
  var epoch = 0, failedChecks = 0
  var previousPath: NWPath?
  var started: Date?
  let timing = NSMenuItem()
  func pathChanged(_ path: NWPath) {
    if previousPath == path { return }
    let first = previousPath == nil
    previousPath = path
    if first || sleeping || manualOffline { return }
    block("网络路径变更，检查出口")
    tick()
  }
  var next = Date.distantPast
  var region = defaults.string(forKey: "region") ?? settings.initialRegion
  var reason = "启动检查中"
  var last = [Int32: String]()
  private func rememberHeld() {

    let saved = Dictionary(uniqueKeysWithValues: held.map { (String($0.key), $0.value) })
    defaults.set(saved, forKey: "pausedByAIWatch")
    defaults.synchronize()
  }
  private func restoreHeld() {
    let current = processes()
    let saved = defaults.dictionary(forKey: "pausedByAIWatch") as? [String: String] ?? [:]
    for (id, path) in saved {
      if let pid = Int32(id), current[pid] == path { held[pid] = path }
    }
  }
  private let gateQueue = DispatchQueue(label: "AIWatch.gate")
  private var gateBusy = false, gateActive = false, gateFailed = false, gateUncertain = true
  private var gateDue = Date.distantPast
  private var terminating = false
  private var manualOffline = false
  private let offlineItem = NSMenuItem()
  private let recheck = NSMenuItem(title: "立即复核（短暂断网）", action: #selector(retry), keyEquivalent: "")
  @objc func toggleOffline() {
    manualOffline.toggle()
    offlineItem.title = manualOffline ? "恢复自动保护" : "手动离线"
    recheck.action = manualOffline ? nil : #selector(retry)
    recheck.target = manualOffline ? nil : self
    if manualOffline { block("手动离线") } else { retry() }
  }
  private func runGate(_ block: Bool, _ ids: [Int32]) -> Bool {
    guard runtime.current != nil else { return false }
    if block && (tunnelDevice() == nil || routeDevice("1.1.1.1") != tunnelDevice()) { return false }
    do { try Clash().apply(block: block, ids: ids) } catch { return false }
    if block, let dev = tunnelDevice(), ipv6Issue(dev) != nil { return false }
    return true
  }
  func syncProcesses() {
    let current = processes()
    last = current
    failures = false
    let want = !ready || manualOffline
    let reachable = tunnel()
    if !terminating && !repairing && !gateBusy && (want ? reachable : gateUncertain || gateActive)
      && Date() >= gateDue
    {
      gateBusy = true
      if want { gateUncertain = true }
      let ids = Array(current.keys)
      gateQueue.async {
        let ok = self.runGate(want, ids)
        DispatchQueue.main.async {
          if self.terminating { return }
          self.gateBusy = false
          self.gateFailed = !ok
          self.gateActive = want && ok
          self.gateUncertain = want || !ok
          self.gateDue =
            (want != (!self.ready || self.manualOffline))
            ? .distantPast : Date().addingTimeInterval(ok ? 1.5 : 2)
          self.syncProcesses()
        }
      }
    }
    let previous = held
    let fallback = want && (!reachable || gateFailed || repairing || reason.contains("IPv6"))
    for (pid, path) in held where current[pid] != path { held.removeValue(forKey: pid) }
    if fallback {
      for (pid, path) in current {
        if kill(pid, SIGSTOP) == 0 { held[pid] = path } else if errno != ESRCH { failures = true }
      }
    } else if !want || gateActive {
      for (pid, _) in held {
        if kill(pid, SIGCONT) == 0 || errno == ESRCH {
          held.removeValue(forKey: pid)
        } else {
          failures = true
        }
      }
    }
    if previous != held { rememberHeld() }
    do {
      let active = ready && !manualOffline && !gateUncertain
      if active, let start = started {
        timing.title = String(format: "最近一次成功检测至放行 %.2f 秒", Date().timeIntervalSince(start))
        started = nil
      }
      let warning = failures || (gateFailed && !want)
      let state =
        warning ? "异常" : fallback || !held.isEmpty ? "暂停" : active ? "正常" : gateActive ? "离线" : "切换"
      item.button?.title = warning ? "AI ⚠" : active ? "AI ✓" : "AI ❚❚"
      face.color = warning ? .systemRed : active ? .systemGreen : .systemOrange
      face.setAccessibilityLabel("AI " + state)
      let detail =
        fallback
        ? "网络拦截不可用，进程暂停"
        : gateActive ? "仅阻断客户端网络" : warning ? "恢复未确认" : active ? "网络已放行" : "正在切换网络规则"
      info.title = (manualOffline ? "手动离线" : reason) + " · " + region
      count.title = detail + " · 共 \(current.count) 个进程，暂停 \(held.count) 个"
      let status = info.title + " / " + count.title
      item.button?.toolTip = status
      if face.toolTip != state + " · " + status { face.toolTip = state + " · " + status }
      if status != defaults.string(forKey: "status") { defaults.set(status, forKey: "status") }
    }
  }
  func block(_ why: String) {
    epoch += 1
    if ready { gateDue = .distantPast }
    ready = false
    if started == nil { started = Date() }
    reason = why
    next = .distantPast
    syncProcesses()
  }
  func accept(_ result: String) {
    if result == region {
      if !ready { gateDue = .distantPast }
      ready = true
      failedChecks = 0
      reason = "保护中，出口正常"
      next = Date().addingTimeInterval(12)
    } else {
      block(result.count == 2 ? "出口变为 " + result : result)
      failedChecks = min(4, failedChecks + 1)
      next = Date().addingTimeInterval(failedChecks == 1 ? 0.35 : failedChecks == 2 ? 1 : 2)
    }
    syncProcesses()
  }
  @objc func tick() {
    if sleeping || manualOffline || repairing {
      syncProcesses()
      return
    }
    if runtime.current == nil || !tunnel() || !portOpen() {
      if !detecting && Date() >= detectAfter {
        detecting = true
        let opt = Options.saved
        DispatchQueue.global().async {
          let result = Result { try discover(opt) }
          DispatchQueue.main.async {
            self.detecting = false
            self.detectAfter = Date().addingTimeInterval(5)
            guard opt == Options.saved else { return }
            switch result {
            case .success(let pair):
              runtime.set(pair)
              self.retry()
            case .failure(let error): self.diagnostic = error.localizedDescription
            }
          }
        }
      }
      if ready || busy { block("虚拟网卡断开") }
      reason = diagnostic ?? "等待 Clash 与 TUN 自动识别"
      syncProcesses()
      return
    }
    if !ready || gateUncertain || !held.isEmpty { syncProcesses() }
    if ready && !auditBusy && Date() >= auditNext {
      auditBusy = true
      auditNext = Date().addingTimeInterval(3)
      let t = epoch
      let r = region
      let z = strict
      let tz = clientZone
      DispatchQueue.global().async {
        let issue = inspect(r, z, tz)
        DispatchQueue.main.async {
          self.auditBusy = false
          if self.epoch == t, let issue = issue { self.block(issue) }
        }
      }
    }
    if busy || Date() < next { return }
    busy = true
    if !ready { started = Date() }
    let token = epoch
    let country = region
    let exact = strict
    let tz = clientZone
    DispatchQueue.global().async {
      let r = inspect(country, exact, tz) ?? check()
      let verified =
        r == country ? (inspect(country, exact, tz) ?? (portOpen() ? r : "本地代理端口未响应")) : r
      DispatchQueue.main.async {
        self.busy = false
        if self.epoch == token && !self.sleeping && !self.manualOffline {
          self.accept(verified)
        } else if !self.sleeping && !self.manualOffline {
          self.tick()
        }
      }
    }
  }
  @objc func sleepNow() {
    sleeping = true
    block("电脑休眠")
  }
  @objc func wake() {
    sleeping = false
    block("唤醒后复核")
    tick()
  }
  @objc func retry() {
    guard !manualOffline else { return }
    block("重新检查")
    tick()
  }
  var cityIndex = americanZones.firstIndex(of: defaults.string(forKey: "usZone") ?? "") ?? 0
  var clientZone: String { targetZone(region, cityIndex) }
  func refreshRegion() {
    let title =
      region == "US"
      ? "美国 · " + cities[cityIndex] : countryNames[countries.firstIndex(of: region) ?? 0]
    for entry in menu.items where entry.action == #selector(launch(_:)) {
      entry.title = "打开 " + apps[entry.tag] + "（" + title + "时区）"
    }
    menu.items.first { $0.action == #selector(change) }?.title = "设置可信地区…（" + title + "）"
    strictItem.title = "严格检查主进程 TZ（" + clientZone + "）"
  }
  @objc func change() {
    let a = NSAlert()
    a.messageText = "可信出口地区与启动时区"
    a.informativeText =
      "请在 Clash 中自行切换到对应地区。保存后立即复核出口。已运行的客户端需用 ⌘Q 退出，再从 AIWatch 打开才会应用新时区。严格检查不通过时两个客户端都会离线。"
    let picker = RegionPicker(region, cityIndex)
    a.accessoryView = picker
    a.addButton(withTitle: "保存")
    a.addButton(withTitle: "取消")
    NSApp.activate(ignoringOtherApps: true)
    guard a.runModal() == .alertFirstButtonReturn else { return }
    let code = countries[picker.country.indexOfSelectedItem]
    let index = picker.city.indexOfSelectedItem
    guard code != region || (code == "US" && index != cityIndex) else { return }
    cityIndex = index
    region = code
    defaults.set(americanZones[index], forKey: "usZone")
    defaults.set(code, forKey: "region")
    refreshRegion()
    if !manualOffline { retry() }
  }
  @objc func launch(_ sender: NSMenuItem) {
    guard !manualOffline else { return }
    guard ready, !gateUncertain, !manualOffline, tunnel(), portOpen() else {
      retry()
      return
    }
    let name = apps[sender.tag]
    for root in ["/Applications/", home + "/Applications/"] {
      let url = URL(fileURLWithPath: root + name + ".app")
      if FileManager.default.fileExists(atPath: url.path) {
        if NSWorkspace.shared.runningApplications.contains(where: {
          $0.bundleURL?.standardizedFileURL == url.standardizedFileURL
        }) {
          let alert = NSAlert()
          alert.messageText = name + " 已在运行"
          alert.informativeText = "要应用 \(clientZone)，请先保存工作并用 ⌘Q 完全退出，再从此菜单打开。"
          alert.runModal()
          return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.environment = ["TZ": clientZone]
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
          if let error = error { DispatchQueue.main.async { NSAlert(error: error).runModal() } }
        }
        return
      }
    }
    let a = NSAlert()
    a.messageText = "未找到 " + name + ".app"
    a.runModal()
  }
  let repairItem = NSMenuItem()
  private var repairing = false
  @objc func repairHotspot() {
    guard !repairing else {
      return
    }
    let a = NSAlert()
    a.messageText = "重新加载 Clash 虚拟网卡？"
    a.informativeText = "当前网络提供了 IPv6。重新加载会尝试让 Clash 接管全机公网 IPv6，其他软件可能短暂重连。不关闭系统 IPv6，不改订阅文件。"
    a.addButton(withTitle: "重新加载")
    a.addButton(withTitle: "取消")
    NSApp.activate(ignoringOtherApps: true)
    guard a.runModal() == .alertFirstButtonReturn else { return }
    repairing = true
    block("正在重新加载 Clash")
    gateQueue.async {
      let success = (try? Clash().install(repair: true)) != nil
      DispatchQueue.main.async {
        self.repairing = false
        self.retry()
        if !success {
          let msg = NSAlert()
          msg.messageText = "未确认 Clash 接管 IPv6"
          msg.informativeText = "请查看 AIWatch 最新检测结果。若仍显示公网 IPv6 绕行，客户端将保持暂停。"
          msg.runModal()
        }
      }
    }
  }
  @objc func quit() { NSApp.terminate(nil) }
  func applicationWillTerminate(_ notification: Notification) {
    terminating = true
    do { gateQueue.sync { _ = runGate(false, []) } }
    manualOffline = false
    ready = true
    syncProcesses()
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.menu = menu
    makeBadge()
    restoreHeld()
    menu.addItem(info)
    menu.addItem(count)
    menu.addItem(.separator())
    func add(_ title: String, _ action: Selector, _ tag: Int = 0) {
      let m = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
      m.target = self
      m.tag = tag
    }
    for (i, a) in apps.enumerated() { add("打开 " + a, #selector(launch(_:)), i) }
    menu.addItem(.separator())
    repairItem.title = "修复热点 IPv6 路由…"
    repairItem.action = #selector(repairHotspot)
    repairItem.target = self
    menu.addItem(repairItem)
    add("设置可信地区…", #selector(change))

    strictItem.action = #selector(toggleZone)
    strictItem.target = self
    strictItem.state = strict ? .on : .off
    menu.addItem(strictItem)
    menu.delegate = self
    offlineItem.title = "手动离线"
    offlineItem.target = self
    offlineItem.action = #selector(toggleOffline)
    menu.addItem(offlineItem)
    let details = NSMenu(title: "保护详情")
    let parent = menu.addItem(withTitle: "保护详情", action: nil, keyEquivalent: "")
    parent.submenu = details
    details.addItem(networkItem)
    for row in zoneItems { details.addItem(row) }
    details.addItem(withTitle: "DNS / IPv6 路由检查已启用", action: nil, keyEquivalent: "")
    details.addItem(withTitle: "外部浏览器不受 AIWatch 单独保护", action: nil, keyEquivalent: "")
    timing.title = "等待首次出口检测"
    details.addItem(timing)
    details.addItem(.separator())
    details.addItem(recheck)
    recheck.target = self
    menu.addItem(.separator())
    refreshRegion()
    add("连接与高级设置…", #selector(connectionSettings))
    loginItem.target = self
    loginItem.action = #selector(toggleLogin)
    menu.addItem(loginItem)
    add("检查更新…", #selector(checkUpdates))
    menu.addItem(.separator())
    add("退出并解除保护", #selector(quit))
    let nc = NSWorkspace.shared.notificationCenter
    nc.addObserver(
      self, selector: #selector(sleepNow), name: NSWorkspace.willSleepNotification, object: nil)
    nc.addObserver(
      self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
    monitor.pathUpdateHandler = { [weak self] path in self?.pathChanged(path) }
    monitor.start(queue: .main)
    syncProcesses()
    RunLoop.main.add(
      Timer(
        timeInterval: 0.7, target: self, selector: #selector(tick), userInfo: nil, repeats: true),
      forMode: .common)
    tick()
  }
}
let agent = Guard()
if CommandLine.arguments.contains("--check-release") {
  do { print(try latestVersion()) } catch {
    print(error.localizedDescription)
    exit(2)
  }
  exit(0)
}
if CommandLine.arguments.contains("--detect") {
  do {
    print(try discover(Options()).summary)
    exit(0)
  } catch {
    print(error.localizedDescription)
    exit(2)
  }
}
if CommandLine.arguments.contains("--probe") {
  guard let connection = try? discover(Options.saved) else { exit(2) }
  runtime.set(connection)
  let t = Date()
  let r = inspect(agent.region, agent.strict, agent.clientZone) ?? check()
  print(
    r, inspect(agent.region, agent.strict, agent.clientZone) ?? "PASS", Date().timeIntervalSince(t))
  exit(0)
}
if CommandLine.arguments.contains("--audit") {
  precondition(versionParts("v0.2.0") == [0, 2, 0] && versionParts("v1.2.3-beta") == nil)
  let table = "Destination Gateway Flags Netif\ndefault fe80::1 UGcg en0\n"
  precondition(assessIPv6("utun7", ["en0"], table) != nil)
  precondition(assessIPv6("utun7", ["utun7"], table + "2000::/3 link U utun7") == nil)
  precondition(assessIPv6("utun7", [nil], "Destination Gateway Flags Netif") == nil)
  precondition(targetZone("SG", 0) == "Asia/Singapore" && targetZone("JP", 0) == "Asia/Tokyo")
  for z in americanZones + ["Asia/Singapore", "Asia/Tokyo"] {
    precondition(
      TimeZone(identifier: z) != nil && zoneIssue([("Gemini", z), ("Claude", z)], z) == nil)
    precondition(zoneIssue([("Claude", "未设置 TZ")], z) != nil)
  }
  precondition(zoneIssue([("Gemini", "Asia/Singapore")], "Asia/Tokyo") != nil)
  let ctl = Clash(userHome: "/Example Home")
  precondition(ctl.matches("/Applications/Claude.app/Contents/MacOS/Claude"))
  precondition(ctl.matches("/Example Home/Applications/Gemini.app/Contents/MacOS/Gemini"))
  precondition(!ctl.matches("/Applications/ClaudeBeta.app/Contents/MacOS/Claude"))
  precondition(!ctl.matches("/Applications/Browser.app/Contents/MacOS/Browser"))
  precondition(!ctl.owns([]))
  precondition((try? ctl.overlay("mode: direct")) == nil)
  let sample = try! ctl.overlay("x: y\nmode: global\nrules:\n- MATCH,DIRECT")
  precondition(sample.contains("MATCH,GLOBAL") && sample.contains("mode: rule"))
  print("Offline self-check passed")
  exit(0)
}
let lockFD = open(
  NSTemporaryDirectory() + "local.aiwatch.desktop.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC,
  0o600)
if lockFD < 0 || flock(lockFD, LOCK_EX | LOCK_NB) != 0 { exit(0) }
let app = NSApplication.shared
if NSRunningApplication.runningApplications(withBundleIdentifier: "local.aiwatch.desktop").contains(
  where: { $0.processIdentifier != getpid() && !$0.isTerminated })
{
  exit(0)
}
if !defaults.bool(forKey: "acceptedV2") {
  guard agent.configure(first: true) else { exit(0) }
} else {
  do { runtime.set(try discover(Options.saved)) } catch {
    agent.diagnostic = error.localizedDescription
  }
}
app.setActivationPolicy(.accessory)
app.delegate = agent
app.run()
