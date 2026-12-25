import AVKit
import XCTest

@testable import Runner

class RunnerTests: XCTestCase {

  func testPlayKeepsTheChosenSpeedInTheSystemPlayer() throws {
    guard #available(iOS 16.0, *) else { throw XCTSkip("Needs AVPlayer.defaultRate") }
    for rate: Float in [0.25, 1, 1.5, 1.75, 2.5] {
      let controller = MiruShinAVPlayerViewController()
      let player = AVPlayer()
      controller.player = player

      controller.selectRate(rate)
      player.play()

      XCTAssertEqual(player.defaultRate, rate)
      XCTAssertEqual(player.rate, rate)
      XCTAssertEqual(controller.selectedSpeed?.rate, rate)
      XCTAssertEqual(controller.speeds.filter { $0.rate == rate }.count, 1)
    }
  }
}
