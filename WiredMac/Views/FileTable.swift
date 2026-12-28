import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A list of files that stays fast with many of them.
struct FileTable: NSViewRepresentable {
	/// The folder that takes drops and new files.
	struct Folder: Equatable {
		var path: String
		var kind: RemoteFile.Kind
	}

	struct Version: Equatable {
		var listing: UUID?
		/// What decides which of the files are shown.
		var kind = FileSearch.Kind.any
	}

	private static let columnSpacing = 10.0

	let files: [RemoteFile]
	/// Another one for other files.
	let version: Version
	var columns: [FileOrder.Column] = [.name]
	@Binding var order: FileOrder
	let selection: Set<String>
	let select: (Set<String>) -> Void
	let actions: FileActions
	/// The files that get a mark.
	var newPaths: Set<String> = []
	/// `nil` for the results of a search.
	var folder: Folder?
	/// Called with the direction when an arrow key leads to the next or previous column.
	var moveFocus: ((_ forward: Bool) -> Void)?
	/// Whether the keys belong to this table.
	var hasFocus = false
	var didFocus: () -> Void = {}

	func makeCoordinator() -> Coordinator {
		Coordinator(self)
	}

	func makeNSView(context: Context) -> NSScrollView {
		let table = FileTableView()
		let scrollView = NSScrollView()

		table.coordinator = context.coordinator
		table.style = .inset
		table.rowHeight = 32
		table.allowsMultipleSelection = true
		table.allowsColumnReordering = false
		table.columnAutoresizingStyle = columns.count > 1 ? .noColumnAutoresizing : .firstColumnOnlyAutoresizingStyle
		table.intercellSpacing.width = Self.columnSpacing
		table.dataSource = context.coordinator
		table.delegate = context.coordinator
		table.target = context.coordinator
		table.doubleAction = #selector(Coordinator.open)
		table.registerForDraggedTypes([.fileURL, .wiredFile])
		table.setDraggingSourceOperationMask(.copy, forLocal: false)
		table.setDraggingSourceOperationMask(.move, forLocal: true)
		table.setAccessibilityLabel(label)

		if columns.count == 1 {
			table.headerView = nil
		}

		for column in columns {
			table.addTableColumn(column.makeTableColumn())
		}

		let menu = NSMenu()

		menu.delegate = context.coordinator
		table.menu = menu
		context.coordinator.table = table

		scrollView.documentView = table
		scrollView.hasVerticalScroller = true
		scrollView.hasHorizontalScroller = columns.count > 1
		scrollView.autohidesScrollers = true

		return scrollView
	}

	private var label: String {
		guard let folder else { return String(localized: "Results") }

		return folder.path == RemotePath.root ? String(localized: "Files") : RemotePath.name(of: folder.path).printableLine
	}

	func updateNSView(_ view: NSScrollView, context: Context) {
		context.coordinator.update(self)
	}

	// MARK: - Coordinator

	@MainActor
	final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
		private(set) var parent: FileTable
		weak var table: FileTableView?
		private var files: [RemoteFile] = []
		private var shownVersion: Version?
		private var selectedPaths: Set<String> = []
		private var shownOrder: FileOrder?
		private var markedPaths: Set<String> = []
		/// Whether the selection changes because the model has changed.
		private var isUpdating = false
		private var hadFocus = false

		init(_ parent: FileTable) {
			self.parent = parent
		}

		func update(_ parent: FileTable) {
			self.parent = parent

			guard let table else { return }

			isUpdating = true
			defer { isUpdating = false }

			let isReloaded = shownVersion != parent.version

			if isReloaded || shownOrder != parent.order {
				files = parent.order.sort(parent.files)
				shownVersion = parent.version
				shownOrder = parent.order
				table.reloadData()
				table.sortDescriptors = [NSSortDescriptor(key: parent.order.column.rawValue, ascending: parent.order.isAscending)]
			}

			if markedPaths != parent.newPaths {
				markedPaths = parent.newPaths
				table.reloadData(forRowIndexes: IndexSet(files.indices), columnIndexes: IndexSet(table.tableColumns.indices))
			}

			let rows = IndexSet(files.indices.filter { parent.selection.contains(files[$0].path) })
			let paths = Set(rows.map { files[$0].path })
			// Other files may have moved the selected ones, which is no reason to leave the place in the list.
			let isOnlyMoved = isReloaded && paths.isSubset(of: selectedPaths)

			selectedPaths = paths

			if rows != table.selectedRowIndexes {
				table.selectRowIndexes(rows, byExtendingSelection: false)

				if !isOnlyMoved, let row = rows.first {
					table.scrollRowToVisible(row)
				}
			}

			// Only when it changes, because later the user may be typing somewhere else.
			if parent.hasFocus, !hadFocus, !NSApp.isMovingThroughList {
				// The table is not in the window yet if it is new.
				Task { table.window?.makeFirstResponder(table) }
			}

			hadFocus = parent.hasFocus
		}

