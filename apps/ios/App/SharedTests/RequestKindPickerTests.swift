import XCTest
@testable import SukavinaShared

/// "Loại đơn" sheet (as Android's RequestKindSelectorTest).
final class RequestKindPickerTests: XCTestCase {
    func testEveryKindAppearsExactlyOnceAcrossTheThreeGroups() {
        let groups = RequestFormKind.pickerGroups
        XCTAssertEqual(groups.map { $0.title }, ["Vắng mặt", "Giờ công", "Làm thêm"])
        XCTAssertTrue(groups.allSatisfy { $0.kinds.count == 3 })
        let kinds = groups.flatMap { $0.kinds }
        XCTAssertEqual(kinds.count, RequestFormKind.allCases.count)
        XCTAssertEqual(Set(kinds), Set(RequestFormKind.allCases))
    }

    func testEveryKindHasADescription() {
        for kind in RequestFormKind.allCases {
            XCTAssertFalse(kind.pickerDescription.trimmingCharacters(in: .whitespaces).isEmpty, kind.rawValue)
        }
    }

    func testOfferedGroupsKeepEveryOfferedKindAndDropEmptyGroups() {
        let all = RequestFormKind.offeredPickerGroups(RequestFormKind.allCases)
        XCTAssertEqual(all.map { $0.title }, ["Vắng mặt", "Giờ công", "Làm thêm"])
        XCTAssertEqual(all[0].kinds, [.leave, .business, .gate])
        XCTAssertEqual(all[1].kinds, [.late, .early, .attendance])
        XCTAssertEqual(all[2].kinds, [.overtime, .sunday, .night])

        // An older kind list without Làm chủ nhật / Làm ca đêm.
        let older = RequestFormKind.offeredPickerGroups([.leave, .late, .early, .overtime, .gate])
        XCTAssertEqual(older.map { $0.title }, ["Vắng mặt", "Giờ công", "Làm thêm"])
        XCTAssertEqual(older.flatMap { $0.kinds }, [.leave, .gate, .late, .early, .overtime])

        // No extra work at all: that group is dropped.
        let noExtra = RequestFormKind.offeredPickerGroups([.leave, .attendance])
        XCTAssertEqual(noExtra.map { $0.title }, ["Vắng mặt", "Giờ công"])
    }
}
