// Runs all tests, or those whose class is given as an argument. The language is set like that of any application, with
// -AppleLanguages and -AppleLocale.

import Foundation
import XCTest

let suite: XCTestSuite

var names = Array(CommandLine.arguments.dropFirst())

while names.first?.hasPrefix("-") == true {
	names.removeFirst(2)
}

if names.isEmpty {
	suite = .default
} else {
	suite = XCTestSuite(name: "Selected tests")

	for name in names {
		suite.addTest(XCTestSuite(forTestCaseWithName: name))
	}
}

suite.run()
try? FileManager.default.removeItem(at: ServerTestCase.commonFolder)

guard let run = suite.testRun, run.executionCount > 0, run.hasSucceeded else { exit(1) }
