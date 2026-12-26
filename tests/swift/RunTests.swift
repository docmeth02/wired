import Foundation
import XCTest

/// Runs all tests, or those whose class is given as an argument, and tells whether they passed. The language is set
/// like that of any application, with -AppleLanguages and -AppleLocale.
func runSelectedTests() -> Bool {
	var names = Array(CommandLine.arguments.dropFirst())

	while names.first?.hasPrefix("-") == true {
		names.removeFirst(2)
	}

	let suite: XCTestSuite

	if names.isEmpty {
		suite = .default
	} else {
		suite = XCTestSuite(name: "Selected tests")

		for name in names {
			suite.addTest(XCTestSuite(forTestCaseWithName: name))
		}
	}

	suite.run()

	guard let run = suite.testRun else { return false }

	return run.executionCount > 0 && run.hasSucceeded
}
