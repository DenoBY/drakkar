import Foundation

/// `workspace-runs.json` as the app wrote it before the host kept it, and what the app made of it.
///
/// `original` holds every kind of run and a workspace whose folder is gone; `changed` is it after a relaunch recorded
/// a setup and the teardown of a deleted workspace and forgot a workspace; `afterUnreadable` is a log made anew over a
/// file that does not read. The host writes the same from the same steps.
enum RunLogSamples {
    /// When the sample runs started, the n-th at `started + n`.
    static let started = Date(timeIntervalSinceReferenceDate: 800_000_000.25)
    /// The command of every sample run.
    static let command = "make setup && ./x \"q\""

    static let original = #"""
        {
          "removed" : {
            "/usr" : {
              "run" : {
                "command" : "make setup && ./x \"q\"",
                "duration" : 2.5,
                "isOutputCut" : false,
                "output" : "x",
                "result" : {
                  "failed" : {
                    "status" : 1
                  }
                },
                "started" : "2026-05-09T06:13:28.250Z"
              },
              "workspace" : "login-form"
            }
          },
          "version" : 2,
          "workspaces" : {
            "/bin" : {
              "setup" : {
                "command" : "make setup && ./x \"q\"",
                "isOutputCut" : false,
                "output" : "",
                "result" : {
                  "couldNotStart" : {
                    "reason" : "zsh was not found."
                  }
                },
                "started" : "2026-05-09T06:13:24.250Z"
              },
              "teardown" : {
                "command" : "make setup && ./x \"q\"",
                "isOutputCut" : false,
                "output" : "",
                "result" : {
                  "keptChanges" : {
                    "path" : ".drakkar/workspace/setup.sh"
                  }
                },
                "started" : "2026-05-09T06:13:25.250Z"
              }
            },
            "/drakkar-sample-gone" : {
              "setup" : {
                "command" : "make setup && ./x \"q\"",
                "duration" : 2.5,
                "isOutputCut" : false,
                "output" : "",
                "result" : {
                  "succeeded" : {

                  }
                },
                "started" : "2026-05-09T06:13:27.250Z"
              }
            },
            "/tmp" : {
              "setup" : {
                "command" : "make setup && ./x \"q\"",
                "isOutputCut" : false,
                "output" : "",
                "result" : {
                  "notApproved" : {

                  }
                },
                "started" : "2026-05-09T06:13:26.250Z"
              }
            },
            "/usr" : {
              "fullSetup" : {
                "command" : "make setup && ./x \"q\"",
                "duration" : 2.5,
                "isOutputCut" : false,
                "output" : "half",
                "result" : {
                  "cancelled" : {

                  }
                },
                "started" : "2026-05-09T06:13:23.250Z"
              },
              "setup" : {
                "command" : "make setup && ./x \"q\"",
                "duration" : 2.5,
                "isOutputCut" : false,
                "output" : "ok\nпривет / é \"quoted\"\n\ttab",
                "result" : {
                  "succeeded" : {

                  }
                },
                "started" : "2026-05-09T06:13:21.250Z"
              },
              "teardown" : {
                "command" : "make setup && ./x \"q\"",
                "duration" : 2.5,
                "isOutputCut" : false,
                "output" : "boom",
                "result" : {
                  "failed" : {
                    "status" : 2
                  }
                },
                "started" : "2026-05-09T06:13:22.250Z"
              }
            }
          }
        }
        """#

    static var originalOfVersionOne: String {
        (1...8).reduce(original.replacing(#""version" : 2"#, with: #""version" : 1"#)) { text, second in
            text.replacing("\"2026-05-09T06:13:\(20 + second).250Z\"", with: "80000000\(second).25")
        }
    }

    static let changed = #"""
        {
          "removed" : {
            "/tmp" : {
              "run" : {
                "command" : "make setup && ./x \"q\"",
                "duration" : 2.5,
                "isOutputCut" : false,
                "output" : "",
                "result" : {
                  "succeeded" : {

                  }
                },
                "started" : "2026-05-09T06:13:30.250Z"
              },
              "workspace" : "ws-2"
            },
            "/usr" : {
              "run" : {
                "command" : "make setup && ./x \"q\"",
                "duration" : 2.5,
                "isOutputCut" : false,
                "output" : "x",
                "result" : {
                  "failed" : {
                    "status" : 1
                  }
                },
                "started" : "2026-05-09T06:13:28.250Z"
              },
              "workspace" : "login-form"
            }
          },
          "version" : 2,
          "workspaces" : {
            "/bin" : {
              "setup" : {
                "command" : "make setup && ./x \"q\"",
                "duration" : 2.5,
                "isOutputCut" : false,
                "output" : "again",
                "result" : {
                  "failed" : {
                    "status" : 3
                  }
                },
                "started" : "2026-05-09T06:13:29.250Z"
              },
              "teardown" : {
                "command" : "make setup && ./x \"q\"",
                "isOutputCut" : false,
                "output" : "",
                "result" : {
                  "keptChanges" : {
                    "path" : ".drakkar/workspace/setup.sh"
                  }
                },
                "started" : "2026-05-09T06:13:25.250Z"
              }
            },
            "/tmp" : {
              "setup" : {
                "command" : "make setup && ./x \"q\"",
                "isOutputCut" : false,
                "output" : "",
                "result" : {
                  "notApproved" : {

                  }
                },
                "started" : "2026-05-09T06:13:26.250Z"
              }
            }
          }
        }
        """#

    static let afterUnreadable = #"""
        {
          "removed" : {

          },
          "version" : 2,
          "workspaces" : {
            "/tmp" : {
              "fullSetup" : {
                "command" : "make setup && ./x \"q\"",
                "duration" : 2.5,
                "isOutputCut" : false,
                "output" : "fresh",
                "result" : {
                  "succeeded" : {

                  }
                },
                "started" : "2026-05-09T06:13:31.250Z"
              }
            }
          }
        }
        """#
}
