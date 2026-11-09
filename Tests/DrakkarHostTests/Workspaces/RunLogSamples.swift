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
                "started" : 800000008.25
              },
              "workspace" : "login-form"
            }
          },
          "version" : 1,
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
                "started" : 800000004.25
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
                "started" : 800000005.25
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
                "started" : 800000007.25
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
                "started" : 800000006.25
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
                "started" : 800000003.25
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
                "started" : 800000001.25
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
                "started" : 800000002.25
              }
            }
          }
        }
        """#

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
                "started" : 800000010.25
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
                "started" : 800000008.25
              },
              "workspace" : "login-form"
            }
          },
          "version" : 1,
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
                "started" : 800000009.25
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
                "started" : 800000005.25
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
                "started" : 800000006.25
              }
            }
          }
        }
        """#

    static let afterUnreadable = #"""
        {
          "removed" : {

          },
          "version" : 1,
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
                "started" : 800000011.25
              }
            }
          }
        }
        """#
}
