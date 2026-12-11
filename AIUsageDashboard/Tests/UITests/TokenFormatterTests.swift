import XCTest

final class TokenFormatterTests: XCTestCase {
    func testMillionsDropDecimalsBeforeRoundingToOneHundred() {
        let cases: [(Int, String)] = [
            (99_994_999, "99.99M"),
            (99_995_000, "100M"),
            (99_999_999, "100M")
        ]
        for (tokens, expected) in cases {
            XCTAssertEqual(TokenFormatter.format(tokens), expected, "\(tokens) tokens")
        }
    }

    func testMillionsPromoteBeforeRoundingToOneThousand() {
        let cases: [(Int, String)] = [
            (999_499_999, "999M"),
            (999_500_000, "1.00B"),
            (999_949_999, "1.00B"),
            (999_950_000, "1.00B"),
            (1_000_000_000, "1.00B"),
            (1_250_000_000, "1.25B")
        ]
        for (tokens, expected) in cases {
            XCTAssertEqual(TokenFormatter.format(tokens), expected, "\(tokens) tokens")
        }
    }

    func testThousandsPromoteBeforeRoundingToOneThousand() {
        let cases: [(Int, String)] = [
            (999_499, "999K"),
            (999_500, "1.00M"),
            (999_950, "1.00M"),
            (1_000_000, "1.00M")
        ]
        for (tokens, expected) in cases {
            XCTAssertEqual(TokenFormatter.format(tokens), expected, "\(tokens) tokens")
        }
    }

    func testRolloversUseTheNewUnitsNormalPrecision() {
        let cases: [(Int, String)] = [
            (999_500, "1.00M"),
            (999_500_000, "1.00B"),
            (1_000_000, "1.00M"),
            (1_000_000_000, "1.00B")
        ]
        for (tokens, expected) in cases {
            XCTAssertEqual(TokenFormatter.format(tokens), expected, "\(tokens) tokens")
        }
    }

    func testOtherCountsKeepTheirExistingPrecision() {
        let cases: [(Int?, String)] = [
            (nil, "—"), (0, "0"), (999, "999"), (1_000, "1K"),
            (325_000, "325K"), (8_900_000, "8.90M"), (99_990_000, "99.99M"),
            (100_000_000, "100M"), (533_000_000, "533M"),
            (1_010_000_000, "1.01B"), (1_200_000_000, "1.20B"),
            (2_000_000_000, "2.00B"), (2_310_000_000, "2.31B")
        ]
        for (tokens, expected) in cases {
            XCTAssertEqual(TokenFormatter.format(tokens), expected, "\(String(describing: tokens)) tokens")
        }
    }
}