		var selectedFiles: [RemoteFile] {
			table?.selectedRowIndexes.map { files[$0] } ?? []
		}

		@objc func open() {
			guard let row = table?.clickedRow, files.indices.contains(row) else { return }

			parent.actions.open(files[row])
		}

		// MARK: Columns

		private var settings: Settings { parent.actions.model.settings }

		/// The list of files and that of results have widths of their own.
		private func widthKey(_ column: FileOrder.Column) -> String {
			"\(parent.folder == nil ? "search" : "files").\(column.rawValue)"
		}

		func wantedWidth(of column: FileOrder.Column) -> Double {
			settings.widths[widthKey(column)] ?? column.usualWidth
		}

		/// Remembers a width that the user has chosen. The names always get what is left, so that all columns stay visible.
		func tableViewColumnDidResize(_ notification: Notification) {
			guard let table, table.isFitted, table.tableColumns.count > 1,
				let tableColumn = notification.userInfo?["NSTableColumn"] as? NSTableColumn,
				let oldWidth = notification.userInfo?["NSOldWidth"] as? Double else { return }

			let columns = table.tableColumns.filter { !$0.isHidden }
			// The divider beside the names moves the start of the next column.
			let isName = tableColumn === columns.first

			guard let changed = isName ? columns.dropFirst().first : tableColumn,
				let column = FileOrder.Column(rawValue: changed.identifier.rawValue) else { return }

			let width = isName ? wantedWidth(of: column) + oldWidth - tableColumn.width : tableColumn.width

			settings.widths[widthKey(column)] = max(width, column.minimumWidth)
			table.fitColumnsSoon()
		}

		func openSelection() {
			if let file = selectedFiles.first, selectedFiles.count == 1 {
				parent.actions.open(file)
			}
		}

		// MARK: Rows

		func numberOfRows(in table: NSTableView) -> Int {
			files.count
		}

		func tableView(_ table: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
			guard let column = tableColumn.flatMap({ FileOrder.Column(rawValue: $0.identifier.rawValue) }) else { return nil }

			let identifier = NSUserInterfaceItemIdentifier(column.rawValue)
			let cell = table.makeView(withIdentifier: identifier, owner: nil) as? FileCell ?? FileCell(column, showsArrow: parent.columns.count == 1)

			cell.identifier = identifier
			cell.show(files[row], isNew: markedPaths.contains(files[row].path))

			return cell
		}

		func tableView(_ table: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
			tableColumn?.identifier.rawValue == FileOrder.Column.name.rawValue ? files[row].name : nil
		}

		func tableViewSelectionDidChange(_ notification: Notification) {
			if !isUpdating {
				parent.select(Set(selectedFiles.map(\.path)))
			}
		}

		func tableView(_ table: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
			guard !isUpdating, let descriptor = table.sortDescriptors.first,
				let column = descriptor.key.flatMap(FileOrder.Column.init) else { return }

			parent.order = FileOrder(column: column, isAscending: descriptor.ascending)
		}

		// MARK: Menu

		func menuNeedsUpdate(_ menu: NSMenu) {
			let row = table?.clickedRow ?? -1
			let selected = selectedFiles
			let clicked = files.indices.contains(row) ? [files[row]] : []
			let files = clicked.isEmpty || selected.contains(clicked[0]) ? (clicked.isEmpty ? [] : selected) : clicked

			menu.removeAllItems()
			menu.autoenablesItems = false

			for section in parent.actions.menu(for: files, isSearch: parent.folder == nil) {
				if menu.numberOfItems > 0 {
					menu.addItem(.separator())
				}

				for item in section {
					menu.addItem(ActionMenuItem(item.title, isEnabled: item.isEnabled, action: item.perform))
				}
			}
		}

		// MARK: Dragging

		func tableView(_ table: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
			parent.actions.dragItem(for: files[row])
		}

		func tableView(_ table: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
			proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
			guard let (target, targetRow) = dropTarget(row, operation) else { return [] }

			table.setDropRow(targetRow, dropOperation: .on)

			return parent.actions.dropOperation(for: info.draggingPasteboard, to: target.path, kind: target.kind)
		}

		func tableView(_ table: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
			dropOperation operation: NSTableView.DropOperation) -> Bool {
			guard let (target, _) = dropTarget(row, operation) else { return false }

			return parent.actions.drop(info.draggingPasteboard, to: target.path, kind: target.kind)
		}

