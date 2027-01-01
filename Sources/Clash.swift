import Darwin
import Foundation

enum GateError: Error { case unavailable, incompatible }
typealias Object = [String: Any]

struct Clash {
  let socket: String
  let configuration: URL
  let pattern: String
  init(userHome: String = NSHomeDirectory(), endpoint: Endpoint? = runtime.current?.endpoint) {
    socket = endpoint?.socket ?? "/var/run/clash-verge-service/users/\(getuid())/verge-mihomo.sock"
    configuration =
      endpoint.map { URL(fileURLWithPath: $0.yaml) }
      ?? URL(fileURLWithPath: userHome).appendingPathComponent(
        "Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/clash-verge.yaml")
    // Escape regex and YAML delimiters without embedding a build-machine path.
    let escaped = userHome.unicodeScalars.map { scalar -> String in
      if scalar.isASCII
        && !"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/_-".unicodeScalars
          .contains(scalar)
      {
        return String(format: "\\x%02x", scalar.value)
      }
      return String(scalar)
    }.joined()
    pattern = "^(" + escaped + ")?/Applications/(Gemini|Claude)[.]app/Contents/"
  }

  // Send configuration only to the local Unix socket, never on the command line.
  @discardableResult
  func api(_ endpoint: String, _ method: String = "GET", _ body: Object? = nil) throws -> Object {
    let p = Process()
    let out = Pipe()
    let input = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
    var args = [
      "-qfs", "--max-time", "4", "--noproxy", "*", "--unix-socket", socket,
      "http://localhost/" + endpoint, "-X", method,
    ]
    let data = try body.map { try JSONSerialization.data(withJSONObject: $0) }
    if data != nil {
      args += ["-H", "Content-Type: application/json", "--data-binary", "@-"]
      p.standardInput = input
    }
    p.arguments = args
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    try p.run()
    if let data = data {
      do {
        try input.fileHandleForWriting.write(contentsOf: data)
        try input.fileHandleForWriting.close()
      } catch {
        p.terminate()
        throw error
      }
    }
    let response = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw GateError.unavailable }
    if response.isEmpty { return [:] }
    guard let obj = try JSONSerialization.jsonObject(with: response) as? Object else {
      throw GateError.incompatible
    }
    return obj
  }

  func owns(_ r: [Object]) -> Bool {
    r.count >= 2 && r[0]["type"] as? String == "ProcessPathRegex"
      && r[0]["payload"] as? String == pattern && r[0]["proxy"] as? String == "REJECT"
      && r[1]["type"] as? String == "Match" && r[1]["proxy"] as? String == "GLOBAL"
  }
  func rules() throws -> [Object] {
    guard let list = try api("rules")["rules"] as? [Object] else { throw GateError.incompatible }
    return Array(list.prefix(2))
  }
  func enabled(_ r: [Object]) -> Bool {
    owns(r) && r.allSatisfy { ($0["extra"] as? Object)?["disabled"] as? Bool == false }
  }
  func supported(_ c: Object) -> Bool {
    (c["tun"] as? Object)?["enable"] as? Bool == true
      && c["mixed-port"] as? Int == Int(settings.mixedPort)
  }
  func overlay(_ text: String) throws -> String {
    var source = text.replacingOccurrences(of: "\r\n", with: "\n")
    guard scalar("mode", source)?.lowercased() == "global",
      let mode = source.range(of: "(?m)^mode:[^\n]*", options: .regularExpression)
    else { throw GateError.incompatible }
    source.replaceSubrange(mode, with: "mode: rule")
    source = source.replacingOccurrences(
      of: "(?m)^find-process-mode:[^\n]*\n", with: "", options: .regularExpression)
    guard let key = source.range(of: "(?m)^rules:[ \t]*\n", options: .regularExpression) else {
      throw GateError.incompatible
    }
    let tail = source[key.upperBound...]
    guard
      let line = tail.split(separator: "\n").first(where: {
        !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#")
          && !$0.trimmingCharacters(in: .whitespaces).isEmpty
      }),
      line.trimmingCharacters(in: .whitespaces).hasPrefix("-")
    else { throw GateError.incompatible }
    let indent = String(line.prefix(while: { $0 == " " }))
    source.replaceSubrange(
      key,
      with: "find-process-mode: always\nrules:\n" + indent + "- 'PROCESS-PATH-REGEX," + pattern
        + ",REJECT'\n" + indent + "- MATCH,GLOBAL\n")
    return source
  }
  func install(repair: Bool = false) throws {
    let c = try api("configs")
    guard supported(c), let selected = try api("proxies/GLOBAL")["now"] as? String,
      !["DIRECT", "REJECT"].contains(selected)
    else { throw GateError.incompatible }
    let source = try String(contentsOf: configuration, encoding: .utf8)
    if repair {
      guard c["mode"] as? String == "rule", try enabled(rules()), c["ipv6"] as? Bool == true,
        source.contains("\nipv6: true\n"),
        ((c["tun"] as? Object)?["inet6-address"] as? [String] ?? []).isEmpty
      else { throw GateError.incompatible }
    } else if c["mode"] as? String != "global" {
      throw GateError.incompatible
    }
    try api("configs?force=false", "PUT", ["payload": try overlay(source)])
    guard try enabled(rules()) else { throw GateError.incompatible }
    if try api("proxies/GLOBAL")["now"] as? String != selected {
      try api("proxies/GLOBAL", "PUT", ["name": selected])
      guard try api("proxies/GLOBAL")["now"] as? String == selected else {
        throw GateError.incompatible
      }
    }
  }
  func matches(_ path: String) -> Bool {
    path.range(of: pattern, options: .regularExpression) != nil
  }
  func sockets(_ ids: [Int32]) -> Set<String> {
    let targets = Set(ids).intersection(processes().keys)
    if targets.isEmpty { return [] }
    let text = readCommand(
      "/usr/sbin/lsof",
      ["-nP", "-a", "-p", targets.map { String($0) }.joined(separator: ","), "-i", "-F", "Pn"])
    var proto = ""
    var result = Set<String>()
    for line in text.split(separator: "\n") {
      if line.first == "P" { proto = line.dropFirst().lowercased() }
      if line.first == "n" {
        let pair = line.dropFirst().components(separatedBy: "->")
        if pair.count == 2, let port = pair[1].split(separator: ":").last {
          result.insert(
            proto + "|"
              + pair[0].replacingOccurrences(of: "[", with: "").replacingOccurrences(
                of: "]", with: "") + "|" + port)
        }
      }
    }
    return result
  }
  func drain(_ ids: [Int32]) throws {
    var known: Set<String>?
    for item in try api("connections")["connections"] as? [Object] ?? [] {
      guard let m = item["metadata"] as? Object, let id = item["id"] as? String,
        UUID(uuidString: id) != nil
      else { continue }
      let path = m["processPath"] as? String ?? ""
      if path.isEmpty {
        if known == nil { known = sockets(ids) }
        func field(_ key: String) -> String { String(describing: m[key] ?? "") }
        let key =
          field("network") + "|" + field("sourceIP") + ":" + field("sourcePort") + "|"
          + field("destinationPort")
        if known?.contains(key) != true { continue }
      } else if !matches(path) {
        continue
      }
      try api("connections/" + id, "DELETE")
    }
  }
  func apply(block: Bool, ids: [Int32]) throws {
    var r = try rules()
    if !owns(r) {
      if !block { return }
      try install()
      r = try rules()
    }
    guard owns(r) else { throw GateError.incompatible }
    let c = try api("configs")
    let mode = c["mode"] as? String
    if block {
      guard supported(c), mode == "global" || (mode == "rule" && enabled(r)) else {
        throw GateError.incompatible
      }
      if !enabled(r) { try api("rules/disable", "PATCH", ["0": false, "1": false]) }
      if mode == "global" {
        try api("configs", "PATCH", ["mode": "rule", "find-process-mode": "always"])
      }
      let current = try api("configs")
      guard supported(current), current["mode"] as? String == "rule", try enabled(rules()) else {
        throw GateError.incompatible
      }
      try drain(ids)
    } else if enabled(r) {
      if mode == "rule" {
        try api("configs", "PATCH", ["mode": "global"])
        guard try api("configs")["mode"] as? String == "global" else {
          throw GateError.incompatible
        }
      }
      guard try owns(rules()) else { throw GateError.incompatible }
      try api("rules/disable", "PATCH", ["0": true, "1": true])
    }
  }
}
