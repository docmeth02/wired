import Foundation

// Before anything reads it: no test may come near the data folder and the job of the real server.
ServerAppTestCase.useFolder(ServerAppTestCase.commonFolder.appending(path: "Unused"))

let passed = runSelectedTests()

try? FileManager.default.removeItem(at: ServerAppTestCase.commonFolder)

guard passed else { exit(1) }
