/// A form of the machine screens, which comes up in a card over the window the user works in.
package enum MachineCardForm {
    case connectServer(ConnectServerModel)
    /// The setup of a server, or the card of one of its tasks.
    case setup(MachineSetupOpening)
    case move(MoveWorkspaceModel)
    case addTo(AddToMachineModel)
    case removeFrom(RemoveFromMachineModel)
    /// Open folder on a server, or the picker of a folder or a file of one server.
    case remoteFolder(RemoteFolderModel)
}

/// A card of the machine screens up over a window.
@MainActor
package protocol MachineCardShown: AnyObject {
    /// Takes the card down.
    func close()
}
