/// Files of the host's data as the app before it wrote them, and what it made of them after a change: the host
/// reads and writes the same.
enum StorageSamples {
    /// The project the samples are of, and the name its files go by.
    static let project = "/Users/dev/Projects/sundial"
    static let fileName = "2508b95286c21963.json"

    /// A backlog as the app writes it.
    static let backlog = #"""
        {
          "nextNumber" : 4,
          "root" : "/Users/dev/Projects/sundial",
          "tasks" : [
            {
              "body" : "",
              "commit" : "1234567",
              "createdAt" : 800000000,
              "doneAt" : 800000000,
              "link" : {
                "mainSession" : {
                  "paneID" : "11111111-2222-3333-4444-555555555555",
                  "sessionID" : "abc"
                }
              },
              "number" : 2,
              "projects" : [
                "web",
                "api"
              ],
              "status" : "done",
              "title" : "Show the Todo count"
            },
            {
              "body" : "`a.swift:12`",
              "createdAt" : 800000000,
              "label" : "bug",
              "link" : {
                "workspace" : {
                  "_0" : {
                    "branch" : "fix/git-log",
                    "path" : "/Users/dev/Projects/sundial/.worktrees/ws-1"
                  }
                }
              },
              "number" : 1,
              "projects" : [

              ],
              "status" : "inProgress",
              "title" : "Git log keeps the old branch"
            }
          ],
          "version" : 1
        }
        """#

    /// ``backlog`` after #4 was added and deleted again and #1 edited.
    static let backlogChanged = #"""
        {
          "nextNumber" : 5,
          "root" : "/Users/dev/Projects/sundial",
          "tasks" : [
            {
              "body" : "",
              "commit" : "1234567",
              "createdAt" : 800000000,
              "doneAt" : 800000000,
              "link" : {
                "mainSession" : {
                  "paneID" : "11111111-2222-3333-4444-555555555555",
                  "sessionID" : "abc"
                }
              },
              "number" : 2,
              "projects" : [
                "web",
                "api"
              ],
              "status" : "done",
              "title" : "Show the Todo count"
            },
            {
              "body" : "",
              "createdAt" : 800000000,
              "label" : "bug",
              "link" : {
                "workspace" : {
                  "_0" : {
                    "branch" : "fix/git-log",
                    "path" : "/Users/dev/Projects/sundial/.worktrees/ws-1"
                  }
                }
              },
              "number" : 1,
              "projects" : [

              ],
              "status" : "inProgress",
              "title" : "Git log keeps the old branch, again"
            }
          ],
          "version" : 1
        }
        """#

    /// ``backlog`` as a replica of id `mac-sundial`, as a host writes it once the machine synced it: its clock is in
    /// 2100, so a change made now is stamped the same on every run.
    static let backlogReplica = #"""
        {
          "replica" : {
            "replica" : {
              "clock" : {
                "counter" : 16,
                "millis" : 4102444800000,
                "node" : "mac-sundial"
              },
              "position" : {
                "latest" : {
                  "mac-sundial" : {
                    "counter" : 16,
                    "millis" : 4102444800000,
                    "node" : "mac-sundial"
                  }
                }
              },
              "records" : {
                "" : {
                  "nextNumber.mac-sundial" : {
                    "time" : {
                      "counter" : 16,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : 4
                  }
                },
                "00000000-0000-4000-8000-000000000001" : {
                  "body" : {
                    "time" : {
                      "counter" : 8,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : "`a.swift:12`"
                  },
                  "createdAt" : {
                    "time" : {
                      "counter" : 9,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : 800000000
                  },
                  "label" : {
                    "time" : {
                      "counter" : 10,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : "bug"
                  },
                  "number" : {
                    "time" : {
                      "counter" : 11,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : 1
                  },
                  "order" : {
                    "time" : {
                      "counter" : 15,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : 1
                  },
                  "projects" : {
                    "time" : {
                      "counter" : 12,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : [

                    ]
                  },
                  "state" : {
                    "time" : {
                      "counter" : 13,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : {
                      "link" : {
                        "workspace" : {
                          "_0" : {
                            "branch" : "fix/git-log",
                            "path" : "/Users/dev/Projects/sundial/.worktrees/ws-1"
                          }
                        }
                      },
                      "status" : "inProgress"
                    }
                  },
                  "title" : {
                    "time" : {
                      "counter" : 14,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : "Git log keeps the old branch"
                  }
                },
                "00000000-0000-4000-8000-000000000002" : {
                  "body" : {
                    "time" : {
                      "counter" : 0,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : ""
                  },
                  "createdAt" : {
                    "time" : {
                      "counter" : 1,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : 800000000
                  },
                  "label" : {
                    "time" : {
                      "counter" : 2,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : null
                  },
                  "number" : {
                    "time" : {
                      "counter" : 3,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : 2
                  },
                  "order" : {
                    "time" : {
                      "counter" : 7,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : 0
                  },
                  "projects" : {
                    "time" : {
                      "counter" : 4,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : [
                      "web",
                      "api"
                    ]
                  },
                  "state" : {
                    "time" : {
                      "counter" : 5,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : {
                      "commit" : "1234567",
                      "doneAt" : 800000000,
                      "link" : {
                        "mainSession" : {
                          "paneID" : "11111111-2222-3333-4444-555555555555",
                          "sessionID" : "abc"
                        }
                      },
                      "status" : "done"
                    }
                  },
                  "title" : {
                    "time" : {
                      "counter" : 6,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : "Show the Todo count"
                  }
                }
              }
            }
          },
          "root" : "/Users/dev/Projects/sundial",
          "version" : 2
        }
        """#

    /// ``backlogReplica`` after #1 was edited and #2 deleted: the deleted task keeps no text.
    static let backlogReplicaChanged = #"""
        {
          "replica" : {
            "replica" : {
              "clock" : {
                "counter" : 21,
                "millis" : 4102444800000,
                "node" : "mac-sundial"
              },
              "position" : {
                "latest" : {
                  "mac-sundial" : {
                    "counter" : 21,
                    "millis" : 4102444800000,
                    "node" : "mac-sundial"
                  }
                }
              },
              "records" : {
                "" : {
                  "nextNumber.mac-sundial" : {
                    "time" : {
                      "counter" : 16,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : 4
                  }
                },
                "00000000-0000-4000-8000-000000000001" : {
                  "body" : {
                    "time" : {
                      "counter" : 20,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : ""
                  },
                  "createdAt" : {
                    "time" : {
                      "counter" : 9,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : 800000000
                  },
                  "label" : {
                    "time" : {
                      "counter" : 10,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : "bug"
                  },
                  "number" : {
                    "time" : {
                      "counter" : 11,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : 1
                  },
                  "order" : {
                    "time" : {
                      "counter" : 15,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : 1
                  },
                  "projects" : {
                    "time" : {
                      "counter" : 12,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : [

                    ]
                  },
                  "state" : {
                    "time" : {
                      "counter" : 13,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : {
                      "link" : {
                        "workspace" : {
                          "_0" : {
                            "branch" : "fix/git-log",
                            "path" : "/Users/dev/Projects/sundial/.worktrees/ws-1"
                          }
                        }
                      },
                      "status" : "inProgress"
                    }
                  },
                  "title" : {
                    "time" : {
                      "counter" : 21,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : "Git log keeps the old branch, again"
                  }
                },
                "00000000-0000-4000-8000-000000000002" : {
                  "body" : {
                    "time" : {
                      "counter" : 0,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : ""
                  },
                  "createdAt" : {
                    "time" : {
                      "counter" : 1,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : 800000000
                  },
                  "label" : {
                    "time" : {
                      "counter" : 2,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : null
                  },
                  "number" : {
                    "time" : {
                      "counter" : 3,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : 2
                  },
                  "order" : {
                    "time" : {
                      "counter" : 7,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : 0
                  },
                  "projects" : {
                    "time" : {
                      "counter" : 19,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : [

                    ]
                  },
                  "removed" : {
                    "time" : {
                      "counter" : 17,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : true
                  },
                  "state" : {
                    "time" : {
                      "counter" : 5,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : {
                      "commit" : "1234567",
                      "doneAt" : 800000000,
                      "link" : {
                        "mainSession" : {
                          "paneID" : "11111111-2222-3333-4444-555555555555",
                          "sessionID" : "abc"
                        }
                      },
                      "status" : "done"
                    }
                  },
                  "title" : {
                    "time" : {
                      "counter" : 18,
                      "millis" : 4102444800000,
                      "node" : "mac-sundial"
                    },
                    "value" : ""
                  }
                }
              }
            }
          },
          "root" : "/Users/dev/Projects/sundial",
          "version" : 2
        }
        """#

    /// A backlog of fields left out, an entry that cannot be read, a label and a link of another build.
    static let backlogOld = #"""
        {"version": 1, "tasks": [
          {"number": 3, "title": "Old task", "status": "todo", "createdAt": 700000000},
          {"number": 5, "title": "Labelled", "status": "done", "createdAt": 700000100, "doneAt": 700000200,
           "label": "unknown-label", "commit": "abc1234"},
          {"title": "No number"},
          {"number": 7, "title": "Linked", "status": "inProgress", "createdAt": 700000300,
           "link": {"weird": true}, "projects": ["web"]}
        ]}
        """#

    /// ``backlogOld`` after #8 was added and #3 edited.
    static let backlogOldChanged = #"""
        {
          "nextNumber" : 9,
          "root" : "/Users/dev/Projects/sundial",
          "tasks" : [
            {
              "body" : "",
              "createdAt" : 800000600,
              "number" : 8,
              "projects" : [

              ],
              "status" : "todo",
              "title" : "Added on another Mac"
            },
            {
              "body" : "now with a body",
              "createdAt" : 700000000,
              "number" : 3,
              "projects" : [

              ],
              "status" : "todo",
              "title" : "Old task, edited"
            },
            {
              "body" : "",
              "commit" : "abc1234",
              "createdAt" : 700000100,
              "doneAt" : 700000200,
              "number" : 5,
              "projects" : [

              ],
              "status" : "done",
              "title" : "Labelled"
            },
            {
              "body" : "",
              "createdAt" : 700000300,
              "number" : 7,
              "projects" : [
                "web"
              ],
              "status" : "inProgress",
              "title" : "Linked"
            }
          ],
          "version" : 1
        }
        """#

    /// Review's notes as the app writes them.
    static let notes = #"""
        {
          "copies" : {
            "/Users/dev/Projects/sundial/.worktrees/ws-1" : {
              "drafts" : {
                "app.py" : {
                  "place" : {
                    "line" : 7,
                    "note" : {
                      "isOutdated" : true,
                      "note" : {
                        "code" : "return x",
                        "id" : "AAAAAAAA-0000-0000-0000-000000000001",
                        "isOnRemovedLine" : false,
                        "line" : 7,
                        "path" : "app.py",
                        "text" : "Why x?"
                      },
                      "onRemovedLine" : false,
                      "rowLine" : 7
                    },
                    "onRemovedLine" : false
                  },
                  "text" : "Why x, really?"
                },
                "lib.py" : {
                  "place" : {
                    "line" : 2,
                    "onRemovedLine" : false,
                    "range" : {
                      "block" : "```diff\n+a()\n```",
                      "excerpt" : {
                        "path" : "lib.py",
                        "rows" : [
                          {
                            "kind" : "added",
                            "line" : 3,
                            "text" : "a()"
                          },
                          {
                            "kind" : "removed",
                            "line" : 4,
                            "text" : "b()"
                          }
                        ]
                      }
                    }
                  },
                  "text" : "Half writ"
                }
              },
              "notes" : [
                {
                  "isOutdated" : true,
                  "note" : {
                    "code" : "return x",
                    "id" : "AAAAAAAA-0000-0000-0000-000000000001",
                    "isOnRemovedLine" : false,
                    "line" : 7,
                    "path" : "app.py",
                    "text" : "Why x?"
                  },
                  "onRemovedLine" : false,
                  "rowLine" : 7
                },
                {
                  "isOutdated" : false,
                  "note" : {
                    "block" : "```diff\n+a()\n-b()\n```",
                    "code" : "",
                    "endLine" : 4,
                    "id" : "AAAAAAAA-0000-0000-0000-000000000002",
                    "isOnRemovedLine" : false,
                    "line" : 3,
                    "path" : "app.py",
                    "text" : "Both"
                  },
                  "onRemovedLine" : true,
                  "rowLine" : 9,
                  "rows" : [
                    {
                      "kind" : "added",
                      "line" : 3,
                      "text" : "a()"
                    },
                    {
                      "kind" : "removed",
                      "line" : 4,
                      "text" : "b()"
                    }
                  ]
                }
              ]
            }
          },
          "root" : "/Users/dev/Projects/sundial",
          "version" : 1
        }
        """#

    /// ``notes`` after a note was added and the first removed, a draft added and one removed, and a copy added.
    static let notesChanged = #"""
        {
          "copies" : {
            "/Users/dev/Projects/sundial/.worktrees/ws-1" : {
              "drafts" : {
                "app.py" : {
                  "place" : {
                    "line" : 7,
                    "note" : {
                      "isOutdated" : true,
                      "note" : {
                        "code" : "return x",
                        "id" : "AAAAAAAA-0000-0000-0000-000000000001",
                        "isOnRemovedLine" : false,
                        "line" : 7,
                        "path" : "app.py",
                        "text" : "Why x?"
                      },
                      "onRemovedLine" : false,
                      "rowLine" : 7
                    },
                    "onRemovedLine" : false
                  },
                  "text" : "Why x, really?"
                },
                "c.py" : {
                  "place" : {
                    "line" : 4,
                    "onRemovedLine" : true
                  },
                  "text" : "New draft"
                },
                "lib.py" : {
                  "place" : {
                    "line" : 2,
                    "onRemovedLine" : false,
                    "range" : {
                      "block" : "```diff\n+a()\n```",
                      "excerpt" : {
                        "path" : "lib.py",
                        "rows" : [
                          {
                            "kind" : "added",
                            "line" : 3,
                            "text" : "a()"
                          },
                          {
                            "kind" : "removed",
                            "line" : 4,
                            "text" : "b()"
                          }
                        ]
                      }
                    }
                  },
                  "text" : "Half writ"
                }
              },
              "notes" : [
                {
                  "isOutdated" : false,
                  "note" : {
                    "block" : "```diff\n+a()\n-b()\n```",
                    "code" : "",
                    "endLine" : 4,
                    "id" : "AAAAAAAA-0000-0000-0000-000000000002",
                    "isOnRemovedLine" : false,
                    "line" : 3,
                    "path" : "app.py",
                    "text" : "Both"
                  },
                  "onRemovedLine" : true,
                  "rowLine" : 9,
                  "rows" : [
                    {
                      "kind" : "added",
                      "line" : 3,
                      "text" : "a()"
                    },
                    {
                      "kind" : "removed",
                      "line" : 4,
                      "text" : "b()"
                    }
                  ]
                },
                {
                  "isOutdated" : false,
                  "note" : {
                    "code" : "y",
                    "id" : "BBBBBBBB-0000-0000-0000-000000000003",
                    "isOnRemovedLine" : false,
                    "line" : 1,
                    "path" : "b.py",
                    "text" : "Added"
                  },
                  "onRemovedLine" : false,
                  "rowLine" : 1
                }
              ]
            },
            "/Users/dev/Projects/sundial/.worktrees/ws-2" : {
              "drafts" : {
                "d.py" : {
                  "place" : {
                    "line" : 1,
                    "onRemovedLine" : false
                  },
                  "text" : "Other"
                }
              },
              "notes" : [

              ]
            }
          },
          "root" : "/Users/dev/Projects/sundial",
          "version" : 1
        }
        """#

    /// Notes of fields left out, a note and a draft that cannot be read, a copy without notes.
    static let notesOld = #"""
        {"version": 1, "root": "/Users/dev/Projects/sundial", "copies": {"/Users/dev/Projects/sundial/.worktrees/ws-1": {
          "notes": [
            {"note": {"id": "6F9A2C4E-1D3B-4E5F-8A7B-9C0D1E2F3A4B", "path": "a.py", "line": 2, "code": "x", "text": "Old"},
             "onRemovedLine": false, "rowLine": 2},
            {"note": {"path": "a.py"}}
          ],
          "drafts": {"a.py": {"place": {"line": 2, "onRemovedLine": false}, "text": "Draft"}, "b.py": 3}
        }, "/Users/dev/Projects/sundial": {"notes": []}}}
        """#

    /// ``notesOld`` after the same change as ``notesChanged``.
    static let notesOldChanged = #"""
        {
          "copies" : {
            "/Users/dev/Projects/sundial/.worktrees/ws-1" : {
              "drafts" : {
                "c.py" : {
                  "place" : {
                    "line" : 4,
                    "onRemovedLine" : true
                  },
                  "text" : "New draft"
                }
              },
              "notes" : [
                {
                  "isOutdated" : false,
                  "note" : {
                    "code" : "y",
                    "id" : "BBBBBBBB-0000-0000-0000-000000000003",
                    "isOnRemovedLine" : false,
                    "line" : 1,
                    "path" : "b.py",
                    "text" : "Added"
                  },
                  "onRemovedLine" : false,
                  "rowLine" : 1
                }
              ]
            },
            "/Users/dev/Projects/sundial/.worktrees/ws-2" : {
              "drafts" : {
                "d.py" : {
                  "place" : {
                    "line" : 1,
                    "onRemovedLine" : false
                  },
                  "text" : "Other"
                }
              },
              "notes" : [

              ]
            }
          },
          "root" : "/Users/dev/Projects/sundial",
          "version" : 1
        }
        """#
}
