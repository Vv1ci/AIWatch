// Isolated integration test. Build only with Tests/run.sh and the fixture controller.
import Foundation

struct TestSettings { let mixedPort = 7897 }
let settings = TestSettings()
func processes() -> [Int32: String] { [:] }
func readCommand(_ command: String, _ args: [String]) -> String {
  fatalError("unexpected subprocess")
}
let test = Clash(userHome: CommandLine.arguments[1])
precondition(test.socket == CommandLine.arguments[1] + "/fixture.sock")
try test.apply(block: true, ids: [])
let blocked = try test.rules()
precondition(test.enabled(blocked))
try test.apply(block: false, ids: [])
let after = try test.rules()
precondition(!test.enabled(after))
print("Isolated gate test passed")
