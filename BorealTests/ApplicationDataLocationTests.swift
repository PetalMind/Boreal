import Foundation
import Testing
@testable import Boreal

struct ApplicationDataLocationSpaceTests {
    @Test func movingRequiresRoomForTheDataAndAReserve() {
        let gibibyte: Int64 = 1_073_741_824
        #expect(ApplicationDataLocation.hasEnoughSpace(required: gibibyte, available: 2 * gibibyte))
        #expect(!ApplicationDataLocation.hasEnoughSpace(required: gibibyte, available: 2 * gibibyte - 1))
        #expect(!ApplicationDataLocation.hasEnoughSpace(required: 100 * gibibyte, available: 104 * gibibyte))
    }
}
