@testable import PippinLib
import XCTest

final class LocalTimesTests: XCTestCase {
    private let newYork = TimeZone(identifier: "America/New_York")!

    func testInstantsAreShownInLocalTimeWithTheirOffset() {
        let json = #"{"a":"2030-01-07T01:30:00Z","b":"2030-07-07T01:30:00.123Z","c":["2030-01-08T20:00:00Z"]}"#
        XCTAssertEqual(
            LocalTimes.rewrite(json, zone: newYork),
            #"{"a":"2030-01-06T20:30:00-05:00","b":"2030-07-06T21:30:00-04:00","c":["2030-01-08T15:00:00-05:00"]}"#
        )
        XCTAssertEqual(parseCalendarDate("2030-01-06T20:30:00-05:00"), parseCalendarDate("2030-01-07T01:30:00Z"), "either form can be passed back")
    }

    func testNothingElseIsTouched() {
        for json in [
            #"{"t":"at 2030-01-07T01:30:00Z"}"#, #"{"t":"say \"2030-01-07T01:30:00Z\""}"#, #"{"t":"2030-01-07"}"#, #"{"t":"Z"}"#,
            #"{"t":"2030-01-07T01:30:00+02:00"}"#, #"{"t":"2030-99-99T01:30:00Z"}"#, #"{"t":"JAZZ"}"#, #"{"t":"2030-01-07T01:30:00 Z"}"#, "",
        ] {
            XCTAssertEqual(LocalTimes.rewrite(json, zone: newYork), json, json)
        }
    }
}
