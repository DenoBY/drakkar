import DrakkarCore
import DrakkarServices
import Foundation

extension FilesStore {
    func openLanguageServer(for document: EditorDocument) async {}

    func textChanged(_ document: EditorDocument) {}

    func languageServerSaved(_ document: EditorDocument) async {}

    func closeLanguageServer(of document: EditorDocument) async {}
}
