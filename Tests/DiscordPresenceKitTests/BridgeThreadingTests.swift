import XCTest
import DiscordCXXBridge

/// Updates, callbacks and shutdown from several threads at once, against
/// the real SDK. Before every SDK call ran on one queue this crashed with a
/// bad access. The application ID is well-formed but belongs to no app, so
/// nothing shows in Discord.
final class BridgeThreadingTests: XCTestCase {
    func testConcurrentUseAndShutdown() {
        for round in 0..<40 {
            let bridge = DiscordSDKBridge()
            try? bridge.initialize(withApplicationID: "10000000000000001")
            let group = DispatchGroup()
            for worker in 0..<6 {
                group.enter()
                DispatchQueue.global().async {
                    for i in 0..<60 {
                        if worker == 0 { bridge.runCallbacks() }
                        else {
                            _ = try? bridge.updatePresence(
                                withDetails: "d\(i)", state: "s", startTimestamp: 1, endTimestamp: nil,
                                largeImageKey: "k", largeText: "t", smallImageKey: nil, smallText: nil,
                                button1Label: "Get", button1Url: "https://example.com",
                                button2Label: nil, button2Url: nil, activityType: 0, applicationName: nil)
                        }
                        if worker == 5 && i == 20 + round % 20 { bridge.shutdown() }
                    }
                    group.leave()
                }
            }
            XCTAssertEqual(group.wait(timeout: .now() + 30), .success)
        }
    }
}
