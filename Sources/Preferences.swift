import Cocoa
import ServiceManagement

final class NetworkForm: NSView {
  let client = NSPopUpButton()
  let port = NSTextField(), address = NSTextField(), socket = NSTextField(), yaml = NSTextField()
  init(_ options: Options) {
    super.init(frame: NSRect(x: 0, y: 0, width: 390, height: 190))
    client.addItems(withTitles: ["自动识别", "Clash Verge Rev", "Clash Party（实验性）", "其他 Mihomo（Unix）"])
    client.selectItem(at: options.client)
    let labels = ["客户端", "混合端口", "TUN 地址", "控制套接字", "运行配置"]
    for (i, view) in ([client, port, address, socket, yaml] as [NSView]).enumerated() {
      let y = 158 - i * 36
      let label = NSTextField(labelWithString: labels[i])
      label.frame = NSRect(x: 0, y: y + 4, width: 85, height: 21)
      view.frame = NSRect(x: 86, y: y, width: 300, height: 26)
      addSubview(label)
      addSubview(view)
    }
    for (field, value, hint) in [
      (port, options.port, "留空自动识别"), (address, options.address, "留空自动识别"),
      (socket, options.socket, "可选 · 本地 .sock 路径"), (yaml, options.yaml, "可选 · 运行中的 YAML 文件路径"),
    ] {
      field.stringValue = value
      field.placeholderString = hint
      field.lineBreakMode = .byTruncatingMiddle
    }
  }
  required init?(coder: NSCoder) { fatalError() }
  var options: Options {
    func text(_ field: NSTextField) -> String {
      field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return Options(
      client: client.indexOfSelectedItem, port: text(port), address: text(address),
      socket: text(socket), yaml: text(yaml))
  }
}
func notice(_ title: String, _ description: String) {
  let a = NSAlert()
  a.messageText = title
  a.informativeText = description
  NSApp.activate(ignoringOtherApps: true)
  a.runModal()
}
func versionParts(_ text: String) -> [Int]? {
  let s = text.hasPrefix("v") ? String(text.dropFirst()) : text
  let parts = s.split(separator: ".", omittingEmptySubsequences: false)
  guard parts.count == 3,
    parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } })
  else { return nil }
  let numbers = parts.compactMap { Int($0) }
  return numbers.count == 3 ? numbers : nil
}
func latestVersion() throws -> String {
  let url = "https://github.com/Vv1ci/AIWatch/releases/"
  let headers = readCommand("/usr/bin/curl", ["-qfsSI", "--max-time", "10", url + "latest"])
  let prefix = url + "tag/"
  for line in headers.components(separatedBy: .newlines)
  where line.lowercased().hasPrefix("location:") {
    let location = line.dropFirst(9).trimmingCharacters(in: .whitespaces)
    guard location.hasPrefix(prefix) else { continue }
    let tag = String(location.dropFirst(prefix.count))
    if versionParts(tag) != nil { return tag }
  }
  throw SetupError("无法获取 GitHub 正式版本。请检查网络或稍后再试。")
}
extension Guard {
  func updateLoginTitle() {
    let state = SMAppService.mainApp.status
    loginItem.title = state == .requiresApproval ? "登录时启动（等待系统批准）" : "登录时启动"
    loginItem.state = state == .enabled ? .on : .off
  }
  @objc func toggleLogin() {
    let service = SMAppService.mainApp
    if service.status == .requiresApproval {
      SMAppService.openSystemSettingsLoginItems()
      return
    }
    do {
      if service.status == .enabled {
        try service.unregister()
      } else {
        guard
          Bundle.main.bundlePath.hasPrefix("/Applications/")
            || Bundle.main.bundlePath.hasPrefix(NSHomeDirectory() + "/Applications/")
        else {
          notice("请先安装 AIWatch", "拖入应用程序文件夹，从那里打开再启用登录启动。")
          return
        }
        try service.register()
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
      }
    } catch { notice("macOS 未完成登录项设置", "请在系统设置 → 通用 → 登录项中手动管理 AIWatch。") }
    updateLoginTitle()
  }
  @objc func checkUpdates() {
    let local =
      Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.0"
    DispatchQueue.global().async {
      let result = Result { try latestVersion() }
      DispatchQueue.main.async {
        switch result {
        case .failure(let e): notice("检查更新失败", e.localizedDescription)
        case .success(let tag):
          guard let installed = versionParts(local), let current = versionParts(tag),
            installed.lexicographicallyPrecedes(current)
          else {
            notice("已是最新版本", "当前安装 v" + local + "，GitHub 最新正式版 " + tag)
            return
          }
          let a = NSAlert()
          a.messageText = "发现新版本 " + tag
          a.informativeText = "当前版本 v" + local + "。请从 GitHub 下载并核对校验值，退出 AIWatch 后替换旧版。"
          a.addButton(withTitle: "查看发布页")
          a.addButton(withTitle: "稍后")
          NSApp.activate(ignoringOtherApps: true)
          if a.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(
              URL(string: "https://github.com/Vv1ci/AIWatch/releases/latest")!)
          }
        }
      }
    }
  }
  @objc func connectionSettings() { _ = configure(first: false) }
  func configure(first: Bool) -> Bool {
    var chosen = Options.saved
    let picker = RegionPicker(region, cityIndex)
    var advanced = !first
    var message = ""
    while true {
      let a = NSAlert()
      a.messageText = advanced ? "连接与高级设置" : "设置 AIWatch · 选择可信地区"
      a.informativeText =
        (message.isEmpty ? "" : message + "\n\n")
        + (advanced
          ? "一般无需填写。端口与地址留空即可跟随内核。只选择自己信任的本机服务，切勿填写订阅链接或密钥。自定义路径须成对填写。"
          : "先打开 Clash 的全局模式和 TUN。AIWatch 将识别端口与虚拟网卡，并核对地区。启用后会访问 Cloudflare、调整本机代理运行规则，必要时暂停两个客户端。")
      let form = NetworkForm(chosen)
      a.accessoryView = advanced ? form : picker
      a.addButton(withTitle: advanced ? "检测设置" : "自动检测")
      a.addButton(withTitle: advanced ? "恢复自动识别" : "高级设置…")
      a.addButton(withTitle: first ? "退出" : "取消")
      NSApp.activate(ignoringOtherApps: true)
      let response = a.runModal()
      if response == .alertThirdButtonReturn { return false }
      if response == .alertSecondButtonReturn {
        if advanced { chosen = Options() }
        advanced = true
        message = ""
        continue
      }
      if advanced { chosen = form.options }
      do {
        let pair = try discover(chosen)
        if first && advanced {
          advanced = false
          message = pair.summary
          continue
        }
        if !first, let old = runtime.current,
          old.endpoint.socket != pair.endpoint.socket || old.endpoint.yaml != pair.endpoint.yaml
        {
          if let oldRules = try? Clash(endpoint: old.endpoint).rules(),
            Clash(endpoint: old.endpoint).enabled(oldRules)
          {
            throw SetupError("旧内核仍在拦截。请先恢复自动保护并等待放行，再切换客户端。")
          }
        }
        let confirm = NSAlert()
        confirm.messageText = "连接检查通过"
        confirm.informativeText =
          pair.summary + "\n启动时区 · "
          + targetZone(
            countries[picker.country.indexOfSelectedItem], picker.city.indexOfSelectedItem)
          + "\n启用后将核对实际出口。若不匹配，两个客户端会被限制联网。"
        confirm.addButton(withTitle: first ? "启用保护" : "保存并复核")
        confirm.addButton(withTitle: "返回")
        if confirm.runModal() != .alertFirstButtonReturn {
          message = ""
          continue
        }
        defaults.set(try JSONEncoder().encode(chosen), forKey: "options02")
        runtime.set(pair)
        diagnostic = nil
        if first {
          region = countries[picker.country.indexOfSelectedItem]
          cityIndex = picker.city.indexOfSelectedItem
          defaults.set(region, forKey: "region")
          defaults.set(americanZones[cityIndex], forKey: "usZone")
          defaults.set(true, forKey: "acceptedV2")
        } else {
          retry()
        }
        return true
      } catch { message = error.localizedDescription }
    }
  }
}
