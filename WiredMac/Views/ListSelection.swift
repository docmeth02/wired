import SwiftUI

@MainActor
extension Binding where Value: Sendable {
	/// The selection of a list, which doesn't own the object that has it: on macOS 14, a split view keeps the selections of
	/// all lists that it has ever shown. The list has `none` selected when the object is gone.
	init<Owner: AnyObject & Sendable>(in owner: Owner, _ path: ReferenceWritableKeyPath<Owner, Value>, none: Value) {
		self.init(get: { [weak owner] in owner?[keyPath: path] ?? none }, set: { [weak owner] in owner?[keyPath: path] = $0 })
	}
}
