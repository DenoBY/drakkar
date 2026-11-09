/// `.drakkar/workspace/workspace.json` files as the app before the host wrote them, and what it made of them after a
/// save: the host writes the same.
enum WorkspaceSettingsSamples {
    /// A file of every key the app writes.
    static let current =
        #"{"copy":[".env","node_modules/"],"fullSetup":"make full","removedPresets":["CLAUDE.local.md"],"setup":"make setup","sync":["CLAUDE.md",".claude"],"teardown":"make down"}"#
    /// A file written before lines had modes: no `sync`.
    static let withoutSync =
        #"{"setup":"npm ci","copy":[".env","CLAUDE.local.md",".claude/settings.local.json","node_modules/"]}"#
    /// A file with the old names of the modes, keys of the user's own, nested values of every kind and text that
    /// needs escaping.
    static let oldNames =
        #"{"copied":[".env"],"synced":[".claude"],"copy":[".env.local",".drakkar/workspace/"],"sync":["docs/private/",".drakkar"],"extra":{"nested":[1,2.5,true,null,"a/b"],"empty":[],"none":{}},"teardown":"make down","note":"привет \u001f \"q\" \\ / é"}"#
    /// Values of the wrong type.
    static let badValues = #"{"setup": 3, "copy": "x", "sync": [".claude"], "teardown": null}"#
    static let empty = "{}"
    /// Not a JSON object: no save writes over it.
    static let broken = "not json"
    static let array = "[1,2]"

    /// What every sample became after a save that set the setup, cleared the teardown and the removed presets, set
    /// the copied lines and emptied the synced ones.
    static let saved: [String: String] = [
        "current": #"""
            {
              "copy" : [
                ".env",
                "vendor/"
              ],
              "fullSetup" : "make full",
              "setup" : "make up && echo 'привет' > /tmp/x",
              "sync" : [

              ]
            }

            """#,
        "withoutSync": #"""
            {
              "copy" : [
                ".env",
                "vendor/"
              ],
              "setup" : "make up && echo 'привет' > /tmp/x",
              "sync" : [

              ]
            }

            """#,
        "oldNames": #"""
            {
              "copied" : [
                ".env"
              ],
              "copy" : [
                ".env",
                "vendor/"
              ],
              "extra" : {
                "empty" : [

                ],
                "nested" : [
                  1,
                  2.5,
                  true,
                  null,
                  "a/b"
                ],
                "none" : {

                }
              },
              "note" : "привет \u001f \"q\" \\ / é",
              "setup" : "make up && echo 'привет' > /tmp/x",
              "sync" : [

              ],
              "synced" : [
                ".claude"
              ]
            }

            """#,
        "badValues": #"""
            {
              "copy" : [
                ".env",
                "vendor/"
              ],
              "setup" : "make up && echo 'привет' > /tmp/x",
              "sync" : [

              ]
            }

            """#,
        "empty": #"""
            {
              "copy" : [
                ".env",
                "vendor/"
              ],
              "setup" : "make up && echo 'привет' > /tmp/x",
              "sync" : [

              ]
            }

            """#,
    ]

    /// A new file of every key, as Save as .drakkar/workspace/workspace.json… wrote it.
    static let createdFull = #"""
        {
          "copy" : [
            ".env",
            "a/b/"
          ],
          "fullSetup" : "make full",
          "removedPresets" : [
            "CLAUDE.md"
          ],
          "setup" : "make setup",
          "sync" : [

          ],
          "teardown" : "make down"
        }

        """#
    /// A new file of a setup and an empty copy list.
    static let createdSome = #"""
        {
          "copy" : [

          ],
          "setup" : "npm ci\n"
        }

        """#
}
