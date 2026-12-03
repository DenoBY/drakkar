import AppKit
import DrakkarModel
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Workspace settings: the .drakkar folder")
struct WorkspaceSettingsDrakkarFolderTests {
    private static let scripts = ["lib.sh", "serve.sh", "setup.sh", "teardown.sh"]
    private static let untracked = DrakkarFolderFiles(scripts: scripts, hasFiles: true, isTracked: false)
    private static let tracked = DrakkarFolderFiles(
        scripts: scripts,
        hasFiles: true,
        isTracked: true,
        isConfigTracked: true
    )

    @Test("The scripts row shows while Drakkar keeps .drakkar/workspace/ out of git: this Mac or Kept local, untracked")
    func carries() {
        #expect(WorkspaceSettingsForm.carries(Self.untracked, isFromRepository: false, sharing: .committed))
        #expect(WorkspaceSettingsForm.carries(Self.untracked, isFromRepository: true, sharing: .keptLocal))
        #expect(!WorkspaceSettingsForm.carries(Self.untracked, isFromRepository: true, sharing: .committed))
        #expect(!WorkspaceSettingsForm.carries(Self.tracked, isFromRepository: false, sharing: .committed))
        let unknown = DrakkarFolderFiles(scripts: Self.scripts, hasFiles: true, isTracked: nil)
        #expect(!WorkspaceSettingsForm.carries(unknown, isFromRepository: false, sharing: .committed))
        #expect(!WorkspaceSettingsForm.carries(DrakkarFolderFiles(), isFromRepository: false, sharing: .committed))
    }

    @Test("The line under Stored in, as drawn for each case")
    func storedInLine() {
        func line(_ fromFile: Bool, _ sharing: WorkspaceFileSharing, _ folder: DrakkarFolderFiles) -> String {
            WorkspaceSettingsForm.storedInLine(isFromRepository: fromFile, sharing: sharing, folder: folder)
        }
        #expect(line(false, .committed, Self.untracked) == "Only you see these settings.")
        #expect(
            line(false, .committed, Self.tracked)
                == "Only you see these settings; the scripts in .drakkar/workspace/ are in git."
        )
        #expect(
            line(true, .committed, Self.untracked)
                == "In .drakkar/workspace/workspace.json — commit it and the scripts in .drakkar/workspace/ to share."
        )
        #expect(
            line(true, .keptLocal, Self.untracked)
                == "In .drakkar/workspace/workspace.json; all of .drakkar/workspace/ is kept out of git."
        )
        #expect(line(true, .committed, Self.tracked) == "In .drakkar/workspace/workspace.json — commit it to share.")
        #expect(line(true, .keptLocal, Self.tracked) == "In .drakkar/workspace/workspace.json — commit it to share.")
        let onlyFile = DrakkarFolderFiles(hasFiles: true, isTracked: false)
        #expect(line(true, .committed, onlyFile) == "In .drakkar/workspace/workspace.json — commit it to share.")
    }

    @Test("The line under Stored in for a project of a folder of several and for the folder without git")
    func storedInLineInFolder() {
        func line(
            _ fromFile: Bool,
            _ sharing: WorkspaceFileSharing,
            _ folder: DrakkarFolderFiles,
            _ place: WorkspaceSettingsPlace,
            _ name: String
        ) -> String {
            WorkspaceSettingsForm.storedInLine(
                isFromRepository: fromFile,
                sharing: sharing,
                folder: folder,
                name: name,
                place: place
            )
        }
        let member = WorkspaceSettingsPlace.member(folder: "xyz")
        #expect(
            line(true, .committed, Self.tracked, member, "xyz-backend")
                == "In xyz-backend/.drakkar/workspace/workspace.json — commit it in xyz-backend."
        )
        let onlyFile = DrakkarFolderFiles(hasFiles: true, isTracked: false)
        #expect(
            line(true, .committed, onlyFile, member, "xyz-backend")
                == "In xyz-backend/.drakkar/workspace/workspace.json — commit it in xyz-backend."
        )
        #expect(
            line(true, .keptLocal, Self.untracked, member, "xyz-backend")
                == "In xyz-backend/.drakkar/workspace/workspace.json; all of .drakkar/workspace/ is kept out of git."
        )
        #expect(line(false, .committed, Self.untracked, member, "xyz-backend") == "Only you see these settings.")
        let noGit = DrakkarFolderFiles(hasFiles: true, isTracked: nil, hasConfig: true)
        #expect(
            line(true, .committed, noGit, .folder, "xyz")
                == "In xyz/.drakkar/workspace/workspace.json — travels with the folder, not in git."
        )
        #expect(
            line(false, .committed, DrakkarFolderFiles(isTracked: nil), .folder, "xyz")
                == "Only you see these settings."
        )
        #expect(
            WorkspaceSettingsForm.folderCopyNote("xyz")
                == "Other files of xyz are linked into each workspace as they are. Copy: made once, edits stay. "
                + "Sync: edits come back on Merge."
        )
    }

    @Test("Kept local's note says why it is greyed out while git tracks .drakkar/workspace/")
    func footnote() {
        #expect(
            WorkspaceSettingsForm.sharingFootnote(Self.untracked)
                == "Kept local keeps all of .drakkar/workspace/ out of git (.git/info/exclude)."
        )
        #expect(
            WorkspaceSettingsForm.sharingFootnote(Self.tracked)
                == "Git already tracks files in .drakkar/workspace/, so it can’t be kept local."
        )
    }

    @Test("Move settings to the project? says what each choice does")
    func moveToProject() {
        #expect(
            WorkspaceSettingsForm.moveToProjectNote(.committed, scripts: 4)
                == "Git sees all of .drakkar/workspace/: commit workspace.json and the 4 scripts to share them."
        )
        #expect(
            WorkspaceSettingsForm.moveToProjectNote(.committed, scripts: 1)
                == "Git sees all of .drakkar/workspace/: commit workspace.json and the script to share them."
        )
        #expect(
            WorkspaceSettingsForm.moveToProjectNote(.keptLocal, scripts: 4)
                == "All of .drakkar/workspace/ stays out of git, on this Mac only."
        )
        let body = MoveToProjectBody(scripts: Self.scripts)
        #expect(body.sharing == .committed)
        #expect(MoveToProjectBody(scripts: Self.scripts, sharing: .keptLocal).sharing == .keptLocal)
        #expect(body.height(forWidth: WorkspaceSettingsMetrics.moveWidth) > 4 * MoveToProjectMetrics.rowHeight)
    }

    @Test("Move settings back to this Mac? says what becomes of the scripts")
    func moveBack() {
        #expect(
            WorkspaceSettingsForm.moveBackLines(Self.untracked)
                == ["The 4 scripts in .drakkar/workspace/ stay on this Mac; Drakkar keeps them out of git again."]
        )
        #expect(
            WorkspaceSettingsForm.moveBackLines(Self.tracked) == [
                "The 4 scripts in .drakkar/workspace/ are in git and stay there: Drakkar doesn’t delete them.",
                "The deleted file shows in Review as a change to commit.",
            ]
        )
        let one = DrakkarFolderFiles(scripts: ["setup.sh"], hasFiles: true, isTracked: false)
        #expect(
            WorkspaceSettingsForm.moveBackLines(one)
                == ["The script in .drakkar/workspace/ stays on this Mac; Drakkar keeps it out of git again."]
        )
        #expect(WorkspaceSettingsForm.moveBackLines(DrakkarFolderFiles(hasFiles: true)).isEmpty)
    }
}
