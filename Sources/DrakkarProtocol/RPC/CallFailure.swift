/// What a client of a machine tells of a call to its host that failed and that it answers without, such as with an
/// empty result: the client keeps going, and the app logs it.
package typealias CallFailure = @Sendable (_ method: String, _ error: HostError) -> Void
