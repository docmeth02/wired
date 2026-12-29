/// How a line that belongs to a block is indented and marked.
struct BlockLook: Hashable {
	private static let marks = ["•", "◦", "▪", "▫"]
	private static let itemIndent = 20.0
	private static let quoteIndent = 14.0

	/// How far the line is indented, and where its mark and the bar beside a quotation are.
	private(set) var indent = 0.0
	private(set) var markIndent = 0.0
	private(set) var barIndent: Double?
	/// The bullet or number in front of the first line of an item.
	private(set) var mark: String?
	private(set) var isFixedWidth = false
	/// Whether the line above belongs to the same quotation or text of fixed width.
	private(set) var isContinued = false
	/// Tells apart lines that look the same, since each of them is drawn by itself.
	private let position: Int

	init?(_ line: FormattedText.Line) {
		guard !line.isPlain else { return nil }

		position = line.range.lowerBound
		isFixedWidth = line.pre != nil
		isContinued = (line.quote ?? line.pre).map { $0.lowerBound < line.range.lowerBound } == true

		var depth = 0

		switch line.item?.kind {
		case .item(let itemDepth):
			depth = itemDepth
			mark = line.isFirstOfItem ? Self.marks[depth - 1] : nil
		case .number(let itemDepth):
			depth = itemDepth
			mark = line.isFirstOfItem ? "\(line.number)." : nil
		default: break
		}

		let itemIndent = Double(depth) * Self.itemIndent

		if let quote = line.quote {
			let isInItem = line.item.map { $0.range != quote && $0.range.clamped(to: quote) == quote } == true

			barIndent = isInItem ? itemIndent : 0
			indent = itemIndent + Self.quoteIndent
			markIndent = indent - (isInItem ? Self.quoteIndent : 0) - Self.itemIndent
		} else {
			indent = itemIndent + (isFixedWidth ? 6 : 0)
			markIndent = indent - Self.itemIndent
		}
	}
}
