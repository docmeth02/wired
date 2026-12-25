import Foundation

/// The fields that save their text only when the user is done with them. The application may end before that.
@MainActor
final class UnfinishedEdits {
	private var actions: [UUID: () -> Void] = [:]

	func add(_ id: UUID, save: @escaping () -> Void) {
		actions[id] = save
	}

	func remove(_ id: UUID) {
		actions[id] = nil
	}

	func save() {
		actions.values.forEach { $0() }
	}
}