		/// The folder in a row, or the one whose files are shown.
		private func dropTarget(_ row: Int, _ operation: NSTableView.DropOperation) -> (folder: Folder, row: Int)? {
			if operation == .on, files.indices.contains(row), files[row].isFolder {
				return (Folder(path: files[row].path, kind: files[row].kind), row)
			}

			return parent.folder.map { ($0, -1) }
		}
	}
}

/// Handles the keys that a table doesn't know.
final class FileTableView: NSTableView {
	fileprivate weak var coordinator: FileTable.Coordinator?
	private var isFitting = false
	/// The width of the visible part for which the columns were fitted.
	private var fittedWidth: CGFloat = 0

	/// Whether the columns have their widths, so that only the user changes them. The system does it at other times.
	var isFitted: Bool {
		!isFitting && fittedWidth == enclosingScrollView?.contentSize.width
	}

	override func viewWillMove(toWindow window: NSWindow?) {
		fittedWidth = 0
		super.viewWillMove(toWindow: window)
	}

	override func layout() {
		super.layout()
		fitColumns()
	}

	override func resize(withOldSuperviewSize oldSize: NSSize) {
		super.resize(withOldSuperviewSize: oldSize)
		fitColumns()
	}

	/// Gives the columns the widths that the user wants, as far as there is room for them.
	private func fitColumns() {
		guard let coordinator, let width = enclosingScrollView?.contentSize.width, width > 0, width != fittedWidth else { return }

		fittedWidth = width
		isFitting = true
		defer { isFitting = false }

		guard tableColumns.count > 1 else { return sizeToFit() }

		let columns = tableColumns.compactMap { FileOrder.Column(rawValue: $0.identifier.rawValue) }
		// What the style adds at both sides.
		let margin = rect(ofColumn: 0).maxX - tableColumns[0].width - intercellSpacing.width
		let widths = FileOrder.Column.widths(of: columns, wanted: coordinator.wantedWidth, room: width - 2 * margin,
			spacing: intercellSpacing.width)

		for (column, tableColumn) in zip(columns, tableColumns) {
			tableColumn.isHidden = widths[column] == nil
			tableColumn.width = widths[column] ?? tableColumn.width
		}
	}

	/// Fits the columns when the user has let go of the divider.
	func fitColumnsSoon() {
		NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(fitColumnsAgain), object: nil)
		perform(#selector(fitColumnsAgain), with: nil, afterDelay: 0, inModes: [.default])
	}

	@objc private func fitColumnsAgain() {
		fittedWidth = 0
		fitColumns()
	}

	override func becomeFirstResponder() -> Bool {
		let hasFocus = super.becomeFirstResponder()

		if hasFocus {
			coordinator?.parent.didFocus()
		}

		return hasFocus
	}

	override func keyDown(with event: NSEvent) {
		guard let coordinator else { return super.keyDown(with: event) }

		let actions = coordinator.parent.actions
		let isCommand = event.modifierFlags.contains(.command)

		switch event.specialKey {
		case .downArrow where isCommand, .carriageReturn, .enter:
			coordinator.openSelection()
		case .upArrow where isCommand && coordinator.parent.folder != nil:
			actions.session.files.goUp()
		case .rightArrow where coordinator.parent.moveFocus != nil:
			coordinator.parent.moveFocus?(true)
		case .leftArrow where coordinator.parent.moveFocus != nil:
			coordinator.parent.moveFocus?(false)
		case nil where event.charactersIgnoringModifiers == " ":
			actions.preview(coordinator.selectedFiles)
		case nil where event.charactersIgnoringModifiers == "\u{1B}":
			deselectAll(nil)
		default:
			super.keyDown(with: event)
		}
	}

	@objc func copy(_ sender: Any?) {
		if let coordinator, !coordinator.selectedFiles.isEmpty {
			coordinator.parent.actions.copyNames(of: coordinator.selectedFiles)
		}
	}
}

private final class FileCell: NSTableCellView {
	private let column: FileOrder.Column
	private let arrow = NSImageView()
	private let mark = NSImageView()
	private let showsArrow: Bool

	init(_ column: FileOrder.Column, showsArrow: Bool) {
		self.column = column
		self.showsArrow = showsArrow
		super.init(frame: .zero)

		let label = NSTextField(labelWithString: "")
		let stack = NSStackView(views: [label])

		label.lineBreakMode = column == .name ? .byTruncatingMiddle : .byTruncatingTail
		label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		textField = label

		if column == .name {
			let icon = NSImageView()

			icon.imageScaling = .scaleProportionallyUpOrDown
			icon.cell?.setAccessibilityElement(false)
			icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
			icon.heightAnchor.constraint(equalToConstant: 22).isActive = true
			imageView = icon
			stack.insertArrangedSubview(icon, at: 0)
			label.setContentHuggingPriority(.init(1), for: .horizontal)
			mark.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
			mark.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 6, weight: .regular)
			mark.contentTintColor = .controlAccentColor
			mark.cell?.setAccessibilityElement(false)
			mark.toolTip = String(localized: "New since your last visit")
			mark.isHidden = true
			stack.addArrangedSubview(mark)
			stack.setHuggingPriority(.init(1), for: .horizontal)
		} else {
			label.textColor = .secondaryLabelColor
		}

