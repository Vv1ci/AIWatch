import Darwin
import Foundation

struct Options: Codable, Equatable {
  var client = 0
  var port = ""
  var address = ""
  var socket = ""
  var yaml = ""
  static var saved: Options {
    guard let data = UserDefaults.standard.data(forKey: "options02"),
      let value = try? JSONDecoder().decode(Options.self, from: data)
    else { return Options() }
    return value
  }
  func validate() throws {
    guard port.isEmpty || (UInt16(port) ?? 0) > 0 else {
      throw SetupError("混合端口应为 1 到 65535，或留空自动识别。")
    }
    guard address.isEmpty || validIP(address) else {
      throw SetupError("请填写 TUN 的 IPv4 地址，不含斜杠和掩码。")
    }
    guard socket.isEmpty == yaml.isEmpty else { throw SetupError("自定义内核需要同时选择本地控制套接字和运行配置。") }
    if client == 3 && socket.isEmpty { throw SetupError("自定义 Mihomo 需要填写 Unix 套接字及运行配置路径。") }
  }
}
struct SetupError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
func validIP(_ value: String) -> Bool {
  var address = in_addr()
  return inet_pton(AF_INET, value, &address) == 1 && address.s_addr != 0
    && address.s_addr != INADDR_NONE
}
struct Endpoint {
  let name: String
  let socket: String
  let yaml: String
  var trustedSocket: Bool {
    var st = stat()
    return lstat(socket, &st) == 0 && (st.st_mode & S_IFMT) == S_IFSOCK
      && (st.st_uid == 0 || st.st_uid == getuid())
  }
  static func candidates(_ options: Options, root: String = NSHomeDirectory()) -> [Endpoint] {
    func expand(_ text: String) -> String { (text as NSString).expandingTildeInPath }
    if !options.socket.isEmpty {
      return [Endpoint(name: "Mihomo", socket: expand(options.socket), yaml: expand(options.yaml))]
    }
    let support = root + "/Library/Application Support/"
    var all = [Endpoint]()
    if options.client == 0 || options.client == 1 {
      for path in [
        "/var/run/clash-verge-service/users/\(getuid())/verge-mihomo.sock",
        NSTemporaryDirectory() + "verge-mihomo.sock", "/tmp/verge-mihomo.sock",
      ] {
        all.append(
          Endpoint(
            name: "Clash Verge Rev", socket: path,
            yaml: support + "io.github.clash-verge-rev.clash-verge-rev/clash-verge.yaml"))
      }
    }
    if options.client == 0 || options.client == 2 {
      let fm = FileManager.default
      var sockets = ["/tmp/mihomo-party.sock", "/tmp/clash-party.sock"]
      for dir in ["/tmp/", NSTemporaryDirectory()] {
        for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? []
        where (f.hasPrefix("mihomo-party") || f.hasPrefix("clash-party")) && f.hasSuffix(".sock") {
          sockets.append(dir + f)
        }
      }
      for folder in ["mihomo-party", "clash-party", "Clash Party", "Mihomo Party"] {
        let directory = support + folder + "/work/"
        var files = [directory + "config.yaml"]
        for child in (try? fm.contentsOfDirectory(atPath: directory)) ?? [] {
          files.append(directory + child + "/config.yaml")
        }
        for file in files where fm.isReadableFile(atPath: file) {
          var paths = root == NSHomeDirectory() ? sockets : []
          if let text = try? String(contentsOfFile: file, encoding: .utf8),
            let path = scalar("external-controller-unix", text), path.hasPrefix("/")
          {
            paths.insert(path, at: 0)
          }
          for path in Set(paths) {
            all.append(Endpoint(name: "Clash Party", socket: path, yaml: file))
          }
        }
      }
    }
    return all
  }
}
func scalar(_ key: String, _ input: String) -> String? {
  guard let row = input.split(separator: "\n").first(where: { $0.hasPrefix(key + ":") }) else {
    return nil
  }
  return String(row.dropFirst(key.count + 1).prefix(while: { $0 != "#" })).trimmingCharacters(
    in: CharacterSet(charactersIn: " \"'\t\r"))
}
struct Connection {
  let endpoint: Endpoint
  let port: UInt16
  let address: String
  var summary: String { "\(endpoint.name) · 端口 \(port) · TUN \(address)" }
  static func resolve(_ c: Object, options: Options, endpoint: Endpoint) throws -> Connection {
    guard let tun = c["tun"] as? Object, tun["enable"] as? Bool == true else {
      throw SetupError("请在代理客户端开启虚拟网卡（TUN）。")
    }
    guard let n = c["mixed-port"] as? Int, let port = UInt16(exactly: n), port > 0 else {
      throw SetupError("内核没有启用混合代理端口。")
    }
    if !options.port.isEmpty && UInt16(options.port) != port {
      throw SetupError("端口与内核不符。当前为 \(port)，清空手动端口即可自动识别。")
    }
    let ips = (tun["inet4-address"] as? [String]) ?? []
    let device = tun["device"] as? String
    let inferred =
      ips.first?.components(separatedBy: "/").first ?? device.flatMap { interfaceIPv4($0) }
    guard let address = options.address.isEmpty ? inferred : options.address, validIP(address)
    else { throw SetupError("找不到 TUN 地址，请重启虚拟网卡或在高级设置中填写。") }
    if !options.address.isEmpty, let actual = inferred, actual != address {
      throw SetupError("TUN 地址与内核不符，请清空手动地址后重试。")
    }
    return Connection(endpoint: endpoint, port: port, address: address)
  }
}
final class RuntimeConfig {
  private let lock = NSLock()
  private var value: Connection?
  func set(_ new: Connection?) {
    lock.lock()
    defer { lock.unlock() }
    value = new
  }
  var current: Connection? {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}
let runtime = RuntimeConfig()
func interfaceIPv4(_ device: String) -> String? {
  guard device.hasPrefix("utun"), device.dropFirst(4).allSatisfy({ $0.isNumber }) else {
    return nil
  }
  let parts = readCommand("/sbin/ifconfig", [device]).split(whereSeparator: { $0.isWhitespace })
  guard let i = parts.firstIndex(of: "inet"), i + 1 < parts.count else { return nil }
  return String(parts[i + 1])
}
func discover(_ options: Options, allowOwned: Bool = true, root: String = NSHomeDirectory()) throws
  -> Connection
{
  try options.validate()
  let candidates = Endpoint.candidates(options, root: root).filter {
    $0.trustedSocket && FileManager.default.isReadableFile(atPath: $0.yaml)
  }
  guard !candidates.isEmpty else {
    throw SetupError("未找到本地控制套接字或运行配置。请启动 Clash、开启服务模式，或在高级设置指定路径。")
  }
  var found = [Connection]()
  var problem = SetupError("控制接口没有响应。请检查本机 Mihomo 服务及 Unix 接口权限。")
  for endpoint in candidates.prefix(40) {
    do {
      let ctl = Clash(endpoint: endpoint)
      let c = try ctl.api("configs")
      let pair = try Connection.resolve(c, options: options, endpoint: endpoint)
      let r = try ctl.rules()
      let owned = allowOwned && ctl.enabled(r)
      guard c["mode"] as? String == "global" || (owned && c["mode"] as? String == "rule") else {
        throw SetupError("请将代理模式切换为全局（Global）。")
      }
      guard let node = try ctl.api("proxies/GLOBAL")["now"] as? String,
        !["DIRECT", "REJECT", ""].contains(node)
      else { throw SetupError("请在 GLOBAL 中选择实际代理节点。") }
      let raw = try String(contentsOfFile: endpoint.yaml, encoding: .utf8)
      guard endpoint.yaml.hasSuffix(".yaml") || endpoint.yaml.hasSuffix(".yml") else {
        throw SetupError("请选择实际运行的 YAML 文件。")
      }
      if let filePort = scalar("mixed-port", raw), UInt16(filePort) != pair.port {
        throw SetupError("运行配置与内核端口不一致，请在 Clash 中重新加载当前配置。")
      }
      guard (try? ctl.overlay(raw)) != nil else {
        throw SetupError("配置需要顶层 mode: global 和分行的 rules 列表。请在代理客户端保存并重新加载全局配置。")
      }
      guard let dev = tunnelDevice(pair.address), routeDevice("1.1.1.1") == dev else {
        throw SetupError("TUN 未接管默认公网路径，请检查自动路由及其他 VPN。")
      }
      guard portOpen(pair.port) else { throw SetupError("本机端口 \(pair.port) 无响应，请检查混合代理监听。") }
      if !found.contains(where: {
        $0.endpoint.socket == endpoint.socket && $0.endpoint.yaml == endpoint.yaml
      }) {
        found.append(pair)
      }
    } catch let e as SetupError { problem = e } catch { continue }
  }
  guard let pair = found.first else { throw problem }
  guard found.count == 1 else { throw SetupError("找到多个可用内核或配置，请在高级设置中选择客户端或指定当前配置。") }
  return pair
}
