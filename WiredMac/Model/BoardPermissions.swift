/// What somebody can do on a board. The server decides in this order.
struct BoardPermissions: Equatable {
	var canRead: Bool
	var canStartTopics: Bool
	var canReply: Bool

	/// `accounts` has the account and then its group, `has` tells their rights, and `postsNews` whether they have this privilege.
	init(access: [AccountID: Board.Access], isClosed: Bool, isNews: Bool, accounts: [AccountID], has: (Right) -> Bool, postsNews: Bool) {
		let isManager = has(.manageBoards)

		func allows(_ value: KeyPath<Board.Access, Bool?>, _ right: Right) -> Bool {
			isManager || accounts.lazy.compactMap { access[$0]?[keyPath: value] }.first ?? (!isClosed && has(right))
		}

		// Everybody can read the news, and only the privilege lets somebody post them.
		canRead = isNews || allows(\.canRead, .readBoards)
		canStartTopics = isNews ? postsNews : canRead && allows(\.canStartTopics, .startTopics)
		canReply = canRead && allows(\.canReply, .writeReplies)
	}
}
