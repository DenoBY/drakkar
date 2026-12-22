import DrakkarModel
import DrakkarProtocol

extension ConnectionsStore {
    /// Adds a folder, empty or with a connection moved into it.
    ///
    /// - Parameters:
    ///   - name: The folder's name as typed; it is kept kebab-case.
    ///   - connection: A connection that moves into it, taking the folder into its name.
    ///   - whenRenamed: Runs as the list first holds the new names, before the automations that use them follow.
    /// - Returns: The new names.
    /// - Throws: `AutomationActionError.refused`, such as a name another folder has.
    @discardableResult
    package func addFolder(
        _ name: String,
        moving connection: String? = nil,
        whenRenamed: ([ConnectionRename]) -> Void = { _ in }
    ) async throws(AutomationActionError) -> [ConnectionRename] {
        try await relocate(whenRenamed: whenRenamed) { book async throws(HostError) in
            try await book.addFolder(name, moving: connection)
        }
    }

    /// Renames a folder; its connections take the new name.
    ///
    /// - Parameters:
    ///   - name: The folder.
    ///   - newName: Its new name as typed; it is kept kebab-case.
    ///   - whenRenamed: Runs as the list first holds the new names, before the automations that use them follow.
    /// - Returns: The connections' new names.
    /// - Throws: `AutomationActionError.refused`, such as a name another folder has.
    @discardableResult
    package func renameFolder(
        _ name: String,
        to newName: String,
        whenRenamed: ([ConnectionRename]) -> Void = { _ in }
    ) async throws(AutomationActionError) -> [ConnectionRename] {
        try await relocate(whenRenamed: whenRenamed) { book async throws(HostError) in
            try await book.renameFolder(name, to: newName)
        }
    }

    /// Deletes a folder; its connections stay, outside folders, under the names they have in it.
    ///
    /// - Parameters:
    ///   - name: The folder.
    ///   - whenRenamed: Runs as the list first holds the new names, before the automations that use them follow.
    /// - Returns: The connections' new names.
    /// - Throws: `AutomationActionError.refused`, such as when one of them would clash with another.
    @discardableResult
    package func deleteFolder(
        _ name: String,
        whenRenamed: ([ConnectionRename]) -> Void = { _ in }
    ) async throws(AutomationActionError) -> [ConnectionRename] {
        try await relocate(whenRenamed: whenRenamed) { book async throws(HostError) in
            try await book.deleteFolder(name)
        }
    }

    /// Moves a connection to the end of a folder, or with `nil` out of folders, last of those outside folders.
    ///
    /// - Parameters:
    ///   - connection: The connection.
    ///   - folder: The folder, `nil` for none.
    ///   - whenRenamed: Runs as the list first holds the new name, before the automations that use it follow.
    /// - Returns: Its new name.
    /// - Throws: `AutomationActionError.refused`, such as when the folder has a connection of its name.
    @discardableResult
    package func move(
        _ connection: String,
        to folder: String?,
        whenRenamed: ([ConnectionRename]) -> Void = { _ in }
    ) async throws(AutomationActionError) -> [ConnectionRename] {
        try await relocate(whenRenamed: whenRenamed) { book async throws(HostError) in
            try await book.file(connection, in: folder)
        }
    }

    /// Moves a connection or a folder to another place in the list.
    ///
    /// - Parameters:
    ///   - item: The connection or the folder.
    ///   - place: Where it goes; a folder only goes to the top level.
    ///   - whenRenamed: Runs as the list first holds a new name, before the automations that use it follow.
    /// - Returns: The connection's new name when it changed folder.
    /// - Throws: `AutomationActionError.refused`.
    @discardableResult
    package func move(
        _ item: ConnectionListItem,
        to place: ConnectionListPlace,
        whenRenamed: ([ConnectionRename]) -> Void = { _ in }
    ) async throws(AutomationActionError) -> [ConnectionRename] {
        try await relocate(whenRenamed: whenRenamed) { book async throws(HostError) in
            try await book.move(item, to: place)
        }
    }

    /// Runs a change that may give connections new names, the servers' syncs waiting for them, then makes what goes by
    /// a connection's name follow.
    func relocate(
        whenRenamed: ([ConnectionRename]) -> Void,
        _ change: (HostConnectionBook) async throws(HostError) -> [ConnectionRename]
    ) async throws(AutomationActionError) -> [ConnectionRename] {
        guard let book else { throw .noSuchAutomation }
        let renames: [ConnectionRename]
        app?.connectionsSync?.renamesStarting()
        do throws(HostError) {
            renames = try await change(book)
        } catch {
            app?.connectionsSync?.renamesEnded([])
            throw .refused(reason: ErrorText.of(error))
        }
        app?.connectionsSync?.renamesEnded(renames)
        await apply(renames) { whenRenamed(renames) }
        return renames
    }
}
