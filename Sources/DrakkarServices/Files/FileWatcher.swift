import DrakkarModel
import Foundation

/// Watches folders and growing files without polling: the app's own data, such as sessions and automations.
package protocol FileWatcher: FolderWatcher, FileFollower {}
