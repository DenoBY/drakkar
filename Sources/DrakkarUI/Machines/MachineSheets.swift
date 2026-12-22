import AppKit
import DrakkarState
import SwiftUI

/// The sheets of a project's machines a window opens, and what the connection hands over to fill them.
@MainActor
package final class MachineSheets {
    /// The machines `workspace` can move to: Move to › lists them, none hides it.
    package let moveTargets: (ProjectStore, WorkspaceModel) -> [MoveTarget]
    /// The Move sheet of `workspace` to the machine named.
    package let move: (ProjectStore, WorkspaceModel, String) -> MoveWorkspaceModel?
    /// The sheet of the move of the workspace at the path under way, which its row opens again; `nil` for none.
    package let runningMove: (URL) -> MoveWorkspaceModel?
    /// Open folder on a server…: the picker over the servers, on the one named first when given.
    package let openFolder: (_ machine: String?) -> RemoteFolderModel?

    package init(
        moveTargets: @escaping (ProjectStore, WorkspaceModel) -> [MoveTarget],
        move: @escaping (ProjectStore, WorkspaceModel, String) -> MoveWorkspaceModel?,
        runningMove: @escaping (URL) -> MoveWorkspaceModel?,
        openFolder: @escaping (_ machine: String?) -> RemoteFolderModel?
    ) {
        self.moveTargets = moveTargets
        self.move = move
        self.runningMove = runningMove
        self.openFolder = openFolder
    }

    /// Shows the move sheet of `model` over `window`; Cancel and Close take it down.
    package static func present(_ model: MoveWorkspaceModel, over window: NSWindow) {
        card(of: model).show(in: window)
    }

    /// The card of the move sheet of `model`, up once shown: Cancel and Close take it down.
    package static func card(of model: MoveWorkspaceModel) -> MachineCard {
        let card = MachineCard.move(model)
        model.card = card
        return card
    }

    /// Shows Add to <machine> of `model` over `window`.
    package static func present(_ model: AddToMachineModel, over window: NSWindow) {
        card(of: model).show(in: window)
    }

    /// The card of Add to <machine> of `model`: Cancel and Close take it down.
    package static func card(of model: AddToMachineModel) -> MachineCard {
        let card = MachineCard(width: AddToMachineMetrics.width) { AnyView(AddToMachineView(model: model)) }
        card.onCancel = { model.cancel() }
        model.card = card
        return card
    }

    /// Shows Remove from <machine> of `model` over `window`.
    package static func present(_ model: RemoveFromMachineModel, over window: NSWindow) {
        card(of: model).show(in: window)
    }

    /// The card of Remove from <machine> of `model`: Cancel and Remove take it down.
    package static func card(of model: RemoveFromMachineModel) -> MachineCard {
        let card = MachineCard(width: MachineMetrics.removeWidth) { AnyView(RemoveFromMachineView(model: model)) }
        card.onCancel = { model.onClose() }
        model.card = card
        return card
    }

    /// Shows Open folder on a server of `model` over `window`.
    package static func present(_ model: RemoteFolderModel, over window: NSWindow) {
        card(of: model).show(in: window)
    }

    /// The card of Open folder on a server of `model`: Cancel, Esc, Open and Choose take it down.
    package static func card(of model: RemoteFolderModel) -> MachineCard {
        let card = MachineCard(width: RemoteFolderMetrics.width) { AnyView(RemoteFolderView(model: model)) }
        card.onCancel = { model.onClose() }
        model.card = card
        return card
    }
}

extension MachineCard: MachineCardShown {
    /// The card of `form`, set up as the sheet's own `card(of:)` sets it up.
    package static func of(_ form: MachineCardForm) -> MachineCard {
        switch form {
        case .connectServer(let model): connectServer(model)
        case .setup(let opening): setup(opening)
        case .move(let model): MachineSheets.card(of: model)
        case .addTo(let model): MachineSheets.card(of: model)
        case .removeFrom(let model): MachineSheets.card(of: model)
        case .remoteFolder(let model): MachineSheets.card(of: model)
        }
    }
}
