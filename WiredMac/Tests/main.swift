import Foundation

let passed = runSelectedTests()

try? FileManager.default.removeItem(at: ServerTestCase.commonFolder)

guard passed else { exit(1) }
