// Runs all tests, or those whose class is given as an argument.

import Foundation
import XCTest

let suite: XCTestSuite

if CommandLine.arguments.count > 1 {
	suite = XCTestSuite(name: "Selected tests")

	for name in CommandLine.arguments.dropFirst() {
		suite.addTest(XCTestSuite(forTestCaseWithName: name))
	}
} else {
	suite = .default
}

suite.run()
try? FileManager.default.removeItem(at: ServerTestCase.commonFolder)

guard let run = suite.testRun, run.executionCount > 0, run.hasSucceeded else { exit(1) }
