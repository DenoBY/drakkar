import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The parts of a shell script that every agent's command in Drakkar's shells shares.
package enum ShellShim {
    /// Seconds a shim waits for the secrets of the pane before it runs its agent without them.
    static let environmentWaitSeconds = 10
    /// What a shim tells an agent started outside the pane's terminal session, such as in tmux, which Drakkar gives no
    /// secrets.
    package static let secretsRefused = "Drakkar: no connection secrets outside the pane's own terminal (tmux, screen)."

    /// Sets `real` to the first `command` on `PATH` that is not a Drakkar shim, else to the first of `fallbacks` there is.
    ///
    /// The script has set `shims` and `old_ifs`.
    static func programLookup(_ command: String, fallbacks: [String]) -> String {
        """
        real=
        set -f
        IFS=:
        for candidate in $PATH; do
          candidate=${candidate:-.}/\(command)
          [ -f "$candidate" ] && [ -x "$candidate" ] || continue
          for seen in $shims; do
            if [ "$candidate" -ef "$seen" ]; then continue 2; fi
          done
          real=$candidate
          break
        done
        IFS=$old_ifs
        set +f
        if [ -z "$real" ]; then
          for candidate in \(fallbacks.map(ShellQuote.word).joined(separator: " ")); do
            if [ -f "$candidate" ] && [ -x "$candidate" ]; then real=$candidate; break; fi
          done
        fi
        """
    }

    /// Sets `secrets` to the plain secrets bound to the pane's project, as `export NAME='value'` lines; the token stays
    /// off the command line.
    static var secretsRequest: String {
        """
        answer=$(curl -s -m \(environmentWaitSeconds) -d '' -w '\\n%{http_code}' -K /dev/fd/3 \\
          "${\(DrakkarEnvironment.hookURL)%\(HookRoute.hook.rawValue)}\(HookRoute.env.rawValue)" 2>/dev/null 3<<DRAKKAR_HEADERS
        header = "\(HookHeader.token): $\(DrakkarEnvironment.token)"
        header = "\(HookHeader.agent): $\(DrakkarEnvironment.agentID)"
        DRAKKAR_HEADERS
        ) || answer=
        nl='\n'
        case $answer in
          *"$nl"200) secrets=${answer%"$nl"200} ;;
          *"$nl"403) secrets=; printf '%s\\n' \(ShellQuote.word(secretsRefused)) >&2 ;;
          *) secrets= ;;
        esac
        """
    }

    /// Runs the words of the script with ``secretsRequest``'s variables, which can't change the script's own nor show among
    /// the arguments of a process.
    static var startWithSecrets: String {
        #"""
        if [ -n "$secrets" ]; then
          export DRAKKAR_SECRETS="$secrets"
          exec /bin/sh -c 'eval "unset DRAKKAR_SECRETS; $DRAKKAR_SECRETS"; exec "$@"' sh "$@"
        fi
        exec "$@"
        """#
    }

    /// Adds loopback to the proxy exceptions: a proxy would refuse the calls of Drakkar's hooks and tools.
    static var loopbackExceptions: String {
        """
        no_proxy_hosts=${NO_PROXY:-${no_proxy-}}
        no_proxy_hosts=${no_proxy_hosts:+$no_proxy_hosts,}\(NoProxy.loopbackHosts.joined(separator: ","))
        export NO_PROXY="$no_proxy_hosts" no_proxy="$no_proxy_hosts"
        """
    }

    /// Writes proxy variables as `export` lines into `file`, 0600, or removes it for none.
    ///
    /// It throws when the file cannot be removed too: one left would give the proxy before.
    package static func writeProxy(_ variables: [String: String], to file: URL) throws(AgentFileFailure) {
        guard !variables.isEmpty else {
            do {
                try StoredFile.remove(file)
            } catch {
                throw AgentFileFailure(path: file.path(percentEncoded: false), reason: error.reason)
            }
            return
        }
        let lines = variables.sorted { $0.key < $1.key }.map { "export \($0.key)=\(ShellQuote.word($0.value))\n" }
        try AgentFileFailure.write(Data(lines.joined().utf8), to: file, mode: 0o600)
    }
}
