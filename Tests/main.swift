// Isolated integration test. Build only with Tests/run.sh and the fixture controller.
import Foundation

struct TestSettings { let mixedPort = 19081 }
let settings = TestSettings()
func processes() -> [Int32: String] { [:] }
func readCommand(_ command: String, _ args: [String]) -> String {
  fatalError("unexpected subprocess")
}
func portOpen(_ port: UInt16) -> Bool { port == 19081 }
func routeDevice(_ ip: String) -> String? { "utun8" }
func tunnelDevice(_ ip: String) -> String? { ip == "192.0.2.1" ? "utun8" : nil }
let root = CommandLine.arguments[1]
let pair = try discover(Options(client: 2), root: root)
precondition(
  pair.port == 19081 && pair.address == "192.0.2.1" && pair.endpoint.name == "Clash Party")
let test = Clash(userHome: root, endpoint: pair.endpoint)
let manual = try discover(
  Options(
    client: 3, port: "19081", address: "192.0.2.1", socket: test.socket,
    yaml: test.configuration.path), root: root)
precondition(manual.port == pair.port)
precondition((try? discover(Options(client: 2, port: "1234"), root: root)) == nil)
precondition((try? Options(port: "65536").validate()) == nil)
precondition((try? Options(address: "bad").validate()) == nil)
precondition(
  (try? Connection.resolve(["tun": ["enable": false]], options: Options(), endpoint: pair.endpoint))
    == nil)
print("Party discovery, custom path, nonstandard port, TUN and validation passed")
precondition(test.socket == CommandLine.arguments[1] + "/fixture.sock")
try test.apply(block: true, ids: [])
let blocked = try test.rules()
precondition(test.enabled(blocked))
try test.apply(block: false, ids: [])
let after = try test.rules()
precondition(!test.enabled(after))
print("Isolated gate test passed")
