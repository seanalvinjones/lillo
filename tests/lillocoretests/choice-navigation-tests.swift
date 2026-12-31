import Testing
@testable import LilloNative

struct ChoiceNavigationTests {
    @Test func twentyCyclesUseOnlyVisibleChoicesAndWrapExactlyOnce() {
        let all = [(1,"English"),(2,"French"),(3,"German"),(4,"Italian")]
        for _ in 0..<20 {
            var value: Int? = nil
            for expected in [1,2,3,4,1] {
                value = NativeChoiceNavigation.next(value, in: all, direction: 1)
                #expect(value == expected)
            }
            #expect(NativeChoiceNavigation.next(value, in: all, direction: -1) == 4)
            let filtered = NativeChoiceNavigation.filtered(all, query: "FREN")
            #expect(filtered.map(\.0) == [2])
            #expect(NativeChoiceNavigation.committable(1, in: filtered) == nil)
            #expect(NativeChoiceNavigation.next(1, in: filtered, direction: 1) == 2)
            #expect(NativeChoiceNavigation.committable(2, in: filtered) == 2)
            let empty = NativeChoiceNavigation.filtered(all, query: "no matches")
            #expect(NativeChoiceNavigation.next(2, in: empty, direction: 1) == nil)
            #expect(NativeChoiceNavigation.committable(2, in: empty) == nil)
        }
    }
}
