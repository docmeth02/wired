extension Array where Element: Identifiable {
	/// The element with the same ID. A view may still read or change it once after it was removed.
	subscript(like element: Element) -> Element {
		get { first { $0.id == element.id } ?? element }
		set {
			if let index = firstIndex(where: { $0.id == element.id }) {
				self[index] = newValue
			}
		}
	}
}