		if column == .size {
			label.alignment = .right
			label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
			label.setContentHuggingPriority(.init(1), for: .horizontal)
		}

		if showsArrow {
			arrow.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
			arrow.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
			arrow.contentTintColor = .tertiaryLabelColor
			arrow.cell?.setAccessibilityElement(false)
			stack.addArrangedSubview(arrow)
		}

		stack.spacing = 7
		stack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(stack)

		NSLayoutConstraint.activate([
			stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
			stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
			stack.centerYAnchor.constraint(equalTo: centerYAnchor),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not supported")
	}

	func show(_ file: RemoteFile, isNew: Bool) {
		textField?.stringValue = column.text(of: file)
		toolTip = column == .name || column == .location ? textField?.stringValue : nil
		imageView?.image = .icon(for: file.kind, path: file.path)
		// Without the column for it, only the picture tells the kind.
		let details = [showsArrow && file.isFolder ? file.kindDescription : nil, column == .name && isNew ? String(localized: "New") : nil].compactMap(\.self)

		textField?.setAccessibilityLabel(details.isEmpty ? nil : ([file.name] + details).joinedPhrases)
		mark.isHidden = !isNew
		arrow.isHidden = !file.isFolder
	}
}

extension FileOrder.Column {
	/// Wide enough for usual values in all languages.
	var minimumWidth: Double {
		switch self {
		case .name, .location: 120
		case .kind: 70
		case .created, .modified: 130
		case .size: 72
		}
	}

	var usualWidth: Double {
		switch self {
		case .name: 200
		case .location: 220
		case .kind: 140
		case .created, .modified: 170
		case .size: 90
		}
	}

	/// The widths of columns that fill the room. The names get what is left. If there is too little of it, the others
	/// shrink, and at last some are left out.
	static func widths(of columns: [Self], wanted: (Self) -> Double, room: Double, spacing: Double) -> [Self: Double] {
		var others = columns.filter { $0 != .name }

		/// What is left when all columns have their minimum.
		func rest() -> Double {
			let minimum = others.map(\.minimumWidth).reduce(Self.name.minimumWidth, +)

			return room - spacing * Double(others.count + 1) - minimum
		}

		// The icon also tells the kind.
		for column in [Self.kind, .created, .modified] where rest() < 0 {
			others.removeAll { $0 == column }
		}

		let rest = max(rest(), 0)
		let extras = others.map { max(wanted($0) - $0.minimumWidth, 0) }
		let extra = extras.reduce(0, +)
		let part = extra > rest ? rest / extra : 1
		var widths = [Self.name: Self.name.minimumWidth + rest - extra * part]

		for (column, extra) in zip(others, extras) {
			widths[column] = column.minimumWidth + extra * part
		}

		return widths
	}

	@MainActor
	func makeTableColumn() -> NSTableColumn {
		let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(rawValue))

		column.title = title
		column.headerToolTip = title
		column.sortDescriptorPrototype = NSSortDescriptor(key: rawValue, ascending: true)
		// The names of a column without others can be narrow.
		column.minWidth = self == .name ? 40 : minimumWidth
		column.width = usualWidth

		if self == .size {
			column.headerCell.alignment = .right
		}

		return column
	}

	fileprivate var title: String {
		switch self {
		case .name: String(localized: "Name")
		case .location: String(localized: "Where")
		case .kind: String(localized: "Kind")
		case .created: String(localized: "Created")
		case .modified: String(localized: "Modified")
		case .size: String(localized: "Size")
		}
	}

	fileprivate func text(of file: RemoteFile) -> String {
		switch self {
		case .name: file.name
		case .location: RemotePath.location(of: file.path)
		case .kind: file.kindDescription
		case .created: file.created?.relativeDescription ?? ""
		case .modified: file.modified?.relativeDescription ?? ""
		case .size: file.sizeDescription
		}
	}
}

extension RemotePath {
	/// The folder of a file as it is shown, "Audio › Field Recordings". It is empty for the root.
	static func location(of path: String) -> String {
		parent(of: path).split(separator: "/").map { String($0).printableLine }.joined(separator: " › ")
	}
}
