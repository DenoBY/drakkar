/// `drakkar.json` markers as the app before the host wrote them, by name: the current form, one from before ports,
/// those the `worktree-create` hook writes and `plutil` rewrites, and a project of a workspace of several repositories
/// made before blocks of its own, all of version 1; and each after every change of a marker, written in this version: a
/// marker no change touches stays as it is.
enum MarkerSamples {
    static let originals: [String: String] = [
        "current": #"""
        {
          "base" : "main",
          "branch" : "feature/login",
          "cameBackFromTrash" : false,
          "createdBy" : "agent",
          "groupID" : "6B8D7E2A-1C3F-4E5A-9B7C-2D1E0F3A4B5C",
          "groupPortBase" : 41000,
          "groupPortCount" : 30,
          "id" : "1F2E3D4C-5B6A-4798-8A7B-6C5D4E3F2A1B",
          "name" : "ws-3",
          "paneID" : "pane-7",
          "parent" : "/Users/me/.drakkar/worktrees/app-1/ws-1",
          "parentBranch" : "feature/base",
          "parentID" : "0A1B2C3D-4E5F-4061-8273-9A8B7C6D5E4F",
          "portBase" : 41010,
          "portCount" : 10,
          "projectRoot" : "/Users/me/src/app",
          "sessionID" : "sess-1",
          "task" : "Fix the login \"bug\" — привет / é",
          "version" : 1
        }
        """#,
        "beforePorts": #"""
        {
          "base" : "HEAD",
          "branch" : "ws-1",
          "id" : "2A3B4C5D-6E7F-4081-92A3-B4C5D6E7F809",
          "name" : "ws-1",
          "projectRoot" : "/Users/me/src/app",
          "version" : 1
        }
        """#,
        "hook": #"""
        {
          "agentName" : "agent-a1b2",
          "base" : "0123456789abcdef0123456789abcdef01234567",
          "branch" : "worktree-agent-a1b2",
          "createdBy" : "subagent",
          "groupID" : "6B8D7E2A-1C3F-4E5A-9B7C-2D1E0F3A4B5C",
          "id" : "3B4C5D6E-7F80-4192-A3B4-C5D6E7F8091A",
          "instance" : "/Users/me/Library/Application Support/Drakkar",
          "name" : "agent-a1b2",
          "paneID" : "pane-2",
          "parent" : "/Users/me/src/app",
          "projectRoot" : "/Users/me/src/app",
          "sessionID" : "sess-9",
          "version" : 1
        }

        """#,
        "plutil":
            #"{"agentName":"agent-c3","base":"main","branch":"worktree-agent-c3","createdBy":"subagent","id":"4C5D6E7F-8091-42A3-B4C5-D6E7F8091A2B","name":"agent-c3","paneID":"pane-3","parent":"\/Users\/me\/src\/app","projectRoot":"\/Users\/me\/src\/app","sessionID":"sess-3","version":1,"extra":{"kept":[1,true,null]}}"#,
        "sharedGroupTen": #"""
        {
          "base" : "main",
          "branch" : "ws-2",
          "createdBy" : "user",
          "groupID" : "6B8D7E2A-1C3F-4E5A-9B7C-2D1E0F3A4B5C",
          "id" : "5D6E7F80-91A2-43B4-C5D6-E7F8091A2B3C",
          "name" : "ws-2",
          "portBase" : 41020,
          "portCount" : 10,
          "projectRoot" : "/Users/me/src/folder/web",
          "version" : 1
        }
        """#,
    ]

    /// Each original after a change, by `<original>.<change>`.
    static let changed: [String: String] = [
        "current.ports": #"""
        {
          "base" : "main",
          "branch" : "feature/login",
          "cameBackFromTrash" : false,
          "createdBy" : "agent",
          "groupID" : "6B8D7E2A-1C3F-4E5A-9B7C-2D1E0F3A4B5C",
          "groupPortBase" : 41000,
          "groupPortCount" : 30,
          "id" : "1F2E3D4C-5B6A-4798-8A7B-6C5D4E3F2A1B",
          "name" : "ws-3",
          "paneID" : "pane-7",
          "parent" : "/Users/me/.drakkar/worktrees/app-1/ws-1",
          "parentBranch" : "feature/base",
          "parentID" : "0A1B2C3D-4E5F-4061-8273-9A8B7C6D5E4F",
          "portBase" : 41100,
          "portCount" : 10,
          "projectRoot" : "/Users/me/src/app",
          "sessionID" : "sess-1",
          "task" : "Fix the login \"bug\" — привет / é",
          "version" : 2
        }
        """#,
        "current.branch": #"""
        {
          "base" : "main",
          "branch" : "feature/renamed",
          "cameBackFromTrash" : false,
          "createdBy" : "agent",
          "groupID" : "6B8D7E2A-1C3F-4E5A-9B7C-2D1E0F3A4B5C",
          "groupPortBase" : 41000,
          "groupPortCount" : 30,
          "id" : "1F2E3D4C-5B6A-4798-8A7B-6C5D4E3F2A1B",
          "name" : "ws-3",
          "paneID" : "pane-7",
          "parent" : "/Users/me/.drakkar/worktrees/app-1/ws-1",
          "parentBranch" : "feature/base",
          "parentID" : "0A1B2C3D-4E5F-4061-8273-9A8B7C6D5E4F",
          "portBase" : 41010,
          "portCount" : 10,
          "projectRoot" : "/Users/me/src/app",
          "sessionID" : "sess-1",
          "task" : "Fix the login \"bug\" — привет / é",
          "version" : 2
        }
        """#,
        "current.standIn": #"""
        {
          "base" : "main",
          "branch" : "feature/login",
          "cameBackFromTrash" : false,
          "createdBy" : "agent",
          "groupID" : "6B8D7E2A-1C3F-4E5A-9B7C-2D1E0F3A4B5C",
          "groupPortBase" : 41000,
          "groupPortCount" : 30,
          "id" : "1F2E3D4C-5B6A-4798-8A7B-6C5D4E3F2A1B",
          "name" : "ws-3",
          "paneID" : "pane-7",
          "parent" : "/Users/me/.drakkar/worktrees/app-1/ws-1",
          "parentBranch" : "feature/base",
          "parentID" : "0A1B2C3D-4E5F-4061-8273-9A8B7C6D5E4F",
          "portBase" : 41010,
          "portCount" : 10,
          "projectRoot" : "/Users/me/src/app",
          "sessionID" : "sess-1",
          "standIn" : {
            "pane" : "pane-new",
            "session" : "sess-new"
          },
          "task" : "Fix the login \"bug\" — привет / é",
          "version" : 2
        }
        """#,
        "current.group": #"""
        {
          "base" : "main",
          "branch" : "feature/login",
          "cameBackFromTrash" : false,
          "createdBy" : "agent",
          "groupPortBase" : 41000,
          "groupPortCount" : 30,
          "id" : "1F2E3D4C-5B6A-4798-8A7B-6C5D4E3F2A1B",
          "name" : "ws-3",
          "paneID" : "pane-7",
          "parent" : "/Users/me/.drakkar/worktrees/app-1/ws-1",
          "parentBranch" : "feature/base",
          "parentID" : "0A1B2C3D-4E5F-4061-8273-9A8B7C6D5E4F",
          "portBase" : 41010,
          "portCount" : 10,
          "projectRoot" : "/Users/me/src/app",
          "sessionID" : "sess-1",
          "task" : "Fix the login \"bug\" — привет / é",
          "version" : 2
        }
        """#,
        "current.cameBack": #"""
        {
          "base" : "main",
          "branch" : "feature/login",
          "cameBackFromTrash" : true,
          "createdBy" : "agent",
          "groupID" : "6B8D7E2A-1C3F-4E5A-9B7C-2D1E0F3A4B5C",
          "groupPortBase" : 41000,
          "groupPortCount" : 30,
          "id" : "1F2E3D4C-5B6A-4798-8A7B-6C5D4E3F2A1B",
          "name" : "ws-3",
          "paneID" : "pane-7",
          "parent" : "/Users/me/.drakkar/worktrees/app-1/ws-1",
          "parentBranch" : "feature/base",
          "parentID" : "0A1B2C3D-4E5F-4061-8273-9A8B7C6D5E4F",
          "portBase" : 41010,
          "portCount" : 10,
          "projectRoot" : "/Users/me/src/app",
          "sessionID" : "sess-1",
          "task" : "Fix the login \"bug\" — привет / é",
          "version" : 2
        }
        """#,
        "beforePorts.ports": #"""
        {
          "base" : "HEAD",
          "branch" : "ws-1",
          "cameBackFromTrash" : false,
          "createdBy" : "user",
          "id" : "2A3B4C5D-6E7F-4081-92A3-B4C5D6E7F809",
          "name" : "ws-1",
          "portBase" : 41100,
          "portCount" : 10,
          "projectRoot" : "/Users/me/src/app",
          "version" : 2
        }
        """#,
        "beforePorts.branch": #"""
        {
          "base" : "HEAD",
          "branch" : "feature/renamed",
          "cameBackFromTrash" : false,
          "createdBy" : "user",
          "id" : "2A3B4C5D-6E7F-4081-92A3-B4C5D6E7F809",
          "name" : "ws-1",
          "projectRoot" : "/Users/me/src/app",
          "version" : 2
        }
        """#,
        "beforePorts.standIn": #"""
        {
          "base" : "HEAD",
          "branch" : "ws-1",
          "cameBackFromTrash" : false,
          "createdBy" : "user",
          "id" : "2A3B4C5D-6E7F-4081-92A3-B4C5D6E7F809",
          "name" : "ws-1",
          "projectRoot" : "/Users/me/src/app",
          "standIn" : {
            "pane" : "pane-new",
            "session" : "sess-new"
          },
          "version" : 2
        }
        """#,
        "beforePorts.group": #"""
        {
          "base" : "HEAD",
          "branch" : "ws-1",
          "id" : "2A3B4C5D-6E7F-4081-92A3-B4C5D6E7F809",
          "name" : "ws-1",
          "projectRoot" : "/Users/me/src/app",
          "version" : 1
        }
        """#,
        "beforePorts.cameBack": #"""
        {
          "base" : "HEAD",
          "branch" : "ws-1",
          "cameBackFromTrash" : true,
          "createdBy" : "user",
          "id" : "2A3B4C5D-6E7F-4081-92A3-B4C5D6E7F809",
          "name" : "ws-1",
          "projectRoot" : "/Users/me/src/app",
          "version" : 2
        }
        """#,
        "hook.ports": #"""
        {
          "agentName" : "agent-a1b2",
          "base" : "0123456789abcdef0123456789abcdef01234567",
          "branch" : "worktree-agent-a1b2",
          "cameBackFromTrash" : false,
          "createdBy" : "subagent",
          "groupID" : "6B8D7E2A-1C3F-4E5A-9B7C-2D1E0F3A4B5C",
          "id" : "3B4C5D6E-7F80-4192-A3B4-C5D6E7F8091A",
          "instance" : "/Users/me/Library/Application Support/Drakkar",
          "name" : "agent-a1b2",
          "paneID" : "pane-2",
          "parent" : "/Users/me/src/app",
          "portBase" : 41100,
          "portCount" : 10,
          "projectRoot" : "/Users/me/src/app",
          "sessionID" : "sess-9",
          "version" : 2
        }
        """#,
        "hook.branch": #"""
        {
          "agentName" : "agent-a1b2",
          "base" : "0123456789abcdef0123456789abcdef01234567",
          "branch" : "worktree-agent-a1b2",
          "createdBy" : "subagent",
          "groupID" : "6B8D7E2A-1C3F-4E5A-9B7C-2D1E0F3A4B5C",
          "id" : "3B4C5D6E-7F80-4192-A3B4-C5D6E7F8091A",
          "instance" : "/Users/me/Library/Application Support/Drakkar",
          "name" : "agent-a1b2",
          "paneID" : "pane-2",
          "parent" : "/Users/me/src/app",
          "projectRoot" : "/Users/me/src/app",
          "sessionID" : "sess-9",
          "version" : 1
        }

        """#,
        "hook.standIn": #"""
        {
          "agentName" : "agent-a1b2",
          "base" : "0123456789abcdef0123456789abcdef01234567",
          "branch" : "worktree-agent-a1b2",
          "cameBackFromTrash" : false,
          "createdBy" : "subagent",
          "groupID" : "6B8D7E2A-1C3F-4E5A-9B7C-2D1E0F3A4B5C",
          "id" : "3B4C5D6E-7F80-4192-A3B4-C5D6E7F8091A",
          "instance" : "/Users/me/Library/Application Support/Drakkar",
          "name" : "agent-a1b2",
          "paneID" : "pane-2",
          "parent" : "/Users/me/src/app",
          "projectRoot" : "/Users/me/src/app",
          "sessionID" : "sess-9",
          "standIn" : {
            "pane" : "pane-new",
            "session" : "sess-new"
          },
          "version" : 2
        }
        """#,
        "hook.group": #"""
        {
          "agentName" : "agent-a1b2",
          "base" : "0123456789abcdef0123456789abcdef01234567",
          "branch" : "worktree-agent-a1b2",
          "cameBackFromTrash" : false,
          "createdBy" : "subagent",
          "id" : "3B4C5D6E-7F80-4192-A3B4-C5D6E7F8091A",
          "instance" : "/Users/me/Library/Application Support/Drakkar",
          "name" : "agent-a1b2",
          "paneID" : "pane-2",
          "parent" : "/Users/me/src/app",
          "projectRoot" : "/Users/me/src/app",
          "sessionID" : "sess-9",
          "version" : 2
        }
        """#,
        "hook.cameBack": #"""
        {
          "agentName" : "agent-a1b2",
          "base" : "0123456789abcdef0123456789abcdef01234567",
          "branch" : "worktree-agent-a1b2",
          "cameBackFromTrash" : true,
          "createdBy" : "subagent",
          "groupID" : "6B8D7E2A-1C3F-4E5A-9B7C-2D1E0F3A4B5C",
          "id" : "3B4C5D6E-7F80-4192-A3B4-C5D6E7F8091A",
          "instance" : "/Users/me/Library/Application Support/Drakkar",
          "name" : "agent-a1b2",
          "paneID" : "pane-2",
          "parent" : "/Users/me/src/app",
          "projectRoot" : "/Users/me/src/app",
          "sessionID" : "sess-9",
          "version" : 2
        }
        """#,
        "plutil.ports": #"""
        {
          "agentName" : "agent-c3",
          "base" : "main",
          "branch" : "worktree-agent-c3",
          "cameBackFromTrash" : false,
          "createdBy" : "subagent",
          "id" : "4C5D6E7F-8091-42A3-B4C5-D6E7F8091A2B",
          "name" : "agent-c3",
          "paneID" : "pane-3",
          "parent" : "/Users/me/src/app",
          "portBase" : 41100,
          "portCount" : 10,
          "projectRoot" : "/Users/me/src/app",
          "sessionID" : "sess-3",
          "version" : 2
        }
        """#,
        "plutil.branch": #"""
        {"agentName":"agent-c3","base":"main","branch":"worktree-agent-c3","createdBy":"subagent","id":"4C5D6E7F-8091-42A3-B4C5-D6E7F8091A2B","name":"agent-c3","paneID":"pane-3","parent":"\/Users\/me\/src\/app","projectRoot":"\/Users\/me\/src\/app","sessionID":"sess-3","version":1,"extra":{"kept":[1,true,null]}}
        """#,
        "plutil.standIn": #"""
        {
          "agentName" : "agent-c3",
          "base" : "main",
          "branch" : "worktree-agent-c3",
          "cameBackFromTrash" : false,
          "createdBy" : "subagent",
          "id" : "4C5D6E7F-8091-42A3-B4C5-D6E7F8091A2B",
          "name" : "agent-c3",
          "paneID" : "pane-3",
          "parent" : "/Users/me/src/app",
          "projectRoot" : "/Users/me/src/app",
          "sessionID" : "sess-3",
          "standIn" : {
            "pane" : "pane-new",
            "session" : "sess-new"
          },
          "version" : 2
        }
        """#,
        "plutil.group": #"""
        {"agentName":"agent-c3","base":"main","branch":"worktree-agent-c3","createdBy":"subagent","id":"4C5D6E7F-8091-42A3-B4C5-D6E7F8091A2B","name":"agent-c3","paneID":"pane-3","parent":"\/Users\/me\/src\/app","projectRoot":"\/Users\/me\/src\/app","sessionID":"sess-3","version":1,"extra":{"kept":[1,true,null]}}
        """#,
        "plutil.cameBack": #"""
        {
          "agentName" : "agent-c3",
          "base" : "main",
          "branch" : "worktree-agent-c3",
          "cameBackFromTrash" : true,
          "createdBy" : "subagent",
          "id" : "4C5D6E7F-8091-42A3-B4C5-D6E7F8091A2B",
          "name" : "agent-c3",
          "paneID" : "pane-3",
          "parent" : "/Users/me/src/app",
          "projectRoot" : "/Users/me/src/app",
          "sessionID" : "sess-3",
          "version" : 2
        }
        """#,
        "sharedGroupTen.ports": #"""
        {
          "base" : "main",
          "branch" : "ws-2",
          "cameBackFromTrash" : false,
          "createdBy" : "user",
          "groupID" : "6B8D7E2A-1C3F-4E5A-9B7C-2D1E0F3A4B5C",
          "id" : "5D6E7F80-91A2-43B4-C5D6-E7F8091A2B3C",
          "name" : "ws-2",
          "portBase" : 41100,
          "portCount" : 10,
          "projectRoot" : "/Users/me/src/folder/web",
          "version" : 2
        }
        """#,
        "sharedGroupTen.branch": #"""
        {
          "base" : "main",
          "branch" : "ws-2",
          "createdBy" : "user",
          "groupID" : "6B8D7E2A-1C3F-4E5A-9B7C-2D1E0F3A4B5C",
          "id" : "5D6E7F80-91A2-43B4-C5D6-E7F8091A2B3C",
          "name" : "ws-2",
          "portBase" : 41020,
          "portCount" : 10,
          "projectRoot" : "/Users/me/src/folder/web",
          "version" : 1
        }
        """#,
        "sharedGroupTen.standIn": #"""
        {
          "base" : "main",
          "branch" : "ws-2",
          "cameBackFromTrash" : false,
          "createdBy" : "user",
          "groupID" : "6B8D7E2A-1C3F-4E5A-9B7C-2D1E0F3A4B5C",
          "id" : "5D6E7F80-91A2-43B4-C5D6-E7F8091A2B3C",
          "name" : "ws-2",
          "portBase" : 41020,
          "portCount" : 10,
          "projectRoot" : "/Users/me/src/folder/web",
          "standIn" : {
            "pane" : "pane-new",
            "session" : "sess-new"
          },
          "version" : 2
        }
        """#,
        "sharedGroupTen.group": #"""
        {
          "base" : "main",
          "branch" : "ws-2",
          "cameBackFromTrash" : false,
          "createdBy" : "user",
          "id" : "5D6E7F80-91A2-43B4-C5D6-E7F8091A2B3C",
          "name" : "ws-2",
          "portBase" : 41020,
          "portCount" : 10,
          "projectRoot" : "/Users/me/src/folder/web",
          "version" : 2
        }
        """#,
        "sharedGroupTen.cameBack": #"""
        {
          "base" : "main",
          "branch" : "ws-2",
          "cameBackFromTrash" : true,
          "createdBy" : "user",
          "groupID" : "6B8D7E2A-1C3F-4E5A-9B7C-2D1E0F3A4B5C",
          "id" : "5D6E7F80-91A2-43B4-C5D6-E7F8091A2B3C",
          "name" : "ws-2",
          "portBase" : 41020,
          "portCount" : 10,
          "projectRoot" : "/Users/me/src/folder/web",
          "version" : 2
        }
        """#,
    ]

    /// A new marker of a project of a workspace of several repositories made by an agent, as the app wrote it.
    static let written = #"""
        {
          "base" : "main",
          "branch" : "feature/new",
          "cameBackFromTrash" : false,
          "createdBy" : "agent",
          "groupID" : "6B8D7E2A-1C3F-4E5A-9B7C-2D1E0F3A4B5C",
          "groupPortBase" : 41020,
          "groupPortCount" : 30,
          "id" : "6E7F8091-A2B3-44C5-D6E7-F8091A2B3C4D",
          "name" : "ws-4",
          "paneID" : "pane-4",
          "parent" : "/Users/me/.drakkar/worktrees/folder-1/ws-1/web",
          "parentBranch" : "ws-1",
          "parentID" : "7F8091A2-B3C4-45D6-E7F8-091A2B3C4D5E",
          "portBase" : 41030,
          "portCount" : 10,
          "projectRoot" : "/Users/me/src/folder/web",
          "sessionID" : "sess-4",
          "task" : "Do it",
          "version" : 2
        }
        """#
}
